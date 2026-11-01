// Standalone MuJoCo oracle: no addon code participates in this load or inspection.
#include <mujoco/mujoco.h>

#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>

static std::string quoted(const std::string& value) {
  std::ostringstream out;
  out << '"';
  for (unsigned char c : value) {
    if (c == '"' || c == '\\') out << '\\' << c;
    else if (c < 32) out << "\\u" << std::hex << std::setw(4) << std::setfill('0') << int(c);
    else out << c;
  }
  return out.str() + '"';
}

struct Object {
  bool first = true;
  Object() { std::cout << '{'; }
  ~Object() { std::cout << '}'; }
  void key(const std::string& name) {
    if (!first) std::cout << ',';
    first = false;
    std::cout << quoted(name) << ':';
  }
  void text(const std::string& name, const std::string& value) {
    key(name); std::cout << quoted(value);
  }
  template <class T> void number(const std::string& name, T value) {
    key(name); std::cout << +value;
  }
  template <class T> void array(const std::string& name, const T* values, int count) {
    key(name); std::cout << '[';
    for (int i = 0; i < count; ++i) {
      if (i) std::cout << ',';
      std::cout << +values[i];
    }
    std::cout << ']';
  }
};

static std::string name(const mjModel* model, int kind, int id) {
  if (id < 0 || kind == mjOBJ_UNKNOWN) return "";
  const char* value = mj_id2name(model, kind, id);
  return value ? value : "@" + std::to_string(id);
}

static std::string reference(const mjModel* model, int kind, int id) {
  if (id < 0 || kind == mjOBJ_UNKNOWN) return "";
  if (kind == mjOBJ_XBODY) kind = mjOBJ_BODY;
  return std::string(mju_type2Str(kind)) + ":" + name(model, kind, id);
}

static int qwidth(int type) { return type == mjJNT_FREE ? 7 : type == mjJNT_BALL ? 4 : 1; }
static int vwidth(int type) { return type == mjJNT_FREE ? 6 : type == mjJNT_BALL ? 3 : 1; }

static void state(const mjModel* model, mjData* data, const char* filename) {
  std::ifstream stream(filename);
  if (!stream) throw std::runtime_error("Cannot read initial state");
  std::string line;
  while (std::getline(stream, line)) {
    auto split = line.find('\t');
    auto second = line.find('\t', split + 1);
    if (split == std::string::npos || second == std::string::npos) throw std::runtime_error("Malformed state row");
    auto kind = line.substr(0, split);
    auto label = line.substr(split + 1, second - split - 1);
    std::istringstream values(line.substr(second + 1));
    int id = mj_name2id(model, kind == "joint" ? mjOBJ_JOINT : mjOBJ_ACTUATOR, label.c_str());
    if (id < 0) throw std::runtime_error("Unknown state target: " + label);
    int count = kind == "joint" ? qwidth(model->jnt_type[id]) : model->actuator_ctrlnum[id];
    mjtNum* target = kind == "joint" ? data->qpos + model->jnt_qposadr[id] : data->ctrl + model->actuator_ctrladr[id];
    for (int i = 0; i < count; ++i) if (!(values >> target[i])) throw std::runtime_error("Incomplete state: " + label);
    double extra;
    if (values >> extra) throw std::runtime_error("Extra state: " + label);
  }
}

template <class F> static void collection(Object& parent, const char* label,
                                          const mjModel* model, int kind, int count, F emit) {
  parent.key(label);
  Object objects;
  for (int i = 0; i < count; ++i) {
    objects.key(name(model, kind, i));
    Object object;
    emit(object, i);
  }
}

static void world_pose(Object& out, const mjtNum* pos, const mjtNum* matrix) {
  mjtNum quat[4];
  mju_mat2Quat(quat, matrix);
  out.array("xpos", pos, 3);
  out.array("xquat", quat, 4);
}

int main(int argc, char** argv) {
  try {
    if (argc < 2 || argc > 3) throw std::runtime_error("usage: native_probe model.xml|model.mjb [state.tsv]");
    if (std::string(mj_versionString()) != "3.16.0") throw std::runtime_error("Requires pinned MuJoCo 3.16.0");
    char error[4096] = {};
    std::string filename(argv[1]);
    bool binary = filename.size() >= 4 && filename.compare(filename.size()-4, 4, ".mjb") == 0;
    mjModel* model = binary ? mj_loadModel(argv[1], nullptr)
                           : mj_loadXML(argv[1], nullptr, error, sizeof(error));
    if (!model) throw std::runtime_error(binary ? "Cannot load qualified native binary" : error);
    mjData* data = mj_makeData(model);
    if (!data) { mj_deleteModel(model); throw std::runtime_error("Cannot create mjData"); }
    if (argc == 3) state(model, data, argv[2]);
    mj_forward(model, data);
    std::cout << std::setprecision(17);
    {
      Object root;
      root.text("version", mj_versionString());
      root.key("global");
      {
        Object global;
        global.array("gravity", model->opt.gravity, 3);
        global.number("timestep", model->opt.timestep);
        global.number("cone", model->opt.cone);
        global.number("integrator", model->opt.integrator);
        global.number("solver", model->opt.solver);
        global.number("disableflags", model->opt.disableflags);
        global.number("enableflags", model->opt.enableflags);
        global.number("ccd_iterations", model->opt.ccd_iterations);
        global.number("ccd_tolerance", model->opt.ccd_tolerance);
        global.number("headlight_active", model->vis.headlight.active);
        global.array("headlight_diffuse", model->vis.headlight.diffuse, 3);
        global.array("headlight_ambient", model->vis.headlight.ambient, 3);
        global.array("headlight_specular", model->vis.headlight.specular, 3);
        global.array("rgba_actuator", model->vis.rgba.actuator, 4);
        global.array("rgba_joint", model->vis.rgba.joint, 4);
        global.array("rgba_camera", model->vis.rgba.camera, 4);
        global.array("rgba_light", model->vis.rgba.light, 4);
        global.number("scale_camera", model->vis.scale.camera);
        global.number("scale_light", model->vis.scale.light);
        global.number("extent", model->stat.extent);
      }
      root.key("objects");
      {
        Object all;
        collection(all, "body", model, mjOBJ_BODY, model->nbody, [&](Object& o, int i) {
          o.text("parent", reference(model, mjOBJ_BODY, model->body_parentid[i]));
          o.number("mass", model->body_mass[i]);
          o.array("inertia", model->body_inertia + 3*i, 3);
          o.array("ipos", model->body_ipos + 3*i, 3);
          o.array("iquat", model->body_iquat + 4*i, 4);
          o.array("xpos", data->xpos + 3*i, 3);
          o.array("xquat", data->xquat + 4*i, 4);
        });
        collection(all, "joint", model, mjOBJ_JOINT, model->njnt, [&](Object& o, int i) {
          int q = model->jnt_qposadr[i], v = model->jnt_dofadr[i];
          int nq = qwidth(model->jnt_type[i]), nv = vwidth(model->jnt_type[i]);
          o.text("body", reference(model, mjOBJ_BODY, model->jnt_bodyid[i]));
          o.number("type", model->jnt_type[i]); o.number("limited", model->jnt_limited[i]);
          o.array("range", model->jnt_range + 2*i, 2);
          o.array("axis", model->jnt_axis + 3*i, 3); o.array("pos", model->jnt_pos + 3*i, 3);
          o.number("stiffness", model->jnt_stiffness[i]);
          o.array("damping", model->dof_damping + v, nv);
          o.array("armature", model->dof_armature + v, nv);
          o.array("frictionloss", model->dof_frictionloss + v, nv);
          o.array("qpos0", model->qpos0 + q, nq);
          o.array("qpos_spring", model->qpos_spring + q, nq);
          o.array("qpos", data->qpos + q, nq);
          o.array("xpos", data->xanchor + 3*i, 3);
          o.array("xaxis", data->xaxis + 3*i, 3);
        });
        collection(all, "geom", model, mjOBJ_GEOM, model->ngeom, [&](Object& o, int i) {
          o.text("body", reference(model, mjOBJ_BODY, model->geom_bodyid[i]));
          o.text("material", reference(model, mjOBJ_MATERIAL, model->geom_matid[i]));
          o.text("mesh", reference(model, mjOBJ_MESH, model->geom_type[i] == mjGEOM_MESH ? model->geom_dataid[i] : -1));
          o.number("type", model->geom_type[i]); o.number("condim", model->geom_condim[i]);
          o.array("size", model->geom_size + 3*i, 3); o.array("rgba", model->geom_rgba + 4*i, 4);
          o.array("friction", model->geom_friction + 3*i, 3);
          o.array("solref", model->geom_solref + mjNREF*i, mjNREF);
          o.array("solimp", model->geom_solimp + mjNIMP*i, mjNIMP);
          world_pose(o, data->geom_xpos + 3*i, data->geom_xmat + 9*i);
        });
        collection(all, "site", model, mjOBJ_SITE, model->nsite, [&](Object& o, int i) {
          o.text("body", reference(model, mjOBJ_BODY, model->site_bodyid[i]));
          o.number("type", model->site_type[i]); o.array("size", model->site_size + 3*i, 3);
          world_pose(o, data->site_xpos + 3*i, data->site_xmat + 9*i);
        });
        collection(all, "camera", model, mjOBJ_CAMERA, model->ncam, [&](Object& o, int i) {
          o.text("body", reference(model, mjOBJ_BODY, model->cam_bodyid[i]));
          o.text("target", reference(model, mjOBJ_BODY, model->cam_targetbodyid[i]));
          o.number("mode", model->cam_mode[i]); o.number("fovy", model->cam_fovy[i]);
          world_pose(o, data->cam_xpos + 3*i, data->cam_xmat + 9*i);
        });
        collection(all, "light", model, mjOBJ_LIGHT, model->nlight, [&](Object& o, int i) {
          o.text("body", reference(model, mjOBJ_BODY, model->light_bodyid[i]));
          o.text("target", reference(model, mjOBJ_BODY, model->light_targetbodyid[i]));
          o.number("mode", model->light_mode[i]);
          o.number("type", model->light_type[i]); o.number("active", model->light_active[i]);
          o.number("castshadow", model->light_castshadow[i]); o.number("cutoff", model->light_cutoff[i]);
          o.number("exponent", model->light_exponent[i]); o.number("softness", model->light_softness[i]);
          o.array("attenuation", model->light_attenuation + 3*i, 3);
          o.array("pos", model->light_pos + 3*i, 3); o.array("dir", model->light_dir + 3*i, 3);
          o.array("ambient", model->light_ambient + 3*i, 3); o.array("diffuse", model->light_diffuse + 3*i, 3);
          o.array("specular", model->light_specular + 3*i, 3); o.array("xpos", data->light_xpos + 3*i, 3);
          o.array("xdir", data->light_xdir + 3*i, 3);
        });
        collection(all, "actuator", model, mjOBJ_ACTUATOR, model->nactuator, [&](Object& o, int i) {
          int type = model->actuator_trntype[i];
          int target = type == mjTRN_TENDON ? mjOBJ_TENDON : type == mjTRN_BODY ? mjOBJ_BODY :
                       type == mjTRN_SITE || type == mjTRN_SLIDERCRANK ? mjOBJ_SITE : mjOBJ_JOINT;
          o.number("trntype", type); o.text("target", reference(model, target, model->actuator_trnid[2*i]));
          o.text("refsite", reference(model, mjOBJ_SITE, model->actuator_trnid[2*i+1]));
          o.number("dyntype", model->actuator_dyntype[i]); o.number("gaintype", model->actuator_gaintype[i]);
          o.number("biastype", model->actuator_biastype[i]);
          o.array("dynprm", model->actuator_dynprm + mjNDYN*i, mjNDYN);
          o.array("gainprm", model->actuator_gainprm + mjNGAIN*i, mjNGAIN);
          o.array("biasprm", model->actuator_biasprm + mjNBIAS*i, mjNBIAS);
          o.array("gear", model->actuator_gear + 6*model->actuator_outadr[i], 6*model->actuator_outnum[i]);
          o.array("ctrlrange", model->actuator_ctrlrange + 2*model->actuator_ctrladr[i], 2*model->actuator_ctrlnum[i]);
          o.array("forcerange", model->actuator_forcerange + 2*i, 2);
          o.array("control", data->ctrl + model->actuator_ctrladr[i], model->actuator_ctrlnum[i]);
        });
        collection(all, "sensor", model, mjOBJ_SENSOR, model->nsensor, [&](Object& o, int i) {
          o.number("type", model->sensor_type[i]); o.number("dim", model->sensor_dim[i]);
          o.text("target", reference(model, model->sensor_objtype[i], model->sensor_objid[i]));
          o.text("reference", reference(model, model->sensor_reftype[i], model->sensor_refid[i]));
          o.number("cutoff", model->sensor_cutoff[i]);
        });
        collection(all, "tendon", model, mjOBJ_TENDON, model->ntendon, [&](Object& o, int i) {
          o.text("material", reference(model, mjOBJ_MATERIAL, model->tendon_matid[i]));
          o.number("stiffness", model->tendon_stiffness[i]); o.number("damping", model->tendon_damping[i]);
          o.array("range", model->tendon_range + 2*i, 2);
          o.number("length0", model->tendon_length0[i]);
          o.array("lengthspring", model->tendon_lengthspring + 2*i, 2);
          o.key("path"); std::cout << '[';
          for (int j = 0; j < model->tendon_num[i]; ++j) {
            if (j) std::cout << ',';
            int k = model->tendon_adr[i] + j, type = model->wrap_type[k];
            int obj = type == mjWRAP_JOINT ? mjOBJ_JOINT : type == mjWRAP_SITE ? mjOBJ_SITE : mjOBJ_GEOM;
            Object wrap;
            wrap.number("type", type); wrap.text("target", reference(model, obj, model->wrap_objid[k]));
            wrap.number("prm", model->wrap_prm[k]);
          }
          std::cout << ']';
        });
        collection(all, "pair", model, mjOBJ_PAIR, model->npair, [&](Object& o, int i) {
          o.text("geom1", reference(model, mjOBJ_GEOM, model->pair_geom1[i]));
          o.text("geom2", reference(model, mjOBJ_GEOM, model->pair_geom2[i]));
          o.number("dim", model->pair_dim[i]); o.array("friction", model->pair_friction + 5*i, 5);
          o.array("solref", model->pair_solref + mjNREF*i, mjNREF);
        });
        collection(all, "exclude", model, mjOBJ_EXCLUDE, model->nexclude, [&](Object& o, int i) {
          o.text("body1", reference(model, mjOBJ_BODY, model->exclude_signature[i] >> 16));
          o.text("body2", reference(model, mjOBJ_BODY, model->exclude_signature[i] & 65535));
        });
        collection(all, "equality", model, mjOBJ_EQUALITY, model->neq, [&](Object& o, int i) {
          o.number("type", model->eq_type[i]); o.number("active", model->eq_active0[i]);
          o.text("target1", reference(model, model->eq_objtype[i], model->eq_obj1id[i]));
          o.text("target2", reference(model, model->eq_objtype[i], model->eq_obj2id[i]));
          o.array("data", model->eq_data + mjNEQDATA*i, mjNEQDATA);
        });
        collection(all, "material", model, mjOBJ_MATERIAL, model->nmat, [&](Object& o, int i) {
          o.array("rgba", model->mat_rgba + 4*i, 4);
          for (int j = 0; j < mjNTEXROLE; ++j)
            o.text("texture" + std::to_string(j), reference(model, mjOBJ_TEXTURE, model->mat_texid[mjNTEXROLE*i+j]));
        });
        collection(all, "texture", model, mjOBJ_TEXTURE, model->ntex, [&](Object& o, int i) {
          o.number("type", model->tex_type[i]); o.number("width", model->tex_width[i]);
          o.number("height", model->tex_height[i]); o.number("nchannel", model->tex_nchannel[i]);
          o.number("colorspace", model->tex_colorspace[i]);
          o.array("pixels", model->tex_data + model->tex_adr[i], model->tex_width[i]*model->tex_height[i]*model->tex_nchannel[i]);
        });
        collection(all, "mesh", model, mjOBJ_MESH, model->nmesh, [&](Object& o, int i) {
          o.array("vertices", model->mesh_vert + 3*model->mesh_vertadr[i], 3*model->mesh_vertnum[i]);
          o.array("faces", model->mesh_face + 3*model->mesh_faceadr[i], 3*model->mesh_facenum[i]);
        });
        collection(all, "tuple", model, mjOBJ_TUPLE, model->ntuple, [&](Object& o, int i) {
          o.key("elements"); std::cout << '[';
          for (int j = 0; j < model->tuple_size[i]; ++j) {
            if (j) std::cout << ',';
            int k = model->tuple_adr[i] + j;
            Object element;
            element.text("target", reference(model, model->tuple_objtype[k], model->tuple_objid[k]));
            element.number("prm", model->tuple_objprm[k]);
          }
          std::cout << ']';
        });
      }
    }
    std::cout << '\n';
    mj_deleteData(data); mj_deleteModel(model);
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "Native probe: " << error.what() << '\n';
    return 1;
  }
}
