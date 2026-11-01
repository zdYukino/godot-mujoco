"""Deterministic standard-MJCF inputs shared by the import/scene gates and E.

Images label every cube face and mark its orientation. Their raw RGB hashes let
the independent native loader verify extraction without using addon code.
"""

import hashlib
import json
from pathlib import Path
import struct
import zlib


FACE_NAMES = ("right", "left", "up", "down", "front", "back")
FACE_LABELS = "RLUDFB"
FACE_COLORS = ((170, 34, 28), (24, 133, 59), (30, 78, 179),
               (185, 123, 22), (126, 42, 153), (24, 136, 145))
GLYPHS = {
    "R": ("11110", "10001", "10001", "11110", "10100", "10010", "10001"),
    "L": ("10000", "10000", "10000", "10000", "10000", "10000", "11111"),
    "U": ("10001", "10001", "10001", "10001", "10001", "10001", "01110"),
    "D": ("11110", "10001", "10001", "10001", "10001", "10001", "11110"),
    "F": ("11111", "10000", "10000", "11110", "10000", "10000", "10000"),
    "B": ("11110", "10001", "10001", "11110", "10001", "10001", "11110"),
}
SIZE = 64


def sha256(value):
    return hashlib.sha256(value).hexdigest()


def png(width, height, rgb):
    if len(rgb) != width * height * 3:
        raise ValueError("RGB buffer size differs from image dimensions")

    def chunk(kind, payload):
        return (struct.pack("!I", len(payload)) + kind + payload
                + struct.pack("!I", zlib.crc32(kind + payload)))

    stride = width * 3
    rows = b"".join(b"\0" + rgb[start:start + stride]
                    for start in range(0, len(rgb), stride))
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack("!2I5B", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def face_pixels(label):
    index = FACE_LABELS.index(label)
    pixels = bytearray(FACE_COLORS[index] * (SIZE * SIZE))

    def rect(x, y, width, height, color):
        for row in range(y, y + height):
            for col in range(x, x + width):
                start = 3 * (row * SIZE + col)
                pixels[start:start + 3] = bytes(color)

    # Four distinct corners distinguish horizontal/vertical flips and rotation.
    rect(2, 2, 7, 5, (255, 239, 0))
    rect(SIZE - 10, 2, 8, 7, (255, 255, 255))
    rect(2, SIZE - 10, 5, 8, (0, 0, 0))
    rect(SIZE - 8, SIZE - 8, 6, 6, (255, 0, 255))
    # Up arrow and a face letter remain readable in native render captures.
    rect(30, 6, 4, 10, (255, 255, 255))
    for row in range(5):
        rect(31 - row, 4 + row, 2 + row * 2, 1, (255, 255, 255))
    for row, bits in enumerate(GLYPHS[label]):
        for col, bit in enumerate(bits):
            if bit == "1":
                rect(19 + col * 5, 21 + row * 5, 4, 4, (255, 255, 255))
    # Face-index bar supplies another asymmetric, machine-checkable detail.
    rect(12, 59, 4 * (index + 1), 2, (255, 255, 255))
    return bytes(pixels)


def atlas_pixels(layout, rows, columns, faces):
    if len(layout) != rows * columns:
        raise ValueError("Atlas layout size mismatch")
    pixels = bytearray((16, 16, 16) * (SIZE * columns * SIZE * rows))
    stride = SIZE * columns * 3
    for cell, label in enumerate(layout):
        if label == ".":
            continue
        image = faces[label]
        for row in range(SIZE):
            start = (cell // columns * SIZE + row) * stride + cell % columns * SIZE * 3
            pixels[start:start + SIZE * 3] = image[row * SIZE * 3:(row + 1) * SIZE * 3]
    return bytes(pixels)


def ktx_cube(faces):
    """KTX 1.1, little-endian, uncompressed RGB8 cube in standard GL face order.

    MuJoCo 3.16's compiler retains opaque KTX bytes for 2D textures and rejects
    KTX cube/skybox inputs (its cube loader requires decoded three-channel data).
    Keep a valid portable input for that explicit negative and E capability work.
    """
    header = b"\xabKTX 11\xbb\r\n\x1a\n" + struct.pack(
        "<13I", 0x04030201, 0x1401, 1, 0x1907, 0x8051, 0x1907,
        SIZE, SIZE, 0, 0, 6, 1, 0)
    return header + struct.pack("<I", SIZE * SIZE * 3) + b"".join(faces[label] for label in FACE_LABELS)


def document(texture="", world="", extras="", angle="radian"):
    asset = "<asset>" + texture + "</asset>" if texture else ""
    return (f'<mujoco model="scene_gate"><compiler angle="{angle}"/>'
            + asset + extras + "<worldbody>" + world + "</worldbody></mujoco>\n")


def write_inputs(destination):
    destination = Path(destination)
    destination.mkdir(parents=True, exist_ok=False)
    assets = destination / "assets"
    assets.mkdir()
    faces = {label:face_pixels(label) for label in FACE_LABELS}
    for label, pixels in faces.items():
        (assets / ("face_" + label + ".png")).write_bytes(png(SIZE, SIZE, pixels))
    (assets / "single.png").write_bytes(png(SIZE, SIZE, faces["R"]))
    for name, layout, rows, columns in (("atlas", "RLUDFB", 2, 3),
                                         ("cross", ".U..LFRB.D..", 3, 4)):
        (assets / (name + ".png")).write_bytes(
            png(SIZE * columns, SIZE * rows, atlas_pixels(layout, rows, columns, faces)))
    (assets / "labeled.ktx").write_bytes(ktx_cube(faces))
    (assets / "nonsquare.png").write_bytes(png(SIZE, SIZE // 2, faces["R"][:SIZE * SIZE // 2 * 3]))
    small = bytes((180, 30, 20) * (SIZE // 2) ** 2)
    (assets / "small.png").write_bytes(png(SIZE // 2, SIZE // 2, small))
    # Invalid raw MJCF inputs must reach MuJoCo's file path validation; Godot's
    # unrelated automatic image importer must not consume them during startup.
    invalid = assets / "invalid"
    invalid.mkdir()
    (invalid / ".gdignore").write_text("")
    (invalid / "corrupt.png").write_bytes(b"invalid PNG fixture\n")
    (invalid / "unsupported.jpg").write_bytes(png(SIZE, SIZE, faces["R"]))

    sky = '<texture name="sky" type="skybox" '
    source_cases = {
        "single": sky + 'file="assets/single.png"/>',
        "atlas": sky + 'file="assets/atlas.png" gridsize="2 3" gridlayout="RLUDFB"/>',
        "cross": sky + 'file="assets/cross.png" gridsize="3 4" gridlayout=".U..LFRB.D.."/>',
        "faces": sky + " ".join('file' + name + '="assets/face_' + label + '.png"'
                                    for name, label in zip(FACE_NAMES, FACE_LABELS)) + "/>",
        "gradient": sky + 'builtin="gradient" rgb1=".15 .3 .55" rgb2=".04 .08 .12" width="64" mark="cross" markrgb="1 .8 .1"/>',
        "checker": sky + 'builtin="checker" rgb1=".15 .3 .55" rgb2=".04 .08 .12" width="64" mark="edge"/>',
        "flat": sky + 'builtin="flat" rgb1=".15 .3 .55" rgb2=".04 .08 .12" width="64"/>',
        "ktx": sky + 'file="assets/labeled.ktx"/>',
        "nonsquare": sky + 'file="assets/nonsquare.png"/>',
        "bad_grid": sky + 'file="assets/atlas.png" gridsize="2 3" gridlayout="RLUDFX"/>',
        "bad_faces": sky + 'fileright="assets/face_R.png" fileleft="assets/small.png"/>',
        "corrupt": sky + 'file="assets/invalid/corrupt.png"/>',
        "missing": sky + 'file="assets/missing.png"/>',
        "unsupported": sky + 'file="assets/invalid/unsupported.jpg"/>',
    }
    for name, texture in source_cases.items():
        (destination / ("sky_" + name + ".xml")).write_text(document(texture))
    # Generic KTX is a separate, legal 2D source; it does not prove sky support.
    (destination / "ktx_2d.xml").write_text(document('<texture name="ktx2d" type="2d" file="assets/labeled.ktx"/>'))

    lights = '''<light name="sun" type="directional" pos="1 2 3" dir="-.2 .1 -1"
        diffuse=".6 .5 .4" ambient=".03 .04 .05" specular=".2 .3 .4" castshadow="true"/>
      <frame name="outer" pos=".4 -.3 .2" euler=".2 -.3 .4">
        <frame name="inner" pos="-.1 .2 .3" euler="-.15 .25 -.35">
          <light name="nested_spot" class="accent" type="spot" pos=".2 -.4 .6" dir=".3 .2 -1"
             cutoff="37" exponent="9" attenuation="1 .2 .03"/>
        </frame>
      </frame>
      <light name="same_a" type="directional" diffuse=".3 .4 .5" dir="0 0 -1"/>
      <light name="same_b" type="directional" diffuse=".3 .4 .5" dir="0 0 -1"/>
      <light name="legacy_sun" directional="true" pos="0 0 4" dir="0 0 -1"/>
      <light name="point_preserved" type="point" pos="0 1 3"/>
      <light name="tracking_preserved" type="spot" mode="targetbody" target="robot" pos="1 0 4"/>
      <body name="robot" pos="-.5 .2 .7"><joint name="hinge" axis="0 1 0" limited="true" range="-.6 .7"/>
        <geom name="ball" type="sphere" size=".15" mass="1"/>
        <light name="body_light" type="spot" pos=".1 0 .2" dir="0 0 -1" cutoff="25"/>
      </body>'''
    defaults = '''<default><light diffuse=".45 .55 .65"/><default class="accent">
      <light ambient=".07 .08 .09" castshadow="false"/></default></default>
      <visual><headlight active="0" ambient=".05 .06 .07" diffuse=".3 .2 .1" specular=".4 .5 .6"/></visual>'''
    (destination / "world.xml").write_text(document(source_cases["gradient"], lights, defaults))
    (destination / "world_ref.xml").write_text(document(source_cases["gradient"], lights, defaults
        + '<custom><tuple name="light_user"><element objtype="light" objname="sun" prm="1"/></tuple></custom>'))
    (destination / "sky_reference.xml").write_text(document(source_cases["gradient"]
        + '<material name="sky_user" texture="sky"/>',
        '<geom name="sky_user_geom" type="sphere" size=".1" material="sky_user"/>'))
    (destination / "world_degree.xml").write_text(document(source_cases["gradient"], lights.replace(
        'euler=".2 -.3 .4"', 'euler="11.459155902616466 -17.188733853924695 22.918311805232932"').replace(
        'euler="-.15 .25 -.35"', 'euler="-8.594366926962348 14.32394487827058 -20.05352282957881"').replace(
        'range="-.6 .7"', 'range="-34.37746770784939 40.10704565915762"'), defaults, "degree"))

    # Includes are real external bytes; the importer must archive what it parses.
    (destination / "incoming_globals.xml").write_text('''<mujoco>
      <option cone="elliptic" timestep=".003" ccd_iterations="47"/>
      <visual><headlight active="0" diffuse=".8 .7 .6" ambient=".09 .08 .07" specular=".2 .3 .4"/></visual>
      <asset><texture name="incoming_sky" type="skybox" builtin="gradient" rgb1=".2 .4 .6" rgb2=".04 .08 .12" width="64"/>
        <texture name="incoming_texture" type="2d" file="assets/face_B.png"/>
        <material name="incoming_material" texture="incoming_texture"/></asset>
      </mujoco>\n''')
    (destination / "incoming_lights.xml").write_text('''<mujoco>
      <light name="equal_a" type="directional" dir="0 0 -1" diffuse=".25 .35 .45"/>
      <light name="equal_b" type="directional" dir="0 0 -1" diffuse=".25 .35 .45"/>
      <body name="robot" pos="1 0 1"><joint name="hinge" axis="0 1 0" range="-.5 .5" limited="true"/>
        <geom name="ball" size=".12" mass="1" material="incoming_material"/></body>
      </mujoco>\n''')
    (destination / "import.xml").write_text('''<mujoco model="incoming_scene"><compiler angle="radian"/>
      <include file="incoming_globals.xml"/>
      <worldbody><include file="incoming_lights.xml"/></worldbody>
      <actuator><motor name="drive" joint="hinge"/></actuator></mujoco>\n''')
    import_base = document(source_cases["single"],
        '<body name="robot" pos="0 0 1"><joint name="hinge" axis="0 1 0" limited="true" range="-.7 .8"/>'
        '<geom name="ball" size=".1" mass="1"/></body>',
        '<option cone="pyramidal" timestep=".002" gravity="0 0 -4"/>'
        '<visual><headlight active="1" diffuse=".2 .3 .4" ambient=".09 .08 .07"/></visual>'
        '<actuator><position name="drive" joint="hinge" kp="5"/></actuator>')
    (destination / "import_base.xml").write_text(import_base)
    # No sky value conflicts exist here: builtin is new, file is retained absent.
    (destination / "mode_amendment.xml").write_text(document(
        sky + 'builtin="gradient" width="64" rgb1=".2 .3 .4"/>',
        '<light name="mode_light" type="directional"/>'))
    manifest = {
        "schema":1, "size":SIZE, "face_order":FACE_LABELS,
        "face_rgb_sha256":{label:sha256(pixels) for label, pixels in faces.items()},
        "cube_rgb_sha256":sha256(b"".join(faces[label] for label in FACE_LABELS)),
        "single_rgb_sha256":sha256(faces["R"]),
        "valid_skies":["single", "atlas", "cross", "faces", "gradient", "checker", "flat"],
        "invalid_skies":["ktx", "nonsquare", "bad_grid", "bad_faces", "corrupt", "missing", "unsupported"],
        "native_capability":{"ktx_sky":"MuJoCo 3.16 cube loader rejects opaque KTX data; 2D opaque storage is separate"},
        "primary_sources":[
            "https://raw.githubusercontent.com/google-deepmind/mujoco/3.16.0/doc/XMLreference.rst",
            "https://raw.githubusercontent.com/google-deepmind/mujoco/3.16.0/src/user/user_objects.cc"],
    }
    manifest["file_sha256"] = {str(path.relative_to(destination)):sha256(path.read_bytes())
                                 for path in sorted(destination.rglob("*")) if path.is_file()}
    (destination / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return manifest


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    write_inputs(parser.parse_args().destination)
