#pragma once
// Included only by a GMJ_ACTUATOR_PARITY testing build. No production API.
#include <cstdint>
#include <godot_cpp/variant/string.hpp>
namespace godot {
struct MjSpace;
struct GmjActuatorLease;
bool gmj_actuator_parity_tick(MjSpace &space);
bool gmj_actuator_parity_allow(MjSpace &space, int64_t request, int64_t token);
void gmj_actuator_parity_cancel(MjSpace &space, int64_t request);
void gmj_actuator_parity_revoke(MjSpace &space);
void gmj_actuator_parity_command(MjSpace &space, int64_t request,
                                 const String &command, const String &error);
void gmj_actuator_parity_terminal(MjSpace &space, const String &error);
void gmj_actuator_parity_sample(MjSpace &space);
void gmj_actuator_parity_post(MjSpace &space);
}
