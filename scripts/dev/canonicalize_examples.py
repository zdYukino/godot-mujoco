#!/usr/bin/env python3
"""Convert checked-in example author bindings without rebuilding their scenes.

Godot reads author Resources and composes the real instances in an isolated copy.
Only the World Resource, Model source binding and remapped author IDs are patched
back. Cameras, scripts, environment resources, node paths and manual content keep
their original text. No editor upgrade UI is installed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


SCENES = {
    "shape_gallery": ["Main.tscn"],
    "pendulum": ["Main.tscn", "ChaosPendulum.tscn", "VisualDebug.tscn"],
    "light_workflow": ["Main.tscn"],
    "sdf_terrain": ["Main.tscn"],
    "templates/new_project": ["Main.tscn"],
    "g1_passive": ["G1.tscn"],
}
SECTION = re.compile(r"(?m)^\[(?:gd_scene|ext_resource|sub_resource|node|connection|editable)\b[^\n]*\]\n")


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def sections(text: str) -> list[str]:
    starts = [match.start() for match in SECTION.finditer(text)] + [len(text)]
    return [text[starts[i]:starts[i + 1]] for i in range(len(starts) - 1)]


def field(header: str, name: str) -> str:
    match = re.search(rf'\b{re.escape(name)}="([^"]*)"', header)
    return match.group(1) if match else ""


def node_path(block: str) -> str:
    header = block.splitlines()[0]
    parent = field(header, "parent")
    if not parent:
        return "."
    return field(header, "name") if parent == "." else parent + "/" + field(header, "name")


def set_property(block: str, name: str, value: str | None) -> str:
    pattern = re.compile(rf"(?m)^{re.escape(name)} = [^\n]*\n")
    line = f"{name} = {value}\n" if value is not None else ""
    if pattern.search(block):
        return pattern.sub(lambda _: line, block, count=1)
    return block.rstrip("\n") + "\n" + line + "\n" if line else block


def patch_scene(original: str, manifest: dict) -> str:
    blocks = sections(original)
    by_path = {node_path(block): i for i, block in enumerate(blocks) if block.startswith("[node ")}
    old_model_resources: set[str] = set()
    world_resources: set[str] = set()
    for world in manifest["worlds"]:
        if world["already_canonical"]:
            continue
        world_index = by_path[world["path"]]
        world_block = blocks[world_index]
        source = re.search(r'(?m)^world_design = SubResource\("([^"]+)"\)', world_block)
        if not source:
            raise ValueError(f"World source must be embedded in the current example: {world['path']}")
        resource_id = source.group(1)
        world_resources.add(resource_id)
        resource_index = next(i for i, block in enumerate(blocks)
                              if block.startswith("[sub_resource ") and field(block.splitlines()[0], "id") == resource_id)
        old_resource = blocks[resource_index]
        script = re.search(r'(?m)^script = ExtResource\("([^"]+)"\)', old_resource)
        if not script:
            raise ValueError("World source has no author Resource script")
        header = old_resource.splitlines()[0]
        properties = world["properties"]
        blocks[resource_index] = header + "\nscript = ExtResource(" + json.dumps(script.group(1)) + ")\n"
        blocks[resource_index] += "".join(f"{key} = {value}\n" for key, value in properties.items()) + "\n"
        blocks[world_index] = set_property(world_block, "canonical_authoring", "true")
        if not re.search(r'(?m)^design_instance_id = "[^\"]+"', world_block):
            blocks[world_index] = set_property(blocks[world_index], "design_instance_id", json.dumps("example_world_" + world["path"].encode().hex()[:32]))
        for binding in world["bindings"]:
            index = by_path[binding["path"]]
            model_block = blocks[index]
            design = re.search(r'(?m)^design = SubResource\("([^"]+)"\)', model_block)
            if not design:
                raise ValueError(f"Model source must be embedded in the current example: {binding['path']}")
            old_model_resources.add(design.group(1))
            model_block = set_property(model_block, "design", None)
            model_block = set_property(model_block, "group_id", json.dumps(binding["group_id"]))
            if not re.search(r'(?m)^design_instance_id = "[^\"]+"', model_block):
                instance_id = "example_instance_" + hashlib.sha256(binding["path"].encode()).hexdigest()[:24]
                model_block = set_property(model_block, "design_instance_id", json.dumps(instance_id))
            blocks[index] = model_block
            for child_path, child_index in by_path.items():
                if not child_path.startswith(binding["path"] + "/"):
                    continue
                match = re.search(r'(?m)^entity_id = "([^"]+)"', blocks[child_index])
                if match and match.group(1) in binding["ids"]:
                    blocks[child_index] = set_property(blocks[child_index], "entity_id", json.dumps(binding["ids"][match.group(1)]))
    for index, block in enumerate(blocks):
        if not block.startswith("[sub_resource "):
            continue
        identity = field(block.splitlines()[0], "id")
        if identity not in old_model_resources or identity in world_resources:
            continue
        reference = f'SubResource("{identity}")'
        if any(reference in other for i, other in enumerate(blocks) if i != index):
            raise ValueError(f"An old Model source still has another owner: {identity}")
        blocks[index] = ""
    return "".join(blocks)


def run(args: argparse.Namespace) -> None:
    repo = Path(__file__).resolve().parents[2]
    output = args.out.resolve()
    output.mkdir(parents=True, exist_ok=False)
    evidence: dict = {"examples": [], "applied": args.apply}
    for example in args.example:
        source = repo / "examples" / example
        target = output / example.replace("/", "_")
        shutil.copytree(source, target, ignore=shutil.ignore_patterns("addons", ".godot", ".godot.*", "bin", "obj"), symlinks=False)
        shutil.copytree(args.addons.resolve(), target / "addons", symlinks=False)
        tooling = target / "_canonical_tool"
        tooling.mkdir()
        for name in ["canonical_example_source.gd", "canonical_example_manifest.gd"]:
            shutil.copy2(Path(__file__).with_name(name), tooling / name)
        project = target / "project.godot"
        project.write_text(project.read_text().replace("__PROJECT_NAME__", '"Canonical example conversion"'))
        original_hashes = {name: digest(source / name) for name in SCENES[example]}
        # SceneState does not execute scripts. Omit C# references only in this
        # private reader project so a managed build is not required for source
        # conversion; the original scene's C# lines are preserved byte-for-byte.
        for name in SCENES[example]:
            path = target / name
            text = path.read_text()
            csharp_ids = re.findall(r'(?m)^\[ext_resource type="Script"[^\n]*path="[^"]+\.cs"[^\n]*id="([^"]+)"\]\n', text)
            text = re.sub(r'(?m)^\[ext_resource type="Script"[^\n]*path="[^"]+\.cs"[^\n]*\]\n', "", text)
            for identity in csharp_ids:
                text = text.replace(f'script = ExtResource("{identity}")\n', "")
            path.write_text(text)
        env = dict(os.environ)
        for key in ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"]:
            env[key] = str(output / "xdg" / key.lower())
        def command(parameters: list[str], log: str) -> None:
            with (target / log).open("w") as stream:
                result = subprocess.run([str(args.godot), "--headless", "--path", str(target), *parameters], stdout=stream, stderr=subprocess.STDOUT, env=env, timeout=300)
            if result.returncode:
                raise RuntimeError(f"Godot failed; see {target / log}")
        command(["--editor", "--import"], "import.log")
        manifest_path = target / "canonical-manifest.json"
        command(["--script", "res://_canonical_tool/canonical_example_manifest.gd", "--", str(manifest_path), *["res://" + name for name in SCENES[example]]], "conversion.log")
        manifest = json.loads(manifest_path.read_text())
        if manifest["error"]:
            raise RuntimeError(manifest["error"])
        converted = []
        for scene in manifest["scenes"]:
            name = scene["path"].removeprefix("res://")
            original = (source / name).read_text()
            if digest(source / name) != original_hashes[name]:
                raise RuntimeError(f"Example changed during conversion: {source / name}")
            revised = patch_scene(original, scene)
            staged = target / (name + ".canonical")
            staged.write_text(revised)
            converted.append({"path":name, "before_sha256":original_hashes[name], "after_sha256":digest(staged), "worlds":scene["worlds"]})
            if args.apply:
                (source / name).write_text(revised)
        evidence["examples"].append({"example":example, "project":str(target), "scenes":converted})
    (output / "result.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2))
    print(json.dumps({"out":str(output), "examples":len(evidence["examples"]), "applied":args.apply}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path)
    parser.add_argument("--addons", required=True, type=Path, help="Frozen complete addon input, including matching native binaries")
    parser.add_argument("--out", required=True, type=Path, help="A new private output directory")
    parser.add_argument("--example", action="append", required=True, choices=sorted(SCENES))
    parser.add_argument("--apply", action="store_true", help="Apply only the generated author/binding patch to the current examples")
    run(parser.parse_args())
