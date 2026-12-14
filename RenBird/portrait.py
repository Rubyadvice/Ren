"""Render a facial detail crop from the generated model."""
import bpy
from pathlib import Path
from mathutils import Vector
base=Path(__file__).resolve().parent
bpy.ops.wm.open_mainfile(filepath=str(base/'Build/RenBird.blend'),load_ui=False)
scene=bpy.context.scene
scene.camera.location=(-16,-32,11)
scene.camera.rotation_euler=(Vector((-2.72,-1.4,7.21))-scene.camera.location).to_track_quat('-Z','Y').to_euler()
scene.camera.data.ortho_scale=6.55
scene.render.resolution_x=1280
scene.render.resolution_y=880
scene.cycles.samples=16
scene.render.filepath=str(base/'Portrait.png')
bpy.ops.render.render(write_still=True)
