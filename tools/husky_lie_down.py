"""Add lie-down clips to the Quaternius Husky and re-export it as FBX.

Run with Blender (tested on 5.2) against the pack's source file:

    blender -b "<Quaternius Ultimate Animated Animals>/Blends/Husky.blend" \
        --python tools/husky_lie_down.py -- assets/models/animals/Husky.fbx

Adds two actions next to the pack's twelve:
  LieDown   - Idle's first frame into a sphinx lie (chest down, forelegs
              stretched forward, hind legs folded), ~0.7 s, plays once.
  Lie_Idle  - the lie pose with a slow breath, 3 s, loops.

The pose is set through the rig's IK paw controls, so every number below is
a world-space offset in the .blend's units (ground is z=0, the dog faces -Y).
The source .blend is not modified.
"""
import math
import sys

import bpy
from mathutils import Matrix, Vector

POSE = dict(
    drop=1.02,       # lower the whole body (Body bone) by this much
    front_fwd=1.05,  # slide the front paws forward
    back_x=0.42,     # hind paw distance from the midline...
    back_x_L=0.32,   # ...the left IK chain bends wider, so pull it in further
    back_y=0.45,     # hind paws tucked forward to just under the hips
    back_z=0.08,
    neck=-12.0,      # degrees, dips the neck
    head=8.0,        # degrees, lifts the muzzle back to level
    tail1=-80.0,     # tail drops onto the ground...
    tail3=55.0,      # ...and curls to the side
)
LIE_DOWN_FRAMES = 20
LIE_IDLE_FRAMES = 90
BREATH_DEG = 1.5

arm = bpy.data.objects["AnimalArmature"]
pbs = arm.pose.bones
vl = bpy.context.view_layer
# The pack's NLA tracks would override any pose set by hand.
arm.animation_data.use_nla = False


def reset():
    arm.animation_data.action = None
    for pb in pbs:
        pb.matrix_basis = Matrix.Identity(4)
    vl.update()


def move(name, d):
    pb = pbs[name]
    m = pb.matrix.copy()
    m.translation += Vector(d)
    pb.matrix = m
    vl.update()


def rot(name, axis, deg):
    """Rotate a bone about a world axis through its head."""
    pb = pbs[name]
    m = pb.matrix.copy()
    h = m.translation.copy()
    r = Matrix.Rotation(math.radians(deg), 4, axis)
    pb.matrix = Matrix.Translation(h) @ r @ Matrix.Translation(-h) @ m
    vl.update()


def apply_lie():
    move("Body", (0, 0, -POSE["drop"]))
    for side, sx in (("L", 1), ("R", -1)):
        move("IKFrontLeg." + side, (0, -POSE["front_fwd"], -0.12))
        bx = POSE.get("back_x_" + side, POSE["back_x"])
        move("IKBackLeg." + side, (sx * (bx - 0.37), POSE["back_y"] - 1.02, POSE["back_z"] - 0.20))
    rot("Neck1", "X", POSE["neck"])
    rot("Head", "X", POSE["head"])
    rot("Tail1", "X", POSE["tail1"])
    rot("Tail3", "Z", POSE["tail3"])


def capture():
    return {pb.name: pb.matrix_basis.copy() for pb in pbs}


def key(pose, frame):
    for pb in pbs:
        pb.matrix_basis = pose[pb.name]
        pb.keyframe_insert("location", frame=frame)
        pb.keyframe_insert("rotation_quaternion", frame=frame)
        pb.keyframe_insert("scale", frame=frame)


def new_action(name):
    act = bpy.data.actions.new(name)
    arm.animation_data.action = act
    return act


# Start pose: Idle's first frame, so the transition leaves Idle without a pop.
reset()
arm.animation_data.action = bpy.data.actions["Idle"]
bpy.context.scene.frame_set(int(bpy.data.actions["Idle"].frame_range[0]))
idle_start = capture()

reset()
apply_lie()
lie = capture()
rot("Torso2", "X", BREATH_DEG)
rot("Head", "X", -BREATH_DEG)
lie_breath = capture()

new_action("LieDown")
key(idle_start, 0)
key(lie, LIE_DOWN_FRAMES)

new_action("Lie_Idle")
key(lie, 0)
key(lie_breath, LIE_IDLE_FRAMES // 2)
key(lie, LIE_IDLE_FRAMES)

reset()
out = sys.argv[sys.argv.index("--") + 1]
bpy.ops.export_scene.fbx(
    filepath=out,
    object_types={"ARMATURE", "MESH"},
    bake_anim=True,
    bake_anim_use_all_actions=True,
    bake_anim_use_nla_strips=False,
    bake_anim_force_startend_keying=True,
)
print("EXPORTED", out)
