"""Write a meter-scale, Y-up SkelRoot. Do not import bpy in this process."""
from pxr import Usd, UsdSkel, UsdGeom, UsdShade, UsdUtils, Sdf, Gf, Vt
import json, os, math
from pathlib import Path
base=Path(__file__).resolve().parent
os.chdir(base/'Build')
joints,groups,clips=json.loads(Path('bird.json').read_text())
stage=Usd.Stage.CreateNew('RenBird.usdc')
UsdGeom.SetStageMetersPerUnit(stage,1)
UsdGeom.SetStageUpAxis(stage,UsdGeom.Tokens.y)
root=UsdSkel.Root.Define(stage,'/Ren')
stage.SetDefaultPrim(root.GetPrim())
stage.SetTimeCodesPerSecond(30);stage.SetStartTimeCode(0);stage.SetEndTimeCode(60)
sk=UsdSkel.Skeleton.Define(stage,'/Ren/Rig')
def vec(p,k=.01):return (p[0]*k,p[2]*k,-p[1]*k)
paths={};bind=[];rest=[];trans=[]
for name,(p,parent) in joints.items():
    paths[name]=(paths[parent]+'/' if parent else '')+name
    pos=Gf.Vec3d(*vec(p))
    bind.append(Gf.Matrix4d().SetTranslate(pos))
    if parent:pos-=Gf.Vec3d(*vec(joints[parent][0]))
    rest.append(Gf.Matrix4d().SetTranslate(pos));trans.append(tuple(pos))
sk.CreateJointsAttr(list(paths.values()));sk.CreateJointNamesAttr(list(paths))
sk.CreateRestTransformsAttr(rest);sk.CreateBindTransformsAttr(bind)
T=Sdf.ValueTypeNames
for label,g in groups.items():
    path='/Ren/'+label
    m=UsdGeom.Mesh.Define(stage,path)
    pts=Vt.Vec3fArray([vec(p) for p in g['points']])
    m.CreatePointsAttr(pts);m.CreateExtentAttr(UsdGeom.PointBased.ComputeExtent(pts))
    m.CreateSubdivisionSchemeAttr('none');m.CreateDoubleSidedAttr(True)
    m.CreateFaceVertexCountsAttr([len(f) for f in g['faces']])
    m.CreateFaceVertexIndicesAttr([i for f in g['faces'] for i in f])
    m.CreateNormalsAttr([vec(n,1) for n in g['normals']]);m.SetNormalsInterpolation('vertex')
    UsdGeom.PrimvarsAPI(m).CreatePrimvar('st',T.TexCoord2fArray,'vertex').Set([tuple(uv) for uv in g['uv']])
    api=UsdSkel.BindingAPI.Apply(m.GetPrim())
    api.CreateSkeletonRel().SetTargets([sk.GetPath()]);api.CreateGeomBindTransformAttr(Gf.Matrix4d(1))
    idx=[];wt=[]
    for w in g['weights']:
        assert abs(sum(w.values())-1)<1e-5
        idx.extend([list(paths).index(j) for j in w]+[0]*(2-len(w)))
        wt.extend(list(w.values())+[0]*(2-len(w)))
    api.CreateJointIndicesPrimvar(False,2).Set(idx);api.CreateJointWeightsPrimvar(False,2).Set(wt)
    targets=[]
    for key,data in g['shapes'].items():
        shape=UsdSkel.BlendShape.Define(stage,path+'/'+key)
        shape.CreatePointIndicesAttr([i for i,d in data]);shape.CreateOffsetsAttr([vec(d) for i,d in data])
        targets.append(shape.GetPath())
    if targets:
        api.CreateBlendShapesAttr(list(g['shapes']));api.CreateBlendShapeTargetsRel().SetTargets(targets)
    mat=UsdShade.Material.Define(stage,'/Ren/Looks/'+label)
    def shader(name,id):
        node=UsdShade.Shader.Define(stage,mat.GetPath().AppendChild(name));node.CreateIdAttr(id);return node
    surf=shader('Surface','UsdPreviewSurface')
    mat.CreateSurfaceOutput().ConnectToSource(surf.ConnectableAPI(),'surface')
    reader=shader('UV','UsdPrimvarReader_float2');reader.CreateInput('varname',T.String).Set('st')
    def texture(name,file,typ,channel='rgb'):
        node=shader(name,'UsdUVTexture')
        node.CreateInput('file',T.Asset).Set(Sdf.AssetPath('./'+file))
        node.CreateInput('st',T.Float2).ConnectToSource(reader.ConnectableAPI(),'result')
        node.CreateInput('sourceColorSpace',T.Token).Set('sRGB' if name=='diffuseColor' else 'raw')
        if name=='normal':
            node.CreateInput('scale',T.Float4).Set((2,2,2,1));node.CreateInput('bias',T.Float4).Set((-1,-1,-1,0))
        surf.CreateInput(name,typ).ConnectToSource(node.ConnectableAPI(),channel)
    texture('diffuseColor',g['color'],T.Color3f)
    surf.CreateInput('roughness',T.Float).Set(g['rough'])
    if label in ('Plumage','Body','Down','Feet'):texture('normal','normal.png',T.Normal3f)
    if label=='Membrane':surf.CreateInput('opacity',T.Float).Set(.38)
    if label=='Glint':surf.CreateInput('emissiveColor',T.Color3f).Set((.8,.75,.65))
    UsdShade.MaterialBindingAPI.Apply(m.GetPrim()).Bind(mat)
for clip,frames in clips.items():
    anim=UsdSkel.Animation.Define(stage,'/Ren/'+clip)
    anim.CreateJointsAttr(list(paths.values()))
    anim.CreateScalesAttr([(1,1,1)]*len(paths))
    keys=[key for g in groups.values() for key in g['shapes']]
    anim.CreateBlendShapesAttr(keys)
    for i,(pose,offsets) in enumerate(frames):
        local=trans.copy()
        for name,delta in offsets.items():
            index=list(paths).index(name)
            local[index]=tuple(a+b for a,b in zip(trans[index],vec(delta)))
        anim.CreateTranslationsAttr().Set(local,i)
        rotations=[]
        for j in paths:
            x,y,z=pose.get(j,(0,0,0))
            q=Gf.Quatf(1)
            for a,axis in [(z,(0,1,0)),(y,(0,0,-1)),(x,(1,0,0))]:
                q*=Gf.Quatf(math.cos(a/2),Gf.Vec3f(*axis)*math.sin(a/2))
            rotations.append(q)
        anim.CreateRotationsAttr().Set(rotations,i)
        anim.CreateBlendShapeWeightsAttr().Set([max(0,1-abs(i-(37 if k.startswith('Third') else 39))/3) if k!='Chirp' else 0 for k in keys],i)
    if clip=='idlePerch':UsdSkel.BindingAPI.Apply(sk.GetPrim()).CreateAnimationSourceRel().SetTargets([anim.GetPath()])
stage.GetRootLayer().Save()
dest=base/'Sources/RenBird/Resources/RenBird.usdz'
assert UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath('RenBird.usdc'),str(dest))
stage=Usd.Stage.Open(str(dest));cache=UsdSkel.Cache()
r=UsdSkel.Root.Get(stage,'/Ren');cache.Populate(r,Usd.PrimDefaultPredicate)
bindings=cache.ComputeSkelBindings(r,Usd.PrimDefaultPredicate)
assert len(bindings)==1 and len(bindings[0].GetSkinningTargets())==len(groups)
print(len(paths),'joints,',sum(len(g['points']) for g in groups.values()),'vertices,',dest.stat().st_size,'bytes')
