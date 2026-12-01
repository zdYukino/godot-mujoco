"""Read-only, byte-checked staging of the actual saved G1 example."""

import hashlib
from pathlib import Path
import shutil


ROOT = Path(__file__).resolve().parents[2]
IGNORE = shutil.ignore_patterns("addons", ".godot", ".godot.*", "__pycache__")


def hashes(folder):
    folder = Path(folder)
    return {str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(folder.rglob("*")) if path.is_file()
            and not any(part == "addons" or part == "__pycache__" or part.startswith(".godot")
                        for part in path.relative_to(folder).parts)}


def addon_hashes(folder):
    folder = Path(folder)
    return {str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(folder.rglob("*")) if path.is_file()
            and "__pycache__" not in path.relative_to(folder).parts}


def stage_g1(project, addons_from, repo_root=ROOT, with_upstream=False):
    """Copy actual scene/assets, never run its generator over the source scene.

    The destination must be absent or empty. The caller owns subsequent import,
    explicit private-native overlays, process environment and result checking.
    """
    project, addons_from, repo_root = map(Path, (project, addons_from, repo_root))
    if project.exists() and any(project.iterdir()):
        raise ValueError("G1 staging requires a new or empty project directory")
    original = repo_root / "examples/g1_passive"
    example = hashes(original)
    addons = addon_hashes(addons_from)
    shutil.copytree(original, project, dirs_exist_ok=True, ignore=IGNORE)
    shutil.copytree(addons_from, project / "addons", ignore=shutil.ignore_patterns("__pycache__"))
    if hashes(project) != example or addon_hashes(project / "addons") != addons:
        raise RuntimeError("G1 scene/assets/addons changed during staging")
    result = {"example_hashes": example, "addon_hashes": addons}
    if with_upstream:
        source = repo_root / "assets/robots/unitree_g1"
        upstream = hashes(source)
        shutil.copytree(source, project / "assets/robots/unitree_g1")
        if hashes(project / "assets/robots/unitree_g1") != upstream or hashes(source) != upstream:
            raise RuntimeError("pinned G1 upstream changed during staging")
        result["upstream_hashes"] = upstream
    if hashes(original) != example or addon_hashes(addons_from) != addons:
        raise RuntimeError("source example/addons changed during staging")
    return result
