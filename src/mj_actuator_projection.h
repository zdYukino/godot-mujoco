#pragma once

#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <mujoco/mujoco.h>

namespace godot {
// The one mjvGeom coordinate boundary used by preview and frozen runtime scenes.
Vector3 gmj_native_vector(const float *value);
Basis gmj_native_matrix(const float *value);
Dictionary gmj_native_decoration(const mjModel *model, const mjvGeom &geom,
                                 int scene_index);
bool gmj_actuator_decoration(const mjvGeom &geom);
// Generates decorations from existing accepted data, without forward/step/compile.
Dictionary gmj_preview_actuator_markers(const mjModel *model, const mjData *data,
                                       const Dictionary &options);
} // namespace godot
