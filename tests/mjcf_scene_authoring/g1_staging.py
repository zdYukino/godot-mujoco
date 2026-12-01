"""Read-only extraction of the actual maintained G1 World document.

Cached meshes/compiled payload are omitted deliberately; source storage fields,
including unknown future source fields, are retained as serialized. No example
scene is instantiated, upgraded or written.
"""
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shutil


DERIVED_FIELDS = {
    "validated_revision", "validation_error", "cached_entities", "cached_geometry", "cached_actuator_markers",
    "collision_geometry", "cache_path", "collision_stats", "validated_context",
    "compiled_snapshot", "editor_artifact_stamp",
}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def node_path(attrs):
    return str(PurePosixPath(attrs.get("parent", "."), attrs["name"]))


def stage_g1(repository, project, out):
    example = repository / "examples/g1_passive"
    source_scene = example / "G1.tscn"
    raw = source_scene.read_bytes()
    original_hash = hashlib.sha256(raw).hexdigest()
    text = raw.decode("utf-8")
    headers = list(re.finditer(r"^\[([^\]]+)\]\s*$", text, re.MULTILINE))
    sections = []
    for index, match in enumerate(headers):
        attrs = dict(re.findall(r'(\w+)="([^"]*)"', match.group(1)))
        body = text[match.end():headers[index + 1].start() if index + 1 < len(headers) else len(text)]
        sections.append((match.group(1).split()[0], attrs, body))
    author_script = next(attrs["id"] for kind, attrs, _ in sections
                         if kind == "ext_resource" and attrs.get("path") == "res://addons/godot_mujoco/model/author_resource.gd")
    world_script = next(attrs["id"] for kind, attrs, _ in sections
                        if kind == "ext_resource" and attrs.get("path") == "res://addons/godot_mujoco/model/runtime_world.gd")
    nodes = {node_path(attrs):(attrs, body) for kind, attrs, body in sections if kind == "node"}
    view_path, (view, view_body) = next((path, node) for path, node in nodes.items() if node[0]["name"] == "G1_1")
    group = re.search(r'^group_id\s*=\s*"([^"]+)"', view_body, re.MULTILINE)
    world_path = view.get("parent", ".")
    _, world_body = nodes.get(world_path, ({}, ""))
    reference = re.search(r'^world_design\s*=\s*SubResource\("([^"]+)"\)', world_body, re.MULTILINE)
    if (group is None or reference is None or f'script = ExtResource("{world_script}")' not in world_body
            or 'canonical_authoring = true' not in world_body):
        raise RuntimeError("Actual G1_1 does not bind a group of its canonical World document")
    group_id = group.group(1)
    resource_id = reference.group(1)
    block = next(body for kind, attrs, body in sections if kind == "sub_resource" and attrs.get("id") == resource_id)
    properties = list(re.finditer(r"^([A-Za-z_][A-Za-z_0-9/]*)\s*=\s*", block, re.MULTILINE))
    values = {}
    for index, match in enumerate(properties):
        values[match.group(1)] = block[match.end():properties[index + 1].start() if index + 1 < len(properties) else len(block)].strip()
    if values.get("script") != 'ExtResource("' + author_script + '")' or "tree" not in values:
        raise RuntimeError("Actual G1 source binding is not the maintained MjAuthorResource")
    if not re.search(r'^"' + re.escape(group_id) + r'"\s*:\s*\{', values.get("groups", ""), re.MULTILINE):
        raise RuntimeError("Actual G1_1 group is absent from the maintained World document")
    retained = {key:value for key, value in values.items() if key != "script" and key not in DERIVED_FIELDS}
    for key, value in retained.items():
        value = value.replace('ExtResource("' + author_script + '")', 'ExtResource("1")')
        if 'ExtResource("' in value or 'SubResource("' in value:
            raise RuntimeError("G1 source field requires an unsupported external source-object extraction: " + key)
        retained[key] = value
    if "dependencies" not in retained:
        raise RuntimeError("Actual G1 author source has no declared dependency manifest")
    declared = dict(re.findall(r'"(res://[^"]+)"\s*:\s*"([0-9a-f]{64})"', retained["dependencies"]))
    if not declared:
        raise RuntimeError("Actual G1 author has no extractable hashed project mesh dependencies")
    for uri, expected in declared.items():
        relative = PurePosixPath(uri.removeprefix("res://"))
        if ".." in relative.parts:
            raise RuntimeError("Non-project G1 dependency: " + uri)
        source = example / str(relative)
        if sha(source) != expected:
            raise RuntimeError("Actual G1 declared dependency has changed bytes: " + uri)
        destination = project / str(relative)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)
        if sha(destination) != expected or sha(source) != expected:
            raise RuntimeError("G1 dependency bytes changed during read-only staging: " + uri)
    resource = ('[gd_resource type="Resource" script_class="MjAuthorResource" load_steps=2 format=3]\n\n'
                '[ext_resource type="Script" path="res://addons/godot_mujoco/model/author_resource.gd" id="1"]\n\n'
                '[resource]\nscript = ExtResource("1")\n'
                + "".join(key + " = " + value + "\n" for key, value in retained.items()))
    (project / "G1Source.tres").write_text(resource)
    if sha(source_scene) != original_hash:
        raise RuntimeError("Original G1 scene changed during read-only staging; retry one consistent snapshot")
    identity = {"original_scene":str(source_scene), "original_scene_sha256":original_hash,
                "source_node":view_path, "document_node":world_path, "group_id":group_id,
                "source_resource_id":resource_id, "retained_fields":list(retained),
                "omitted_derived_fields":sorted(set(values) & DERIVED_FIELDS),
                "dependencies":declared, "extracted_source_sha256":sha(project / "G1Source.tres")}
    identity_text = json.dumps(identity, indent=2) + "\n"
    (out / "g1-source-identity.json").write_text(identity_text)
    (project / "evidence/g1-source-identity.json").write_text(identity_text)
    return identity
