"""Check an independent Blender glTF export and MaterialX definitions."""
import json,struct,sys,subprocess
from pathlib import Path
base=Path(__file__).resolve().parent
if '--export' in sys.argv:
    import bpy
    bpy.ops.wm.open_mainfile(filepath=str(base/'Build/RenBird.blend'),load_ui=False)
    bpy.ops.object.select_all(action='DESELECT')
    rig=bpy.data.objects['Ren']
    bpy.context.view_layer.objects.active=rig
    for obj in [rig,*rig.children]:obj.select_set(True)
    bpy.ops.export_scene.gltf(filepath=str(base/'Build/RenBird.glb'),use_selection=True,export_animations=False,export_morph=True,export_skins=True)
else:
    import MaterialX as mx
    d=mx.createDocument()
    mx.loadLibraries(mx.getDefaultDataLibraryFolders(),mx.getDefaultDataSearchPath(),d)
    mx.readFromXmlFile(d,str(base/'Feather.mtlx'))
    valid,message=d.validate()
    assert valid,message
    subprocess.run([sys.executable,__file__,'--export'],check=True)
    with (base/'Build/RenBird.glb').open('rb') as f:
        magic,version,total,size,kind=struct.unpack('<4sIII4s',f.read(20))
        assert magic==b'glTF' and version==2 and kind==b'JSON'
        scene=json.loads(f.read(size))
    assert len(scene['skins'][0]['joints'])==71
    primitives=[p for m in scene['meshes'] for p in m['primitives']]
    assert all({'POSITION','NORMAL','TEXCOORD_0','JOINTS_0','WEIGHTS_0'}<=p['attributes'].keys() for p in primitives)
    assert sum(len(p.get('targets',[])) for p in primitives)==7
    assert all('pbrMetallicRoughness' in m for m in scene['materials'])
    print('MaterialX and GLB structural checks passed')
