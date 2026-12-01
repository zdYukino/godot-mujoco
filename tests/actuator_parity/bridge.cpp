// Default-OFF observation bridge. Integration always uses the production queue.
#include "bridge.h"
#include "../../src/physics/mj_physics_server.h"
#include "../../src/physics/mj_dictionary_compat.h"
#include "../../src/viewer/mj_runtime_viewer.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <fstream>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>

namespace godot {
namespace {
int64_t now_ms() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}
template<class T> Array values(const T *p, int n) {
  Array out;
  for (int i = 0; i < n; ++i) out.push_back(double(p[i]));
  return out;
}
PackedFloat64Array integration(const MjSpace &s) {
  PackedFloat64Array result;
  result.resize(mj_stateSize(s.model, mjSTATE_INTEGRATION));
  mj_getState(s.model, s.data, result.ptrw(), mjSTATE_INTEGRATION);
  return result;
}
Dictionary snapshot(const MjSpace &s, const char *phase) {
  const auto *m = s.model;
  const auto *d = s.data;
  Dictionary out;
  out["phase"] = phase; out["mask"] = mjSTATE_INTEGRATION;
  out["integration"] = integration(s); out["time"] = d->time;
  out["qpos"] = values(d->qpos, m->nq); out["qvel"] = values(d->qvel, m->nv);
  out["ctrl"] = values(d->ctrl, m->nu); out["act"] = values(d->act, m->na);
  out["qacc_warmstart"] = values(d->qacc_warmstart, m->nv);
  out["actuator_force"] = values(d->actuator_force, m->nout);
  out["qfrc_actuator"] = values(d->qfrc_actuator, m->nv);
  out["qfrc_constraint"] = values(d->qfrc_constraint, m->nv);
  out["qfrc_applied"] = values(d->qfrc_applied, m->nv);
  out["xfrc_applied"] = values(d->xfrc_applied, 6*m->nbody);
  Array warnings;
  for (int i = 0; i < mjNWARNING; ++i) warnings.push_back(d->warning[i].number);
  out["warnings"] = warnings; out["ncon"] = d->ncon;
  out["world_revision"] = int64_t(s.revision);
  out["mapping_generation"] = int64_t(s.mapping_generation);
  out["state_generation"] = int64_t(s.state_generation);
  return out;
}
bool zero(const mjtNum *p, int n) {
  for (int i = 0; i < n; ++i) if (p[i] != 0) return false;
  return true;
}
}

struct GmjActuatorLease {
  int64_t token = 0, deadline = 0, request = 0;
  uint64_t revision = 0, mapping = 0, state = 0, design = 0;
  String command;
  int steps = 0;
  bool completed = false;
  PackedFloat64Array expected;
  Array trajectory;
  Dictionary initial, input, terminal, post;
};

void gmj_actuator_parity_revoke(MjSpace &s) { s.actuator_parity.reset(); }
namespace {
bool valid(MjSpace &s, bool check_state) {
  auto lease = s.actuator_parity;
  if (!lease) return false;
  bool invalid = now_ms() >= lease->deadline || !s.active || !s.paused ||
      !s.model || !s.data || s.dirty || s.design_blocked || s.candidate ||
      lease->revision != s.revision || lease->mapping != s.mapping_generation ||
      lease->state != s.state_generation || lease->design != s.design_revision ||
      (s.pending_step_request && s.pending_step_request != lease->request) ||
      (s.viewer && (s.viewer->num_threads || s.viewer->noise_std != 0 ||
                    s.viewer->perturb.active || s.viewer->scrub != 0));
  if (!invalid && check_state && !lease->expected.is_empty())
    invalid = integration(s) != lease->expected;
  if (invalid) { gmj_actuator_parity_revoke(s); return false; }
  return true;
}
}
bool gmj_actuator_parity_tick(MjSpace &s) { return valid(s, true); }
bool gmj_actuator_parity_allow(MjSpace &s, int64_t request, int64_t token) {
  if (token) return gmj_actuator_parity_tick(s) &&
      s.actuator_parity->token == token && s.actuator_parity->request == request;
  // An independent production command retains its behavior but ends the case
  // before it can reset/forward/change the leased state.
  gmj_actuator_parity_revoke(s);
  return true;
}
void gmj_actuator_parity_cancel(MjSpace &s, int64_t request) {
  if (s.actuator_parity && s.actuator_parity->request == request)
    gmj_actuator_parity_revoke(s);
}
void gmj_actuator_parity_command(MjSpace &s, int64_t id,
                                const String &command, const String &error) {
  auto lease = s.actuator_parity;
  if (!lease) return;
  if (lease->request != id || !error.is_empty()) {
    gmj_actuator_parity_revoke(s); return;
  }
  if (command == "reset_initial") {
    lease->state = s.state_generation;
    if (!valid(s, false)) return;
    replace_dictionary(lease->initial, snapshot(s, "initial_after_reset"));
    lease->expected = integration(s); lease->request = 0;
  } else if (command != "step") gmj_actuator_parity_revoke(s);
}
void gmj_actuator_parity_sample(MjSpace &s) {
  auto lease = s.actuator_parity;
  if (lease && lease->command == "step" && lease->request && valid(s, false))
    lease->trajectory.push_back(snapshot(s, "after_exact_step"));
}
void gmj_actuator_parity_terminal(MjSpace &s, const String &error) {
  auto lease = s.actuator_parity;
  if (!lease) return;
  if (!error.is_empty() || s.pending_step_request != lease->request ||
      lease->command != "step" || lease->trajectory.size() != lease->steps ||
      !valid(s, false)) { gmj_actuator_parity_revoke(s); return; }
  replace_dictionary(lease->terminal, snapshot(s, "terminal_pre_batch_forward"));
  lease->expected = integration(s); lease->request = 0;
}
void gmj_actuator_parity_post(MjSpace &s) {
  auto lease = s.actuator_parity;
  if (lease && !lease->terminal.is_empty() && valid(s, false)) {
    replace_dictionary(lease->post, snapshot(s, "post_batch_forward"));
    lease->expected = integration(s); lease->completed = true;
  }
}

Dictionary MjPhysicsServer3D::scene_test_actuator_parity(
    const RID &rid, const String &action, const Dictionary &payload) {
  Dictionary out;
  out["success"] = false;
  auto *s = space(rid);
  auto fail = [&](const String &error) {
    // Stale callers cannot revoke a newer owner's lease.
    if (s && s->actuator_parity &&
        int64_t(payload.get("token", int64_t(0))) == s->actuator_parity->token)
      gmj_actuator_parity_revoke(*s);
    out["error"] = error; return out;
  };
  if (Engine::get_singleton()->is_editor_hint() || flushing ||
      OS::get_singleton()->get_thread_caller_id() != OS::get_singleton()->get_main_thread_id() ||
      bool(ProjectSettings::get_singleton()->get_setting("physics/3d/run_on_separate_thread", false)))
    return fail("Actuator parity requires an isolated main-thread runtime outside callbacks");
  if (!s) return fail("Actuator parity world was removed");
  gmj_actuator_parity_tick(*s);
  // This is explicit retirement of a test-owned CPU frame, never a fabricated
  // presentation ACK. The actual mjv_copyData -> mjv_updateScene path runs once.
  auto frame = [&]() {
    Dictionary packet = scene_viewer_frame(rid, -1, Dictionary());
    if (s->viewer && packet.has("frame_id")) {
      const int64_t id = packet["frame_id"];
      auto &frames = s->viewer->frames;
      for (auto it = frames.begin(); it != frames.end(); ++it)
        if ((*it)->id == id && !(*it)->pins) { frames.erase(it); break; }
    }
    packet["retirement"] = "test_owned_cpu_frame_not_presented";
    return packet;
  };
  if (action == "status") {
    out["active"] = bool(s->actuator_parity); out["success"] = true; return out;
  }
  if (action == "frame") {
    if (s->actuator_parity) return fail("Use capture for a leased terminal frame");
    out["packet"] = frame();
  } else if (action == "acquire") {
    if (s->actuator_parity) return fail("A numerical lease already owns this world");
    if (!active || !s->active || !s->paused || !s->model || !s->data ||
        !s->authored_options || s->dirty || s->design_blocked || s->candidate ||
        s->pending_step_request || s->single_steps || s->model->nplugin ||
        s->model->nmocap || s->model->na || s->data->threadpool)
      return fail("Lease requires a ready paused stateless world with zero threads/plugins/mocap");
    if (s->viewer && (s->viewer->num_threads || s->viewer->noise_std != 0 ||
                      s->viewer->perturb.active || s->viewer->scrub != 0))
      return fail("Lease excludes noise, perturbation, replay and native worker threads");
    if (mjcb_control || mjcb_passive || mjcb_sensor || mjcb_act_dyn || mjcb_act_gain || mjcb_act_bias)
      return fail("Lease excludes independent MuJoCo callback producers");
    if (!zero(s->data->qfrc_applied, s->model->nv) ||
        !zero(s->data->xfrc_applied, 6*s->model->nbody))
      return fail("Lease excludes externally applied forces");
    for (auto &entry : bodies) if (entry.second->space == rid &&
        (entry.second->mode == BODY_MODE_RIGID || entry.second->integration_callback.is_valid()))
      return fail("Lease excludes Godot rigid-body force/damping/callback producers");
    for (auto &entry : native_joints) if (native_joint_active(entry.second, rid))
      return fail("Lease excludes Godot native-joint drive producers");
    {
      std::lock_guard<std::mutex> lock(requests_mutex);
      for (auto &request : world_commands) if (request.space == rid) return fail("World command is pending");
      for (auto &request : viewer_commands) if (request.space == rid) return fail("Viewer command is pending");
      for (auto &request : control_commits) if (request.space == rid) return fail("Control preset is pending");
    }
    int timeout = payload.get("timeout_ms", 5000);
    if (timeout < 1 || timeout > 10000) return fail("Lease timeout must be 1..10000 ms");
    auto lease = std::make_shared<GmjActuatorLease>();
    { std::lock_guard<std::mutex> lock(requests_mutex); lease->token = next_request_id++; }
    lease->deadline = now_ms()+timeout;
    lease->revision = s->revision; lease->mapping = s->mapping_generation;
    lease->state = s->state_generation; lease->design = s->design_revision;
    lease->expected = integration(*s); s->actuator_parity = lease;
    out["token"] = lease->token; out["deadline_ms"] = timeout;
  } else {
    auto lease = s->actuator_parity;
    if (!lease || int64_t(payload.get("token", int64_t(0))) != lease->token)
      return fail("Numerical lease expired, was revoked, or belongs to a different caller");
    if (action == "release") {
      // Queued commands carry their token and fail preflight after release.
      gmj_actuator_parity_revoke(*s);
    } else if (action == "queue") {
      if (lease->request || lease->completed) return fail("Numerical case already pending or complete");
      String command = payload.get("command", String());
      int count = payload.get("steps", 0);
      if (command == "reset_initial") {
        if (!lease->initial.is_empty()) return fail("A lease permits one declared reset");
      } else if (command == "step") {
        if (lease->initial.is_empty() || lease->input.is_empty() || count < 1 || count > 1000)
          return fail("Capture reset/checked controls before an exact batch of 1..1000 steps");
        // Bound all value-only trajectory storage to 64 MiB before enqueuing.
        const int64_t scalars = lease->expected.size()+8*s->model->nv+6*s->model->nbody+
                                s->model->nq+s->model->nu+s->model->nout+64;
        if (scalars*count*int64_t(sizeof(double)) > 64*1024*1024)
          return fail("Numerical trajectory exceeds the test bridge budget");
        lease->steps = count;
      } else return fail("Lease only queues reset_initial and exact step");
      lease->request = scene_request_world_command(rid, command, count);
      if (!lease->request) return fail("Production world command queue rejected the request");
      { std::lock_guard<std::mutex> lock(requests_mutex);
        for (auto &request : world_commands) if (request.request == lease->request)
          request.actuator_parity_token = lease->token;
      }
      lease->command = command; out["request"] = lease->request;
    } else if (action == "controls") {
      if (lease->initial.is_empty() || lease->request || !lease->input.is_empty())
        return fail("Checked controls require the completed declared reset");
      Array requests = payload.get("writes", Array()), responses;
      for (int i = 0; i < requests.size(); ++i) {
        if (requests[i].get_type() != Variant::DICTIONARY) return fail("Invalid checked control record");
        Dictionary item = requests[i], request = item.get("request", Dictionary());
        Dictionary response = scene_actuator_access(rid, item.get("model", RID()), request);
        responses.push_back(response);
        if (!bool(response.get("success", false))) return fail(String(response.get("error", String("Checked IO rejected"))));
      }
      out["responses"] = responses;
      replace_dictionary(lease->input, snapshot(*s, "input_after_control"));
      lease->expected = integration(*s);
      if (bool(payload.get("zero_steps", false))) {
        replace_dictionary(lease->terminal, snapshot(*s, "terminal_pre_batch_forward"));
        replace_dictionary(lease->post, snapshot(*s, "zero_step_no_forward"));
        lease->completed = true;
      }
    } else if (action == "capture") {
      String path = payload.get("model_path", String());
      if (path.is_empty() || !lease->completed) return fail("Capture requires a complete case and MJB path");
      mj_saveModel(s->model, path.utf8().get_data(), nullptr, 0);
      std::ifstream saved(path.utf8().get_data(), std::ios::binary | std::ios::ate);
      if (!saved || saved.tellg() <= 0) return fail("Cannot write actual composed MJB");
      Dictionary packet = frame();
      if (packet.has("error") || bool(packet.get("pending", false)) || !packet.has("frame_id"))
        return fail("Cannot freeze the actual terminal viewer frame");
      out["packet"] = packet;
      out["display"] = snapshot(*s, "actual_frozen_display");
      out["schema"] = 2; out["version"] = String(mj_versionString());
      out["steps"] = lease->steps; out["trajectory"] = lease->trajectory.duplicate(true);
      out["initial"] = lease->initial.duplicate(true); out["input"] = lease->input.duplicate(true);
      out["terminal"] = lease->terminal.duplicate(true); out["post"] = lease->post.duplicate(true);
      out["timestep"] = s->model->opt.timestep;
      Dictionary inventory;
      inventory["nactuator"] = s->model->nactuator; inventory["nu"] = s->model->nu;
      inventory["nout"] = s->model->nout; inventory["na"] = s->model->na;
      inventory["nq"] = s->model->nq; inventory["nv"] = s->model->nv;
      inventory["nbody"] = s->model->nbody; inventory["njnt"] = s->model->njnt;
      inventory["ngeom"] = s->model->ngeom;
      out["inventory"] = inventory;
      Array models;
      for (auto &entry : s->imported) {
        Dictionary item;
        item["label"] = entry.second->label; item["prefix"] = String(entry.second->prefix.c_str());
        item["canonical"] = entry.second->canonical; item["group_id"] = entry.second->group_id;
        item["binding"] = scene_actuator_binding(rid, entry.second->rid);
        item["state"] = scene_state(rid, entry.second->rid);
        models.push_back(item);
      }
      out["models"] = models;
      // Completion releases all retained case state after producing owned values.
      gmj_actuator_parity_revoke(*s); out["released"] = true;
    } else return fail("Unknown numerical lease action");
  }
  out["error"] = String(); out["success"] = true;
  return out;
}
}
