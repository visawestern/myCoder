"""C01-07. Run python3 check_media.py in an empty scratch directory.
Uses Blender 4.5 LTS, ffmpeg + ffprobe, numpy, Pillow. No live scene or assets.
After a run inspect view0..5 and boundary11..14 visually before recording manual observations."""

import json
import math
import subprocess as sp
import sys
import time
from datetime import UTC, datetime
from pathlib import Path

ROOT = Path.cwd()
GLB = ROOT / "chair.glb"
FILM = ROOT / "collision.mkv"
META = ROOT / "measured.json"
W, H, FPS, COUNT = 320, 180, 12, 24
TOL = 0.000001
# (object, full extents, centre, material), metres, -Y is front.
PARTS = [
    ("Seat", (0.46, 0.44, 0.04), (0, 0, 0.44), "Fabric"),
    ("Back", (0.44, 0.04, 0.42), (0, 0.20, 0.67), "Fabric"),
]
PARTS += [
    (f"Leg{i}", (0.04, 0.04, 0.42), (x, y, 0.21), "Wood")
    for i, (x, y) in enumerate(((-0.19, -0.18), (0.19, -0.18), (-0.19, 0.18), (0.19, 0.18)))
]
COLORS = {"Fabric": (0.03, 0.34, 0.39, 1), "Wood": (0.46, 0.19, 0.055, 1)}
VIEWS = [(1, -2, 1), (-1, 2, 1), (-2, -0.2, 0.3), (2, 0.2, 0.3), (0.1, -0.4, 2), (-0.1, -0.4, -2)]


def chair_source():
    scene = clean()
    mats = {n: material(n, c) for n, c in COLORS.items()}
    parent = bpy.data.objects.new("Chair", None)
    scene.collection.objects.link(parent)
    for n, size, location, mat in PARTS:
        bpy.ops.mesh.primitive_cube_add(location=location)
        obj = bpy.context.object
        obj.name = n
        obj.dimensions = size
        bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
        obj.data.materials.append(mats[mat])
        obj.parent = parent
    assert bpy.ops.export_scene.gltf(
        filepath=str(GLB),
        export_format="GLB",
        export_yup=True,
        export_materials="EXPORT",
        export_texcoords=True,
    ) == {"FINISHED"}
    raw = GLB.read_bytes()
    assert raw[:4] == b"glTF" and raw[16:20] == b"JSON"
    data = json.loads(raw[20 : 20 + int.from_bytes(raw[12:16], "little")])
    assert not data.get("images") and not data.get("textures")
    assert all("uri" not in b for b in data["buffers"])
    assert len(data["meshes"]) == 6
    nodes = {n["name"]: n for n in data["nodes"]}
    for name, _, (x, y, z), _ in PARTS:
        assert math.dist(nodes[name]["translation"], (x, z, -y)) < TOL


def clean():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    assert not bpy.data.objects
    s = bpy.context.scene
    s.unit_settings.system = "METRIC"
    s.unit_settings.scale_length = 1
    return s


def material(name, rgba):
    m = bpy.data.materials.new(name)
    m.diffuse_color = rgba
    m.use_nodes = True
    p = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    p.inputs["Base Color"].default_value = rgba
    p.inputs["Roughness"].default_value = 0.67
    p.inputs["Specular IOR Level"].default_value = 0
    return m


def rig(s, w, h, span, gray):
    s.render.engine = "CYCLES"
    s.cycles.device = "CPU"
    s.cycles.samples = 32
    s.cycles.use_denoising = False
    s.render.resolution_percentage = 100
    s.render.resolution_x, s.render.resolution_y = w, h
    s.render.fps = FPS
    s.render.image_settings.file_format = "PNG"
    s.render.image_settings.color_mode = "RGB"
    s.render.image_settings.color_depth = "8"
    s.view_settings.view_transform = "Standard"
    s.world = bpy.data.worlds.new("Neutral")
    s.world.color = (gray, gray, gray)
    bpy.ops.object.camera_add()
    s.camera = bpy.context.object
    s.camera.data.type = "ORTHO"
    s.camera.data.ortho_scale = span
    bpy.ops.object.light_add(type="AREA", location=(2, -3, 5))
    key = bpy.context.object
    key.data.energy = 370
    key.data.size = 4
    key.rotation_euler = (-key.location).to_track_quat("-Z", "Y").to_euler()


def render(s, name):
    s.render.filepath = str(ROOT / name)
    assert bpy.ops.render.render(write_still=True, scene=s.name) == {"FINISHED"}


def reopen_chair():
    s = clean()
    assert bpy.ops.import_scene.gltf(filepath=str(GLB)) == {"FINISHED"}
    meshes = [obj for obj in s.objects if obj.type == "MESH"]
    assert len(meshes) == 6 and all(o.parent.name == "Chair" for o in meshes)
    verts, faces = [], 0
    for name, size, loc, expected in PARTS:
        o = s.objects[name]
        points = [o.matrix_world @ v.co for v in o.data.vertices]
        verts.extend(points)
        low, high = (np.array([fn(a) for a in zip(*points)]) for fn in (min, max))
        assert math.dist((low + high) / 2, loc) < TOL and math.dist(high - low, size) < TOL
        assert len(o.data.materials) == 1 and o.data.uv_layers.active
        uv = np.array([tuple(item.uv) for item in o.data.uv_layers.active.data])
        assert uv.shape == (36, 2) and np.isfinite(uv).all()
        for a, b, c in uv.reshape(-1, 3, 2):
            assert abs(np.linalg.det([b - a, c - a])) > TOL
        m = o.data.materials[0]
        assert m.name == expected and not any(n.type == "TEX_IMAGE" for n in m.node_tree.nodes)
        p = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
        assert math.dist(p.inputs["Base Color"].default_value, COLORS[expected]) < TOL
        assert abs(p.inputs["Roughness"].default_value - 0.67) < TOL
        for tri in o.data.polygons:
            assert len(tri.vertices) == 3 and tri.area > 0 and tri.normal.dot(tri.center) > 0
            faces += 1
    dims = np.ptp(np.array(verts), axis=0)
    assert math.dist(dims, (0.46, 0.44, 0.88)) < TOL and faces == 72
    rig(s, 192, 192, 1.27, 0.30)
    for i, d in enumerate(VIEWS):
        s.camera.location = Vector((0, 0, 0.44)) + 2 * Vector(d)
        s.camera.rotation_euler = (-Vector(d)).to_track_quat("-Z", "Y").to_euler()
        render(s, f"view{i}.png")
    return {"dimensions_m": dims.tolist(), "triangles": faces, "views": len(VIEWS)}


def make_scenes():
    a = clean()
    shots = []
    for idx in range(2):
        s = a if not idx else bpy.data.scenes.new("B")
        bpy.context.window.scene = s
        s.name = "AB"[idx]
        rig(s, W, H, 4, (0.05, 0.30)[idx])
        s.camera.location = (idx * 0.4, -4, 0)
        s.camera.rotation_euler = (math.pi / 2, 0, 0)
        balls = []
        for color in [(1, 0.01, 0.01, 1), (0.01, 0.01, 1, 1)]:
            bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=16, radius=0.2)
            ball = bpy.context.object
            for poly in ball.data.polygons:
                poly.use_smooth = True
            ball.data.materials.append(material("Ball", color))
            balls.append(ball)
        shots.append((s, *balls))
    return shots


def frame(shots, i, name):
    # Equal masses. Contact at index 11, new camera at 12. 0.10 m per frame.
    s, left, right = shots[i >= 12]
    bpy.context.window.scene = s
    s.frame_set(i + 1)
    left.location.x = min(-1.5 + 0.1 * i, -0.4)
    right.location.x = max(0, 0.1 * (i - 11))
    bpy.context.view_layer.update()
    a = max((left.matrix_world @ v.co for v in left.data.vertices), key=lambda p: p.x)
    b = min((right.matrix_world @ v.co for v in right.data.vertices), key=lambda p: p.x)
    assert abs(a.y - b.y) < TOL and abs(a.z - b.z) < TOL
    gap = b.x - a.x
    assert abs(gap - 0.1 * abs(i - 11)) < TOL
    render(s, name)


def measure(pixels, i):
    rgb = pixels.astype(float)
    # Independent storyboard coordinates. Pixel centres are (x+.5, y+.5).
    expected = (40 + i * 8, 160) if i < 12 else (96, 136 + 8 * (i - 12))
    bg = float(rgb[:10, :10].mean())
    assert (bg < 100) == (i < 12), (i, bg)
    err = []
    for c, x in zip([0, 2], expected):
        yv, xv = np.nonzero((rgb[:, :, c] > 1.8 * rgb[:, :, 2 - c]) & (rgb[:, :, c] > 30))
        assert 690 < len(xv) < 880, (i, c, len(xv))
        err.append(math.dist((xv.mean() + 0.5, yv.mean() + 0.5), (x, 90)))
    assert max(err) < 1.0, (i, err)
    return max(err)


def blender_run():
    chair_source()
    model = reopen_chair()
    shots = make_scenes()
    for i in range(10, 14):
        path = f"boundary{i + 1}.png"
        frame(shots, i, path)
        img = bpy.data.images.load(str(ROOT / path))
        img.colorspace_settings.name = "Non-Color"
        pixels = np.array(img.pixels[:]).reshape(H, W, 4)[::-1, :, :3] * 255
        measure(pixels, i)
    start = time.monotonic()
    for i in range(COUNT):
        frame(shots, i, f"shot{i + 1:02d}.png")
    META.write_text(
        json.dumps(
            {
                "model": model,
                "seconds": time.monotonic() - start,
                "blender": bpy.app.version_string,
                "build": bpy.app.build_hash.decode(),
            }
        )
    )


def local_run():
    import platform

    import PIL
    from PIL import Image

    call = sp.check_output
    sp.run(
        [
            "blender",
            "-b",
            "--factory-startup",
            "--disable-autoexec",
            "-t",
            "3",
            "--python-exit-code",
            "1",
            "-P",
            str(Path(__file__).resolve()),
            "--",
            "--bpy",
        ],
        check=True,
    )
    m = json.loads(META.read_text())
    start = time.monotonic()
    sp.run(
        [
            "ffmpeg",
            "-nostdin",
            "-loglevel",
            "error",
            "-y",
            "-framerate",
            str(FPS),
            "-start_number",
            "1",
            "-i",
            "shot%02d.png",
            "-frames:v",
            str(COUNT),
            "-an",
            "-c:v",
            "ffv1",
            "-level",
            "3",
            "-pix_fmt",
            "bgr0",
            str(FILM),
        ],
        check=True,
    )
    elapsed = time.monotonic() - start
    probe = json.loads(
        call(
            [
                "ffprobe",
                "-v",
                "error",
                "-count_frames",
                "-show_entries",
                "stream=codec_name,codec_type,width,height,r_frame_rate,avg_frame_rate,nb_read_frames:format=duration",
                "-of",
                "json",
                str(FILM),
            ]
        )
    )
    (track,) = probe["streams"]
    assert track == {
        "codec_name": "ffv1",
        "codec_type": "video",
        "width": W,
        "height": H,
        "r_frame_rate": "12/1",
        "avg_frame_rate": "12/1",
        "nb_read_frames": "24",
    }, track
    assert float(probe["format"]["duration"]) == 2
    raw = call(
        ["ffmpeg", "-nostdin", "-v", "error", "-i", str(FILM), "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
    )
    movie = np.frombuffer(raw, dtype="uint8").reshape(COUNT, H, W, 3)
    errors = []
    for i, frame_rgb in enumerate(movie):
        assert np.array_equal(frame_rgb, np.array(Image.open(f"shot{i + 1:02d}.png")))
        if 10 <= i <= 13:
            assert np.array_equal(frame_rgb, np.array(Image.open(f"boundary{i + 1}.png")))
        errors.append(measure(frame_rgb, i))
    version = lambda name: call([name, "-version"], text=True).split()[2]
    common = {"version": "1.0", "dateUTC": datetime.now(UTC).date().isoformat()}
    host = "macOS " + platform.mac_ver()[0] if platform.system() == "Darwin" else platform.system()
    env = (
        f"{host} {platform.machine()}, Blender {m['blender']} "
        f"({m['build']}), --factory-startup -b, Cycles CPU 32 samples"
    )
    model = m["model"]
    dim = " × ".join(f"{n:.6f}" for n in model["dimensions_m"]).replace(".", ",")
    maxerr = f"{max(errors):.3f}".replace(".", ",")
    seconds = f"{m['seconds']:.2f}".replace(".", ",")
    encoding = f"{elapsed:.2f}".replace(".", ",")
    report = [
        dict(
            **common,
            id="manual-3d-model-workflow",
            environment=env,
            scope="Один статический стул из шести деталей, GLB со встроенными данными. Ожидались 0,46 × 0,44 × 0,88 м, верх +Z, перед −Y, два материала без карт. Анимация и внешние текстуры не проверялись.",
            result=f"После импорта в пустую сцену размеры {dim} м, погрешность менее 0,000001 м. Оси GLB +Y и +Z вернулись к +Z и −Y. У всех {model['triangles']} треугольников нормали направлены наружу, площадь UV положительна. Проверены цвет и шероховатость Fabric и Wood на всех деталях. Внешних ссылок и текстур нет. Сохранены шесть контрольных ракурсов.",
        ),
        dict(
            **common,
            id="manual-3d-video-workflow",
            environment=env
            + f", FFmpeg {version('ffmpeg')}, ffprobe {version('ffprobe')}, Python {platform.python_version()}, Pillow {PIL.__version__}, NumPy {np.__version__}",
            scope="Две собственные 3D-сцены. По раскадровке шары касаются в кадре 12, затем склейка со сдвигом камеры в кадре 13. Движение задано аналитически. Без физического движка и звука.",
            result=f"Кадры 11–14 проверены до полного экспорта. FFV1/MKV, 320 × 180, 12 кадр/с, 24 кадра, 2,000 с. В кадре 12 зазор между крайними вершинами менее 0,000001 м, в кадре 13 двигается второй шар. Во всех кадрах совпали фон сцены и положения обоих шаров с максимальной ошибкой центра {maxerr} пикселя. После декодирования 24 из 24 кадров совпали с PNG по всем каналам RGB. Отрисовка {seconds} с, кодирование {encoding} с.",
        ),
    ]
    Path("results.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("This check requires Python assertions.")
    import numpy as np

    if "--bpy" in sys.argv:
        import bpy

        assert bpy.app.background, "Background Blender required"
        from mathutils import Vector

        blender_run()
    else:
        if any(ROOT.iterdir()):
            sys.exit("Use run.py media or an empty scratch directory.")
        local_run()
