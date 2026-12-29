"""
Headless Blender 5.1.1 renderer for BigMac's matte ceramic & anodized aluminum 3D assets & animation.

Run:
  /Applications/Blender.app/Contents/MacOS/Blender --background --python scripts/render_blender_assets.py -- Resources/Assets

Generates:
  1. burger_relief/frame_00.png .. frame_23.png  (24-frame subtle 0.8s settling animation of exact BurgerMark ceramic relief)
  2. empty_duplicates.png                        (Two offset anodized-aluminum document slabs with engraved mark)
  3. empty_security.png                          (Sculpted matte obsidian & aluminum minimalist shield with keyhole)
"""
import math
import os
import sys
import bpy
import bmesh
from mathutils import Vector

argv = sys.argv
out_dir = argv[argv.index("--") + 1] if "--" in argv and len(argv) > argv.index("--") + 1 else "Resources/Assets"
os.makedirs(out_dir, exist_ok=True)
os.makedirs(os.path.join(out_dir, "burger_relief"), exist_ok=True)


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 48
    scene.cycles.use_denoising = True
    scene.render.film_transparent = True
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"

    world = bpy.data.worlds.new("StudioWorld")
    scene.world = world
    bg = world.node_tree.nodes.get("Background")
    if bg:
        bg.inputs[0].default_value = (0.06, 0.062, 0.068, 1.0)
        bg.inputs[1].default_value = 0.45
    return scene


def make_material(name, color, metallic=0.0, roughness=0.72):
    mat = bpy.data.materials.new(name)
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = (*color, 1.0)
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    return mat


def add_area_light(name, location, rotation_deg, energy, size, color=(1.0, 1.0, 1.0)):
    data = bpy.data.lights.new(name, type="AREA")
    data.energy = energy
    data.size = size
    data.color = color
    obj = bpy.data.objects.new(name, data)
    bpy.context.collection.objects.link(obj)
    obj.location = location
    obj.rotation_euler = tuple(math.radians(a) for a in rotation_deg)
    return obj


def add_ortho_camera(location, target=(0, 0, 0), ortho_scale=3.0):
    cam_data = bpy.data.cameras.new("Cam")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = ortho_scale
    cam = bpy.data.objects.new("Cam", cam_data)
    bpy.context.collection.objects.link(cam)
    cam.location = Vector(location)
    direction = Vector(target) - cam.location
    cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    bpy.context.scene.camera = cam
    return cam


def extrude_2d_profile(name, pts_2d, depth, bevel_depth, mat, location=(0, 0, 0)):
    curve_data = bpy.data.curves.new(name + "_curve", type="CURVE")
    curve_data.dimensions = "2D"
    curve_data.fill_mode = "BOTH"
    curve_data.extrude = depth / 2.0
    curve_data.bevel_depth = bevel_depth
    curve_data.bevel_resolution = 6
    curve_data.resolution_u = 16

    spline = curve_data.splines.new("POLY")
    spline.points.add(len(pts_2d) - 1)
    for i, (x, y) in enumerate(pts_2d):
        spline.points[i].co = (x, y, 0.0, 1.0)
    spline.use_cyclic_u = True

    obj = bpy.data.objects.new(name, curve_data)
    bpy.context.collection.objects.link(obj)
    obj.location = location
    obj.data.materials.append(mat)
    return obj


def squircle_points(half_size, power=4.2, n=96):
    pts = []
    for i in range(n):
        a = 2.0 * math.pi * i / n
        ca, sa = math.cos(a), math.sin(a)
        x = half_size * math.copysign(abs(ca) ** (2.0 / power), ca)
        y = half_size * math.copysign(abs(sa) ** (2.0 / power), sa)
        pts.append((x, y))
    return pts


def capsule_points(width, height, n=32):
    r = height / 2.0
    straight = max(0.0, width / 2.0 - r)
    pts = []
    for i in range(n):
        a = -math.pi / 2.0 + math.pi * i / (n - 1)
        pts.append((straight + r * math.cos(a), r * math.sin(a)))
    for i in range(n):
        a = math.pi / 2.0 + math.pi * i / (n - 1)
        pts.append((-straight + r * math.cos(a), r * math.sin(a)))
    return pts


def dome_points(width, height, n=48):
    # Matches BurgerMark's half-ellipse dome cleanly with rounded lower corners
    rx = width / 2.0
    ry = height
    pts = []
    for i in range(n + 1):
        a = math.pi * i / n
        pts.append((rx * math.cos(a), ry * math.sin(a)))
    pts.append((-rx, 0.0))
    pts.append((rx, 0.0))
    return pts


def add_rounded_slab(name, size_xyz, location, mat, bevel_width=0.04):
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=location)
    obj = bpy.context.active_object
    obj.name = name
    obj.scale = size_xyz
    bpy.ops.object.transform_apply(scale=True)
    mod = obj.modifiers.new("Bevel", "BEVEL")
    mod.width = bevel_width
    mod.segments = 5
    mod.limit_method = "ANGLE"
    obj.data.materials.append(mat)
    bpy.ops.object.shade_smooth()
    return obj


def render_burger_relief_animation():
    scene = clear_scene()
    scene.render.resolution_x = 320
    scene.render.resolution_y = 320

    # True matte ceramic (zero plastic clearcoat glare)
    obsidian = make_material("ObsidianCeramic", (0.042, 0.044, 0.049), metallic=0.04, roughness=0.80)
    ceramic_white = make_material("WhiteCeramic", (0.89, 0.90, 0.92), metallic=0.0, roughness=0.70)
    seed_inlay = make_material("SeedInlay", (0.04, 0.042, 0.047), metallic=0.02, roughness=0.82)

    # Matte obsidian continuous-curve macOS squircle plaque
    extrude_2d_profile("Plaque", squircle_points(1.08, power=4.4, n=120), depth=0.18, bevel_depth=0.04, mat=obsidian, location=(0, 0, -0.10))

    # Three geometric BurgerMark relief slabs
    base_bar = extrude_2d_profile("BaseBar", capsule_points(1.26, 0.19), depth=0.08, bevel_depth=0.022, mat=ceramic_white, location=(0, -0.46, 0.05))
    patty_bar = extrude_2d_profile("PattyBar", capsule_points(1.26, 0.16), depth=0.08, bevel_depth=0.022, mat=ceramic_white, location=(0, -0.19, 0.05))
    dome = extrude_2d_profile("Dome", dome_points(1.26, 0.56), depth=0.08, bevel_depth=0.024, mat=ceramic_white, location=(0, 0.00, 0.05))

    # Three crisp sesame inlays flush on the matte ceramic dome face
    seeds = []
    for idx, (sx, sy, rot) in enumerate([(-0.25, 0.25, -26), (0.0, 0.35, 0), (0.25, 0.25, 26)]):
        seed = extrude_2d_profile(f"Seed{idx}", capsule_points(0.11, 0.052), depth=0.014, bevel_depth=0.004, mat=seed_inlay, location=(sx, sy, 0.112))
        seed.rotation_euler = (0, 0, math.radians(rot))
        seeds.append(seed)

    # Broad soft studio lighting — no harsh square glare
    key = add_area_light("Key", (-2.4, 2.2, 4.2), (28, -28, 0), energy=185, size=5.5, color=(1.0, 0.995, 0.99))
    add_area_light("Fill", (2.8, -1.6, 3.2), (-22, 38, 0), energy=65, size=6.0, color=(0.90, 0.93, 1.0))
    add_area_light("Rim", (0.0, 2.8, 2.0), (55, 0, 0), energy=50, size=4.0, color=(1.0, 1.0, 1.0))

    add_ortho_camera((0.0, -0.22, 4.8), target=(0, 0, 0), ortho_scale=2.62)

    frames = 24
    for i in range(frames):
        t = i / (frames - 1)
        u = min(1.0, t / 0.72)
        ease = 1.0 - (1.0 - u) ** 3
        lift = 1.0 - ease
        base_bar.location.z = 0.05 + lift * 0.045
        patty_bar.location.z = 0.05 + lift * 0.105
        dome.location.z = 0.05 + lift * 0.165
        for s in seeds:
            s.location.z = 0.112 + lift * 0.165
        key.location.x = -2.6 + 1.4 * math.sin(t * math.pi * 0.5)
        scene.render.filepath = os.path.join(out_dir, "burger_relief", f"frame_{i:02d}.png")
        bpy.ops.render.render(write_still=True)


def render_duplicates_slabs():
    scene = clear_scene()
    scene.render.resolution_x = 360
    scene.render.resolution_y = 260

    aluminum = make_material("AnodizedAlum", (0.60, 0.63, 0.68), metallic=0.80, roughness=0.38)
    graphite = make_material("MatteGraphite", (0.14, 0.15, 0.17), metallic=0.30, roughness=0.58)
    accent = make_material("EngravedMark", (0.88, 0.90, 0.93), metallic=0.05, roughness=0.55)

    slab_back = add_rounded_slab("SlabBack", (1.28, 1.62, 0.07), (-0.28, 0.12, -0.05), graphite, bevel_width=0.03)
    slab_back.rotation_euler = (0, 0, math.radians(6))

    slab_front = add_rounded_slab("SlabFront", (1.28, 1.62, 0.07), (0.24, -0.10, 0.10), aluminum, bevel_width=0.03)
    slab_front.rotation_euler = (0, 0, math.radians(-3))

    bar1 = add_rounded_slab("Mark1", (0.52, 0.065, 0.02), (0.08, 0.30, 0.14), accent, bevel_width=0.01)
    bar1.rotation_euler = (0, 0, math.radians(-3))
    bar2 = add_rounded_slab("Mark2", (0.34, 0.055, 0.02), (-0.01, 0.16, 0.14), graphite, bevel_width=0.008)
    bar2.rotation_euler = (0, 0, math.radians(-3))

    add_area_light("Key", (-2.6, 2.4, 3.8), (32, -32, 0), energy=180, size=4.5)
    add_area_light("Fill", (3.0, -1.8, 2.4), (-25, 48, 0), energy=75, size=5.0, color=(0.88, 0.92, 0.98))
    add_area_light("Rim", (0.0, 2.8, 1.6), (65, 0, 0), energy=85, size=3.2)

    add_ortho_camera((0.0, -1.1, 4.2), target=(0, 0, 0.02), ortho_scale=2.65)
    scene.render.filepath = os.path.join(out_dir, "empty_duplicates.png")
    bpy.ops.render.render(write_still=True)


def shield_points():
    # Classic clean architectural shield silhouette (sampled smooth curve)
    pts = [
        (0.0, 0.96),
        (0.38, 0.86),
        (0.76, 0.72),
        (0.76, 0.16),
        (0.70, -0.18),
        (0.54, -0.48),
        (0.28, -0.76),
        (0.0, -0.96),
        (-0.28, -0.76),
        (-0.54, -0.48),
        (-0.70, -0.18),
        (-0.76, 0.16),
        (-0.76, 0.72),
        (-0.38, 0.86),
    ]
    return pts


def render_security_monolith():
    scene = clear_scene()
    scene.render.resolution_x = 360
    scene.render.resolution_y = 260

    obsidian = make_material("ShieldObsidian", (0.08, 0.085, 0.095), metallic=0.20, roughness=0.62)
    aluminum = make_material("ShieldAlum", (0.76, 0.78, 0.82), metallic=0.80, roughness=0.36)

    # Outer matte obsidian shield plaque (cleanly framed with generous margin)
    extrude_2d_profile("ShieldOuter", shield_points(), depth=0.14, bevel_depth=0.035, mat=obsidian, location=(0, 0, -0.02))

    # Single-polygon checkmark relief (no overlapping geometry, zero z-fighting)
    check_pts = [
        (-0.30,  0.04),
        (-0.22,  0.12),
        (-0.07, -0.03),
        ( 0.25,  0.29),
        ( 0.33,  0.21),
        (-0.07, -0.19),
    ]
    extrude_2d_profile("CheckEmblem", check_pts, depth=0.04, bevel_depth=0.012, mat=aluminum, location=(0.0, -0.04, 0.09))

    add_area_light("Key", (-2.5, 2.4, 3.8), (32, -32, 0), energy=190, size=5.0)
    add_area_light("Fill", (2.8, -1.6, 2.6), (-22, 46, 0), energy=80, size=5.0, color=(0.88, 0.93, 1.0))
    add_area_light("Rim", (0.2, 3.0, 1.8), (62, 0, 0), energy=85, size=3.2)

    add_ortho_camera((0.0, -0.55, 4.4), target=(0, 0, 0.02), ortho_scale=3.05)
    scene.render.filepath = os.path.join(out_dir, "empty_security.png")
    bpy.ops.render.render(write_still=True)


if __name__ == "__main__":
    print("Rendering refined Blender 5.1.1 assets into:", out_dir)
    render_burger_relief_animation()
    render_duplicates_slabs()
    render_security_monolith()
    print("Done rendering Blender assets.")
