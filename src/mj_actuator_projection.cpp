#include "mj_actuator_projection.h"
#include "physics/mj_physics_server.h"
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <memory>

namespace godot {
namespace {
template <class T> Array values(const T *source, int64_t count) {
  Array result;
  result.resize(count);
  for (int64_t i = 0; i < count; ++i)
    result[i] = double(source[i]);
  return result;
}
String native_name(const mjModel *model, int type, int id) {
  if (id < 0 || type == mjOBJ_UNKNOWN)
    return String();
  const char *value = mj_id2name(model, type, id);
  return value ? String::utf8(value) : String();
}
} // namespace

Vector3 gmj_native_vector(const float *value) {
  return mj_to_godot(Vector3(value[0], value[1], value[2]));
}
Basis gmj_native_matrix(const float *value) {
  Basis basis;
  for (int row = 0; row < 3; ++row)
    for (int column = 0; column < 3; ++column)
      basis[row][column] = value[3 * row + column];
  return mj_to_godot(basis);
}
bool gmj_actuator_decoration(const mjvGeom &geom) {
  return geom.objtype == mjOBJ_ACTUATOR && geom.objid >= 0 &&
         geom.category == mjCAT_DECOR;
}
Dictionary gmj_native_decoration(const mjModel *model, const mjvGeom &geom,
                                 int scene_index) {
  Dictionary record;
  record["type"] = geom.type;
  record["transform"] = Transform3D(gmj_native_matrix(geom.mat),
                                     gmj_native_vector(geom.pos));
  // Native sizes describe primitive-local dimensions, not a coordinate vector.
  record["size"] = Vector3(geom.size[0], geom.size[1], geom.size[2]);
  record["color"] = Color(geom.rgba[0], geom.rgba[1], geom.rgba[2], geom.rgba[3]);
  record["label"] = String::utf8(geom.label);
  record["model_geom"] = geom.objtype == mjOBJ_GEOM;
  record["objtype"] = geom.objtype;
  record["objid"] = geom.objid;
  record["category"] = geom.category;
  record["segid"] = geom.segid;
  record["scene_index"] = scene_index;
  record["native_name"] = native_name(model, geom.objtype, geom.objid);
  record["native_position"] = values(geom.pos, 3);
  record["native_matrix"] = values(geom.mat, 9);
  if (geom.objtype == mjOBJ_ACTUATOR && geom.objid >= 0 &&
      geom.objid < model->nactuator) {
    const int actuator = geom.objid;
    const int transmission = model->actuator_trntype[actuator];
    const int joint = model->actuator_trnid[2 * actuator];
    const bool joint_transmission = transmission == mjTRN_JOINT;
    const int joint_type = joint_transmission && joint >= 0 && joint < model->njnt
                               ? model->jnt_type[joint] : -1;
    record["transmission_type"] = transmission;
    record["target_joint"] = joint_type >= 0 ? native_name(model, mjOBJ_JOINT, joint) : String();
    record["target_joint_type"] = joint_type;
    record["control_address"] = model->actuator_ctrladr[actuator];
    record["control_count"] = model->actuator_ctrlnum[actuator];
    record["output_address"] = model->actuator_outadr[actuator];
    record["output_count"] = model->actuator_outnum[actuator];
    record["activation_address"] = model->actuator_actadr[actuator];
    record["activation_count"] = model->actuator_actnum[actuator];
    record["supported_joint"] =
        (joint_type == mjJNT_HINGE || joint_type == mjJNT_SLIDE) &&
        model->actuator_ctrlnum[actuator] == 1 && model->actuator_outnum[actuator] == 1;
  }
  return record;
}

Dictionary gmj_preview_actuator_markers(const mjModel *model, const mjData *data,
                                       const Dictionary &options) {
  Dictionary result;
  result["error"] = String();
  result["records"] = Array();
  if (!model || !data) {
    result["error"] = "Accepted preview model is unavailable";
    return result;
  }
  mjvOption option;
  mjv_defaultOption(&option);
  option.flags[mjVIS_ACTUATOR] = bool(options.get("actuator", true));
  option.flags[mjVIS_ACTIVATION] = bool(options.get("activation", false));
  if (options.has("groups")) {
    Variant input_groups = options["groups"];
    if (input_groups.get_type() != Variant::ARRAY) {
      result["error"] = "Actuator preview visibility groups must be an Array";
      return result;
    }
    Array groups = input_groups;
    if (groups.size() != mjNGROUP) {
      result["error"] = "Actuator preview requires six visibility groups";
      return result;
    }
    for (int i = 0; i < mjNGROUP; ++i)
      option.actuatorgroup[i] = bool(groups[i]);
  }
  Dictionary selected_options;
  selected_options["actuator"] = bool(option.flags[mjVIS_ACTUATOR]);
  selected_options["activation"] = bool(option.flags[mjVIS_ACTIVATION]);
  Array groups;
  for (int i = 0; i < mjNGROUP; ++i)
    groups.append(bool(option.actuatorgroup[i]));
  selected_options["groups"] = groups;
  selected_options["category_mask"] = int(mjCAT_DECOR);
  result["options"] = selected_options;
  Dictionary scales;
  scales["meansize"] = model->stat.meansize;
  scales["actuatorlength"] = model->vis.scale.actuatorlength;
  scales["actuatorwidth"] = model->vis.scale.actuatorwidth;
  scales["actuator"] = values(model->vis.rgba.actuator, 4);
  scales["actuatornegative"] = values(model->vis.rgba.actuatornegative, 4);
  scales["actuatorpositive"] = values(model->vis.rgba.actuatorpositive, 4);
  result["scales"] = scales;
  Dictionary state;
  state["qpos"] = values(data->qpos, model->nq);
  state["qvel"] = values(data->qvel, model->nv);
  state["ctrl"] = values(data->ctrl, model->nu);
  state["act"] = values(data->act, model->na);
  state["time"] = data->time;
  state["phase"] = "accepted_preview_no_forward";
  result["state"] = state;
  result["nactuator"] = int64_t(model->nactuator);
  result["nu"] = int64_t(model->nu);
  result["nout"] = int64_t(model->nout);
  result["version"] = String(mj_versionString());
  result["coordinates"] = "godot";
  result["coordinate_space"] = "host_local";

  // mjv_updateScene can report visualization warnings on mjData. A private copy
  // preserves the accepted data and reproduces the runtime's frozen-scene phase.
  std::unique_ptr<mjData, decltype(&mj_deleteData)> frozen(mj_makeData(model), mj_deleteData);
  if (!frozen) {
    result["error"] = "Cannot allocate frozen actuator preview data";
    return result;
  }
  mjv_copyData(frozen.get(), model, data);
  mjvScene scene;
  mjv_defaultScene(&scene);
  mjv_makeScene(model, &scene, 10000);
  mjvCamera camera;
  mjv_defaultCamera(&camera);
  mjv_defaultFreeCamera(model, &camera);
  mjvPerturb perturb;
  mjv_defaultPerturb(&perturb);
  mjv_updateScene(model, frozen.get(), &option, &perturb, &camera, mjCAT_DECOR, &scene);
  Array records;
  for (int i = 0; i < scene.ngeom; ++i) {
    if (!gmj_actuator_decoration(scene.geoms[i]))
      continue;
    Dictionary record = gmj_native_decoration(model, scene.geoms[i], i);
    if (bool(record.get("supported_joint", false)))
      records.append(record);
  }
  result["records"] = records;
  if (scene.ngeom >= scene.maxgeom)
    result["error"] = "Actuator preview exceeds the native visualization geometry budget";
  mjv_freeScene(&scene);
  return result;
}
} // namespace godot
