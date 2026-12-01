// Independent MuJoCo 3.16 model/marker oracle. Do not link Godot or feature code.
#include <mujoco/mujoco.h>
#include <mujoco/mjxmacro.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <map>
#include <memory>
#include <sstream>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
void require(bool value, const std::string &message) {
  if (!value) throw std::runtime_error(message);
}
std::string quote(const std::string &value) {
  std::ostringstream out;
  out << '"';
  for (unsigned char c : value) {
    if (c == '"' || c == '\\') out << '\\' << c;
    else if (c < 32) out << "\\u" << std::hex << std::setw(4)
                         << std::setfill('0') << int(c) << std::dec;
    else out << c;
  }
  return out.str() + '"';
}
const char *name(const mjModel *model, int type, int id) {
  const char *value = mj_id2name(model, type, id);
  return value ? value : "";
}
template<class T> void numbers(std::ostream &out, const T *data, int count) {
  out << '[';
  for (int i = 0; i < count; ++i) {
    require(std::isfinite(double(data[i])), "nonfinite output value");
    if (i) out << ',';
    out << +data[i];
  }
  out << ']';
}
using Input = std::map<std::string, std::vector<double>>;
Input read_input(const std::string &path) {
  std::ifstream stream(path);
  require(bool(stream), "cannot open numeric input: " + path);
  std::string header;
  std::getline(stream, header);
  require(header == "GMJ_ACTUATOR_ORACLE_INPUT 1", "unsupported input header");
  Input input;
  std::string line;
  while (std::getline(stream, line)) {
    if (line.empty() || line.front() == '#') continue;
    std::istringstream row(line);
    std::string key;
    int count = -1;
    row >> key >> count;
    require(!key.empty() && count >= 0 && count <= 10000000,
            "invalid input row: " + line);
    std::vector<double> values(count);
    for (double &value : values) {
      require(bool(row >> value) && std::isfinite(value),
              "missing/nonfinite numeric input: " + key);
    }
    std::string extra;
    require(!(row >> extra), "unexpected input suffix: " + key);
    require(input.emplace(key, std::move(values)).second,
            "duplicate input key: " + key);
  }
  return input;
}
const std::vector<double> &field(const Input &input, const std::string &key,
                                 int count) {
  auto entry = input.find(key);
  require(entry != input.end() && int(entry->second.size()) == count,
          "input dimension mismatch: " + key);
  return entry->second;
}
template<class T> void copy_field(const Input &input, const std::string &key,
                                  T *target, int count) {
  const auto &values = field(input, key, count);
  for (int i = 0; i < count; ++i) target[i] = T(values[i]);
}
struct Scene {
  mjvScene value;
  explicit Scene(const mjModel *model) {
    mjv_defaultScene(&value);
    mjv_makeScene(model, &value, 20000);
  }
  ~Scene() { mjv_freeScene(&value); }
};
template<class T> void restore_bytes(const std::string &path, T *target) {
  std::ifstream stream(path, std::ios::binary | std::ios::ate);
  require(bool(stream) && stream.tellg() == std::streamoff(sizeof(T)),
          "native ABI byte size mismatch: " + path);
  stream.seekg(0);
  require(bool(stream.read(reinterpret_cast<char *>(target), sizeof(T))),
          "cannot read complete native ABI record: " + path);
}
void check_bindings(const mjModel *model, const std::string &path) {
  std::ifstream stream(path);
  require(bool(stream), "cannot open source bindings: " + path);
  std::string header;
  std::getline(stream, header);
  const bool detailed = header == "GMJ_ACTUATOR_BINDINGS 2";
  require(detailed || header == "GMJ_ACTUATOR_BINDINGS 1", "unsupported bindings header");
  std::string line;
  int count = 0;
  std::set<std::string> source_ids, native_names;
  while (std::getline(stream, line)) {
    if (line.empty()) continue;
    std::istringstream row(line);
    std::string source_id, actuator, joint, kind;
    int joint_type = -1;
    require(bool(row >> std::quoted(source_id) >> std::quoted(actuator)
                     >> std::quoted(joint) >> std::quoted(kind) >> joint_type),
            "invalid source binding row");
    int a = mj_name2id(model, mjOBJ_ACTUATOR, actuator.c_str());
    int j = mj_name2id(model, mjOBJ_JOINT, joint.c_str());
    require(a >= 0 && j >= 0 && !source_id.empty(), "missing source binding: " + actuator);
    require(source_ids.insert(source_id).second && native_names.insert(actuator).second,
            "duplicate source/native actuator identity: " + actuator);
    if (!detailed) require(a == count, "source/native actuator order mismatch: " + actuator);
    require(model->actuator_trntype[a] == mjTRN_JOINT &&
            model->actuator_trnid[2*a] == j && model->jnt_type[j] == joint_type,
            "source/native transmission mismatch: " + actuator);
    require(model->actuator_ctrlnum[a] == 1 && model->actuator_outnum[a] == 1,
            "scalar source compiled to non-scalar actuator: " + actuator);
    if (detailed) {
      auto near = [&](double actual, double expected, const char *what) {
        require(std::isfinite(expected) && std::abs(actual-expected) <=
                1e-12+1e-10*std::max(std::abs(actual),std::abs(expected)),
                std::string("independent source ")+what+" mismatch: "+actuator);
      };
      const int c = model->actuator_ctrladr[a], o = model->actuator_outadr[a];
      require(c >= 0 && c < model->nu && o >= 0 && o < model->nout,
              "invalid scalar input/output address");
      for (int k = 0; k < 6; ++k) {
        double expected;
        require(bool(row >> expected), "missing independent source gear");
        near(model->actuator_gear[6*o+k], expected, "gear");
      }
      double gain, bias1, bias2, lo, hi, flo, fhi;
      int ctrl_limited, force_limited;
      require(bool(row >> gain >> bias1 >> bias2 >> ctrl_limited >> lo >> hi
                       >> force_limited >> flo >> fhi), "missing source gains/limits");
      require(kind == "motor" || kind == "position" || kind == "velocity", "unknown scalar family");
      require(model->actuator_dyntype[a] == mjDYN_NONE &&
              model->actuator_gaintype[a] == mjGAIN_FIXED &&
              model->actuator_biastype[a] == (kind == "motor" ? mjBIAS_NONE : mjBIAS_AFFINE),
              "independent source family mismatch: " + actuator);
      near(model->actuator_gainprm[mjNGAIN*a], gain, "gain");
      near(model->actuator_biasprm[mjNBIAS*a+1], bias1, "position bias");
      near(model->actuator_biasprm[mjNBIAS*a+2], bias2, "velocity bias");
      require(model->actuator_ctrllimited[c] == ctrl_limited &&
              model->actuator_forcelimited[a] == force_limited, "independent source limiter mismatch");
      near(model->actuator_ctrlrange[2*c], lo, "control lower bound");
      near(model->actuator_ctrlrange[2*c+1], hi, "control upper bound");
      near(model->actuator_forcerange[2*a], flo, "force lower bound");
      near(model->actuator_forcerange[2*a+1], fhi, "force upper bound");
      std::string extra;
      require(!(row >> extra), "unexpected source binding suffix");
    }
    ++count;
  }
  require(count == model->nactuator, "source/native actuator count mismatch");
}

void emit(std::ostream &out, const mjModel *m, const mjData *d,
          const mjvOption &option, const mjvScene &scene, bool frozen, int category_mask,
          bool raw = false, bool dynamics = false) {
  out << std::setprecision(17) << "{\"schema\":1,\"version\":" << quote(mj_versionString())
      << ",\"phase\":" << quote(raw ? "actual_frozen_scene_bytes" : dynamics ? "same_schedule_frozen_display" : frozen ? "explicit_forward_then_frozen_joint_kinematics" :
                                          "explicit_forward_from_captured_state")
      << ",\"category_mask\":" << category_mask
      << ",\"operations\":[";
  if (dynamics) out << "\"mjv_copyData\",\"mjv_updateScene\"";
  else {
    out << "\"mj_loadModel\",\"mj_makeData\",\"restore_captured_state\",\"mj_forward\",";
    if (frozen) out << "\"restore_captured_joint_kinematics\",";
    out << "\"mjv_updateScene\"";
  }
  if (raw) out << ",\"decode_actual_frozen_scene_bytes\"";
  out << "],\"inventory\":{\"nbody\":" << m->nbody
      << ",\"njnt\":" << m->njnt << ",\"ngeom\":" << m->ngeom
      << ",\"nq\":" << m->nq << ",\"nv\":" << m->nv
      << ",\"nactuator\":" << m->nactuator << ",\"nu\":" << m->nu
      << ",\"nout\":" << m->nout << ",\"na\":" << m->na
      << ",\"neq\":" << m->neq << ",\"nmesh\":" << m->nmesh
      << ",\"nsensor\":" << m->nsensor << "},\"physics_options\":{";
#define X(type, field, count) out << quote(#field) << ':'; numbers(out, &m->opt.field, count); out << ',';
#define XVEC(type, field, count) out << quote(#field) << ':'; numbers(out, m->opt.field, count); out << ',';
  MJOPTION_FIELDS
#undef XVEC
#undef X
  out << "\"end\":[]},\"physics\":{\"timestep\":"
      << m->opt.timestep << ",\"integrator\":" << m->opt.integrator
      << ",\"solver\":" << m->opt.solver << ",\"gravity\":";
  numbers(out, m->opt.gravity, 3);
  out << "},\"scales\":{\"meansize\":" << m->stat.meansize
      << ",\"actuatorlength\":" << m->vis.scale.actuatorlength
      << ",\"actuatorwidth\":" << m->vis.scale.actuatorwidth << ",\"actuator\":";
  numbers(out, m->vis.rgba.actuator, 4);
  out << ",\"actuatornegative\":"; numbers(out, m->vis.rgba.actuatornegative, 4);
  out << ",\"actuatorpositive\":"; numbers(out, m->vis.rgba.actuatorpositive, 4);
  out << "},\"options\":{\"actuator\":" << (option.flags[mjVIS_ACTUATOR] ? "true" : "false")
      << ",\"activation\":" << (option.flags[mjVIS_ACTIVATION] ? "true" : "false")
      << ",\"groups\":"; numbers(out, option.actuatorgroup, mjNGROUP);
  out << ",\"flags\":"; numbers(out, option.flags, mjNVISFLAG);
  out << "},\"state\":{\"time\":" << d->time << ",\"qpos\":";
  numbers(out, d->qpos, m->nq);
  out << ",\"qvel\":"; numbers(out, d->qvel, m->nv);
  out << ",\"ctrl\":"; numbers(out, d->ctrl, m->nu);
  out << ",\"act\":"; numbers(out, d->act, m->na);
  out << "},\"warnings\":[";
  for (int i = 0; i < mjNWARNING; ++i) {
    if (i) out << ',';
    out << d->warning[i].number;
  }
  out << "],\"joints\":[";
  for (int j = 0; j < m->njnt; ++j) {
    if (j) out << ',';
    out << "{\"index\":" << j << ",\"name\":" << quote(name(m, mjOBJ_JOINT, j))
        << ",\"type\":" << m->jnt_type[j] << ",\"body\":" << m->jnt_bodyid[j]
        << ",\"qpos_address\":" << m->jnt_qposadr[j]
        << ",\"dof_address\":" << m->jnt_dofadr[j]
        << ",\"limited\":" << +m->jnt_limited[j] << ",\"range\":";
    numbers(out, m->jnt_range + 2*j, 2);
    out << ",\"anchor\":"; numbers(out, d->xanchor + 3*j, 3);
    out << ",\"axis\":"; numbers(out, d->xaxis + 3*j, 3);
    out << ",\"actuator_force_limited\":" << +m->jnt_actfrclimited[j]
        << ",\"actuator_force_range\":"; numbers(out, m->jnt_actfrcrange + 2*j, 2);
    out << '}';
  }
  out << "],\"bodies\":[";
  for (int b = 0; b < m->nbody; ++b) {
    if (b) out << ',';
    out << "{\"index\":" << b << ",\"name\":" << quote(name(m, mjOBJ_BODY, b))
        << ",\"parent\":" << m->body_parentid[b] << ",\"mass\":" << m->body_mass[b]
        << ",\"inertia\":"; numbers(out, m->body_inertia + 3*b, 3);
    out << '}';
  }
  out << "],\"geoms\":[";
  for (int g = 0; g < m->ngeom; ++g) {
    if (g) out << ',';
    out << "{\"index\":" << g << ",\"name\":" << quote(name(m, mjOBJ_GEOM, g))
        << ",\"body\":" << m->geom_bodyid[g] << ",\"type\":" << m->geom_type[g]
        << ",\"contype\":" << m->geom_contype[g] << ",\"conaffinity\":" << m->geom_conaffinity[g] << '}';
  }
  out << "],\"actuators\":[";
  for (int a = 0; a < m->nactuator; ++a) {
    if (a) out << ',';
    int c = m->actuator_ctrladr[a], o = m->actuator_outadr[a];
    int j = m->actuator_trnid[2*a];
    out << "{\"index\":" << a << ",\"name\":" << quote(name(m, mjOBJ_ACTUATOR, a))
        << ",\"transmission_type\":" << m->actuator_trntype[a]
        << ",\"target_joint\":" << quote(m->actuator_trntype[a] == mjTRN_JOINT ? name(m, mjOBJ_JOINT, j) : "")
        << ",\"group\":" << m->actuator_group[a]
        << ",\"control_address\":" << c << ",\"control_count\":" << m->actuator_ctrlnum[a]
        << ",\"output_address\":" << o << ",\"output_count\":" << m->actuator_outnum[a]
        << ",\"activation_address\":" << m->actuator_actadr[a]
        << ",\"activation_count\":" << m->actuator_actnum[a]
        << ",\"gain_type\":" << m->actuator_gaintype[a]
        << ",\"bias_type\":" << m->actuator_biastype[a]
        << ",\"dynamics_type\":" << m->actuator_dyntype[a]
        << ",\"ctrl_limited\":" << +m->actuator_ctrllimited[c]
        << ",\"force_limited\":" << +m->actuator_forcelimited[a] << ",\"gear\":";
    numbers(out, m->actuator_gear + 6*o, 6);
    out << ",\"ctrl_range\":"; numbers(out, m->actuator_ctrlrange + 2*c, 2);
    out << ",\"force_range\":"; numbers(out, m->actuator_forcerange + 2*a, 2);
    out << ",\"gain_parameters\":"; numbers(out, m->actuator_gainprm + mjNGAIN*a, mjNGAIN);
    out << ",\"bias_parameters\":"; numbers(out, m->actuator_biasprm + mjNBIAS*a, mjNBIAS);
    out << ",\"dynamics_parameters\":"; numbers(out, m->actuator_dynprm + mjNDYN*a, mjNDYN);
    out << '}';
  }
  out << "],\"records\":[";
  bool first = true;
  for (int i = 0; i < scene.ngeom; ++i) {
    const mjvGeom &g = scene.geoms[i];
    if (g.objtype != mjOBJ_ACTUATOR) continue;
    require(g.objid >= 0 && g.objid < m->nactuator, "invalid native marker object id");
    int a = g.objid, j = m->actuator_trnid[2*a];
    bool direct = m->actuator_trntype[a] == mjTRN_JOINT;
    bool supported = direct && j >= 0 && j < m->njnt &&
                     (m->jnt_type[j] == mjJNT_HINGE || m->jnt_type[j] == mjJNT_SLIDE) &&
                     m->actuator_ctrlnum[a] == 1 && m->actuator_outnum[a] == 1;
    if (!first) out << ',';
    first = false;
    out << "{\"scene_index\":" << i << ",\"type\":" << g.type
        << ",\"objtype\":" << g.objtype << ",\"objid\":" << a
        << ",\"category\":" << g.category << ",\"segid\":" << g.segid
        << ",\"native_name\":" << quote(name(m, mjOBJ_ACTUATOR, a))
        << ",\"supported_joint\":" << (supported ? "true" : "false")
        << ",\"transmission_type\":" << m->actuator_trntype[a]
        << ",\"target_joint\":" << quote(direct ? name(m, mjOBJ_JOINT, j) : "")
        << ",\"target_joint_type\":" << (direct ? m->jnt_type[j] : -1)
        << ",\"control_address\":" << m->actuator_ctrladr[a]
        << ",\"control_count\":" << m->actuator_ctrlnum[a]
        << ",\"output_address\":" << m->actuator_outadr[a]
        << ",\"output_count\":" << m->actuator_outnum[a]
        << ",\"label\":" << quote(g.label) << ",\"position_native\":";
    numbers(out, g.pos, 3);
    out << ",\"matrix_native\":"; numbers(out, g.mat, 9);
    out << ",\"size\":"; numbers(out, g.size, 3);
    out << ",\"color\":"; numbers(out, g.rgba, 4);
    out << '}';
  }
  out << "],\"scene_geom_count\":" << scene.ngeom << "}\n";
}
// D replay observes the real integration boundary. In particular, do not add a
// fresh forward to the terminal sample or restore Godot's derived marker arrays.
void dynamics_snapshot(std::ostream &out, const mjModel *m, const mjData *d,
                       const char *phase) {
  std::vector<mjtNum> integration(mj_stateSize(m, mjSTATE_INTEGRATION));
  mj_getState(m, d, integration.data(), mjSTATE_INTEGRATION);
  out << std::setprecision(17) << "{\"phase\":" << quote(phase)
      << ",\"mask\":" << mjSTATE_INTEGRATION << ",\"time\":" << d->time
      << ",\"integration\":";
  numbers(out, integration.data(), int(integration.size()));
  out << ",\"qpos\":"; numbers(out, d->qpos, m->nq);
  out << ",\"qvel\":"; numbers(out, d->qvel, m->nv);
  out << ",\"ctrl\":"; numbers(out, d->ctrl, m->nu);
  out << ",\"act\":"; numbers(out, d->act, m->na);
  out << ",\"qacc_warmstart\":"; numbers(out, d->qacc_warmstart, m->nv);
  out << ",\"actuator_force\":"; numbers(out, d->actuator_force, m->nout);
  out << ",\"qfrc_actuator\":"; numbers(out, d->qfrc_actuator, m->nv);
  out << ",\"qfrc_constraint\":"; numbers(out, d->qfrc_constraint, m->nv);
  out << ",\"qfrc_applied\":"; numbers(out, d->qfrc_applied, m->nv);
  out << ",\"xfrc_applied\":"; numbers(out, d->xfrc_applied, 6*m->nbody);
  out << ",\"ncon\":" << d->ncon << ",\"warnings\":[";
  for (int w = 0; w < mjNWARNING; ++w) {
    if (w) out << ',';
    out << d->warning[w].number;
  }
  out << "]}";
}

void dynamics_replay(mjModel *m, const Input &input,
                     const std::map<std::string, std::string> &args) {
  require(m->na == 0 && m->nmocap == 0, "dynamics cases must be stateless without mocap");
  const auto &state = field(input, "integration", mj_stateSize(m, mjSTATE_INTEGRATION));
  size_t used = 0;
  int steps = std::stoi(args.at("--steps"), &used);
  require(used == args.at("--steps").size() && steps >= 0 && steps <= 1000,
          "dynamics step count must be an integer in 0..1000");
  std::unique_ptr<mjData, decltype(&mj_deleteData)> data(mj_makeData(m), mj_deleteData);
  require(bool(data), "cannot allocate dynamics reference data");
  mjData *d = data.get();
  mj_setState(m, d, state.data(), mjSTATE_INTEGRATION);
  // Production reset forwards a fresh candidate and then zeros warm start.
  // Reconstruct those derived caches, retaining every captured integration bit.
  mj_forward(m, d);
  mj_setState(m, d, state.data(), mjSTATE_INTEGRATION);
  std::ofstream out(args.at("--out"));
  require(bool(out), "cannot open dynamics output");
  out << "{\"schema\":2,\"version\":" << quote(mj_versionString())
      << ",\"steps\":" << steps << ",\"schedule\":[\"restore_reset_integration\","
         "\"reconstruct_reset_derived_caches\",\"restore_reset_integration\","
         "\"checked_ctrl_assignment\",\"exact_mj_step_batch\",";
  if (steps) out << "\"normal_batch_final_mj_forward\",";
  out << "\"mjv_copyData\",\"mjv_updateScene\"],\"initial\":";
  dynamics_snapshot(out, m, d, "initial_after_reset");
  copy_field(input, "ctrl", d->ctrl, m->nu);
  out << ",\"input\":";
  dynamics_snapshot(out, m, d, "input_after_control");
  out << ",\"trajectory\":[";
  for (int n = 0; n < steps; ++n) {
    mj_step(m, d);
    if (n) out << ',';
    dynamics_snapshot(out, m, d, "after_exact_step");
  }
  out << ']';
  out << ",\"terminal\":";
  dynamics_snapshot(out, m, d, "terminal_pre_batch_forward");
  if (steps) mj_forward(m, d);
  out << ",\"post\":";
  dynamics_snapshot(out, m, d, steps ? "post_batch_forward" : "zero_step_no_forward");
  mjvOption option;
  mjv_defaultOption(&option);
  if (input.count("flags")) copy_field(input, "flags", option.flags, mjNVISFLAG);
  copy_field(input, "groups", option.actuatorgroup, mjNGROUP);
  mjvCamera camera;
  mjv_defaultCamera(&camera);
  mjv_defaultFreeCamera(m, &camera);
  std::unique_ptr<mjData, decltype(&mj_deleteData)> display(mj_makeData(m), mj_deleteData);
  require(bool(display), "cannot allocate visualization data");
  mjv_copyData(display.get(), m, d);
  Scene scene(m);
  mjv_updateScene(m, display.get(), &option, nullptr, &camera, mjCAT_ALL, &scene.value);
  out << ",\"display\":";
  emit(out, m, display.get(), option, scene.value, false, mjCAT_ALL, false, true);
  out << "}\n";
  require(bool(out), "failed writing complete dynamics output");
  for (int w = 0; w < mjNWARNING; ++w)
    require(d->warning[w].number == 0 && display->warning[w].number == 0,
            "native warning during declared dynamics schedule");
  // Decode the real frozen frame independently, retaining the same model ABI.
  if (args.count("--raw-geoms")) {
    require(args.count("--raw-out"), "--raw-geoms requires --raw-out");
    std::ifstream raw(args.at("--raw-geoms"), std::ios::binary | std::ios::ate);
    require(bool(raw), "cannot open actual dynamics frame");
    std::streamoff bytes = raw.tellg();
    require(bytes >= 0 && bytes % sizeof(mjvGeom) == 0 &&
            bytes <= std::streamoff(20000*sizeof(mjvGeom)), "invalid actual frame ABI/size");
    std::vector<mjvGeom> geoms(size_t(bytes/sizeof(mjvGeom)));
    raw.seekg(0);
    require(bytes == 0 || bool(raw.read(reinterpret_cast<char *>(geoms.data()), bytes)), "truncated actual frame");
    mjvScene observed = scene.value;
    observed.geoms = geoms.data(); observed.ngeom = int(geoms.size());
    std::ofstream raw_out(args.at("--raw-out"));
    require(bool(raw_out), "cannot open actual frame decode output");
    emit(raw_out, m, display.get(), option, observed, false, mjCAT_ALL, true, true);
    require(bool(raw_out), "failed writing actual frame decode");
  }
}
}  // namespace

int main(int argc, char **argv) {
  try {
    require(mj_version() == 3016000 && std::string(mj_versionString()) == "3.16.0",
            "requires pinned MuJoCo 3.16.0");
    std::map<std::string, std::string> args;
    for (int i = 1; i < argc; i += 2) {
      require(i + 1 < argc && args.emplace(argv[i], argv[i+1]).second, "invalid/repeated CLI option");
    }
    for (const auto &entry : args)
      require(entry.first == "--mjb" || entry.first == "--input" ||
              entry.first == "--bindings" || entry.first == "--out" ||
              entry.first == "--visual" || entry.first == "--stat" ||
              entry.first == "--raw-geoms" || entry.first == "--raw-out" ||
              entry.first == "--steps", "unknown CLI option: " + entry.first);
    require(args.count("--mjb") && args.count("--input") && args.count("--out"),
            "usage: native_oracle --mjb actual.mjb --input inputs.txt [--bindings bindings.txt] --out records.json");
    Input input = read_input(args.at("--input"));
    std::unique_ptr<mjModel, decltype(&mj_deleteModel)> model(mj_loadModel(args.at("--mjb").c_str(), nullptr), mj_deleteModel);
    require(bool(model), "cannot load actual MJB");
    mjModel *m = model.get();
    require(m->nplugin == 0, "oracle fixtures must not invoke plugins");
    if (args.count("--visual")) restore_bytes(args.at("--visual"), &m->vis);
    if (args.count("--stat")) restore_bytes(args.at("--stat"), &m->stat);
    if (args.count("--bindings")) check_bindings(m, args.at("--bindings"));
    if (args.count("--steps")) {
      require(args.count("--bindings"), "dynamics replay requires independent source bindings");
      dynamics_replay(m, input, args);
      std::cout << "ACTUATOR_DYNAMICS_ORACLE_PASS steps=" << args.at("--steps") << '\n';
      return 0;
    }
    std::unique_ptr<mjData, decltype(&mj_deleteData)> data(mj_makeData(m), mj_deleteData);
    require(bool(data), "cannot allocate native data");
    mjData *d = data.get();
    if (input.count("integration")) {
      const auto &state = field(input, "integration", mj_stateSize(m, mjSTATE_INTEGRATION));
      mj_setState(m, d, state.data(), mjSTATE_INTEGRATION);
    }
    copy_field(input, "qpos", d->qpos, m->nq);
    copy_field(input, "qvel", d->qvel, m->nv);
    copy_field(input, "ctrl", d->ctrl, m->nu);
    copy_field(input, "act", d->act, m->na);
    d->time = field(input, "time", 1)[0];
    require(d->time >= 0, "negative time");
    for (const char *key : {"meansize", "actuatorlength", "actuatorwidth"}) {
      if (!input.count(key)) continue;
      double v = field(input, key, 1)[0];
      require(v >= 0, "negative visual scale");
      if (std::string(key) == "meansize") m->stat.meansize = v;
      if (std::string(key) == "actuatorlength") m->vis.scale.actuatorlength = float(v);
      if (std::string(key) == "actuatorwidth") m->vis.scale.actuatorwidth = float(v);
    }
    if (input.count("rgba_actuator")) copy_field(input, "rgba_actuator", m->vis.rgba.actuator, 4);
    if (input.count("rgba_negative")) copy_field(input, "rgba_negative", m->vis.rgba.actuatornegative, 4);
    if (input.count("rgba_positive")) copy_field(input, "rgba_positive", m->vis.rgba.actuatorpositive, 4);
    mj_forward(m, d);
    bool frozen = input.count("display_xanchor") || input.count("display_xaxis");
    if (frozen) {
      copy_field(input, "display_xanchor", d->xanchor, 3*m->njnt);
      copy_field(input, "display_xaxis", d->xaxis, 3*m->njnt);
    }
    mjvOption option;
    mjv_defaultOption(&option);
    if (input.count("flags")) copy_field(input, "flags", option.flags, mjNVISFLAG);
    option.flags[mjVIS_ACTUATOR] = field(input, "actuator", 1)[0] != 0;
    option.flags[mjVIS_ACTIVATION] = field(input, "activation", 1)[0] != 0;
    copy_field(input, "groups", option.actuatorgroup, mjNGROUP);
    mjvCamera camera;
    mjv_defaultCamera(&camera);
    mjv_defaultFreeCamera(m, &camera);
    Scene scene(m);
    int category_mask = int(field(input, "category_mask", 1)[0]);
    require(category_mask == mjCAT_DECOR || category_mask == mjCAT_ALL,
            "unsupported visualization category mask");
    mjv_updateScene(m, d, &option, nullptr, &camera, category_mask, &scene.value);
    for (int i = 0; i < mjNWARNING; ++i)
      require(d->warning[i].number == 0, "native warning from reset baseline");
    std::ofstream out(args.at("--out"));
    require(bool(out), "cannot open output");
    emit(out, m, d, option, scene.value, frozen, category_mask);
    require(bool(out), "failed writing complete output");
    if (args.count("--raw-geoms")) {
      require(args.count("--raw-out"), "--raw-geoms requires --raw-out");
      std::ifstream raw(args.at("--raw-geoms"), std::ios::binary | std::ios::ate);
      require(bool(raw), "cannot open actual frozen scene bytes");
      std::streamoff bytes = raw.tellg();
      require(bytes >= 0 && bytes % sizeof(mjvGeom) == 0 &&
              bytes <= std::streamoff(20000 * sizeof(mjvGeom)), "invalid frozen mjvGeom ABI/size");
      std::vector<mjvGeom> geoms(size_t(bytes / sizeof(mjvGeom)));
      raw.seekg(0);
      require(bytes == 0 || bool(raw.read(reinterpret_cast<char *>(geoms.data()), bytes)), "truncated frozen scene bytes");
      mjvScene observed = scene.value;
      observed.geoms = geoms.data(); observed.ngeom = int(geoms.size());
      std::ofstream raw_out(args.at("--raw-out"));
      require(bool(raw_out), "cannot open raw-native output");
      emit(raw_out, m, d, option, observed, frozen, category_mask, true);
      require(bool(raw_out), "failed writing complete raw-native output");
    }
    std::cout << "ACTUATOR_ORACLE_PASS model_actuators=" << m->nactuator
              << " scene_geoms=" << scene.value.ngeom << '\n';
    return 0;
  } catch (const std::exception &error) {
    std::cerr << "ACTUATOR_ORACLE_FAIL " << error.what() << '\n';
    return 1;
  }
}
