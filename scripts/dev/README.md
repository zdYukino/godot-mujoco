The canonical example converter is a development tool for the checked-in
examples. It does not install a legacy-project upgrade entry point in the editor.

Use a frozen complete addon directory with matching native binaries and the
project's pinned Godot executable:

```sh
python3 scripts/dev/canonicalize_examples.py \
  --godot /absolute/path/to/Godot_v4.7.2-stable_mono_linux.x86_64 \
  --addons /absolute/path/to/frozen/addons \
  --out /tmp/canonical-example-review \
  --example shape_gallery
```

The new output directory contains a private project, the source/binding manifest
and a `.tscn.canonical` candidate beside each scene. Review those files before
adding `--apply` with another new output directory. Multiple `--example` arguments
are supported. Already canonical scenes are checked and left unchanged.

Conversion reads actual Model instances from PackedScene state and preserves
their placement and source state. The old World fork must be attributable to
those sources by identities/content or a shared, hash-verified original source;
unexplained World-only content is rejected. Runtime World options retain their
authority, including omitted native defaults: Model-only option values are not
added during this conversion. The original Model input is unchanged. Normal
editor imports still use the ordinary per-attribute absent/new/equal/conflict rules.
Other unique-setting conflicts are rejected for explicit development
review. Identical real instances become separate groups.

The patch changes embedded author Resources, group bindings and remapped author
IDs. It preserves the original text of manual nodes, scripts, cameras, providers
and Godot environment resources. C# references are omitted only inside the
private SceneState reader so source conversion does not require a managed build;
the checked-in scene retains those references.

Necessary checks compile the maintained MJCF, compare its entity inventory with
the actual original Models, and check serialized group membership and placement.
Run the examples normally for complete UI, controls, native appearance and
save/reopen validation.
