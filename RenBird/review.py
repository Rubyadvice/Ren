"""Render joint snapshots from the Swift regression suite on the packed source rig."""
import bpy,json
from pathlib import Path
from PIL import Image
from mathutils import Vector
base=Path(__file__).resolve().parent
out=base/'Build'
bpy.ops.wm.open_mainfile(filepath=str(out/'RenBird.blend'),load_ui=False)
rig=bpy.data.objects['Ren']
scene=bpy.context.scene
scene.render.resolution_x=512
scene.render.resolution_y=440
scene.cycles.samples=7
bpy.data.objects["Plane"].scale=(6,6,6)
sheet=Image.new('RGB',(1536,1320))
for i,pose in enumerate(json.loads((out/'poses.json').read_text())):
    for name,coords in pose.items():
        b=rig.pose.bones[name]
        b.rotation_mode='QUATERNION'
        b.rotation_quaternion=coords[:4]
        b.location=coords[4:]
    scene.camera.data.ortho_scale=23 if i<7 else 14.2
    scene.camera.rotation_euler=(Vector((0,0,7.2 if i<7 else 4.5))-scene.camera.location).to_track_quat('-Z','Y').to_euler()
    scene.render.filepath=str(out/f'pose{i}.png')
    bpy.ops.render.render(write_still=True)
    sheet.paste(Image.open(scene.render.filepath),(512*(i%3),440*(i//3)))
sheet.save(base/'Motion.png')
