"""Run in a Python 3.11 venv with bpy. Keep Pixar and Blender USD libraries in separate processes."""
from pathlib import Path
import sys, subprocess, math, random, json
from math import sin, cos, pi, sqrt, exp
import numpy as np
from PIL import Image
import bpy
from mathutils import Vector as V
base=Path(__file__).resolve().parent
out=base/'Build'
out.mkdir(exist_ok=True)
random.seed(7)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene=bpy.context.scene
scene.render.fps=30
scene.unit_settings.scale_length=.01
# Artwork coordinates in cm. Each strip runs root to tip.
palette=[('fff0cd','ffb271'),('ffb455','f95429'),('ff6936','eb334a'),
 ('fc5158','aa094e'),('d71d52','6b093e'),('ffa64b','fa5545'),('fff2cf','ffcc93'),
 ('973926','ef7843'),('50191a','a33622'),('351c18','100c10'),('ffffff','fff7e6'),
 ('aabbd2','fff3dd'),('6d2723','c96237'),('ffddac','ff9545'),('ff8847','ff5143'),('ffecd0','ffbb8f')]
rng=np.random.default_rng(35)
def rgb(h):return np.array(list(bytes.fromhex(h)))
y,x=np.mgrid[0:128,0:1024]
u=x/1023
v=y/127
atlas=[]; opacity=[]; height=[]
for i,(a,b) in enumerate(palette):
    fiber=np.sin(195*u-46*abs(v-.5)+6*np.sin(6*u)+rng.normal(0,.4,u.shape))
    grain=3*fiber+rng.normal(0,3,u.shape)
    if i in (9,10,11):grain*=.05
    if i==7:grain+=8*np.sin(u*70)
    if i in (2,3,4,5,14):
        grain+=13*np.exp(-((v-.5)*65)**2)-22*(abs(v-.5)*2)**3
    atlas.append(rgb(a)+(rgb(b)-rgb(a))*u[...,None]+grain[...,None])
    height.append(grain)
    opacity.append(np.where((u>.78+.15*fiber+.04*rng.random(u.shape)) & (i in (0,1,13,15)),0,255))
def save(name,data):Image.fromarray(np.clip(data,0,255).astype('uint8')[::-1]).save(out/name)
save('vane.png',np.vstack(atlas))
save('down.png',np.vstack(opacity))
dy,dx=np.gradient(np.vstack(height)*.018)
n=np.stack([-dx,-dy,np.ones_like(dx)],-1)
save('normal.png',127.5+127.5*n/np.linalg.norm(n,axis=2,keepdims=True))
# Build rest transforms with consistent axes (+Y bone direction).
joints={}
def bone(name,p,parent=None):
    joints[name]=(p,parent)
    return name
parent=None
for name,p in zip('root pelvis spine_01 spine_02 neck_01 neck_02 neck_03 head'.split(),
 [(0,0,0),(.6,0,3),(.1,0,4),(-.4,0,5),(-.8,0,5.6),(-1,0,6),(-1.15,0,6.4),(-1.3,0,6.8)]):
    parent=bone(name,p,parent)
for a in ('upper','lower'):bone('beak_'+a,(-3.4,0,7.05),'head')
bone('tail_base',(2.7,0,3.7),'pelvis')
bone('tail_mid',(3.8,0,3.6),'tail_base')
for k in range(7):bone(f'rectrix{k}',(3.8,0,3.6),'tail_mid')
for s,L in [(-1,'L'),(1,'R')]:
    bone('eye_'+L,(-2.28,s*2.20,7.19),'head')
    for parent,chain in [('spine_02',[('clavicle',-.38,2.17,5.13),('shoulder',-.38,2.17,5.13),('elbow',.95,3.05,4.9),('wrist',2.45,3,4.45),('wingtip',3.85,2.85,3.95)]),
                         ('pelvis',[('hip',.52,1.23,2.95),('knee',-.4,1.23,1.97),('ankle',.48,1.23,1.05),('foot',-.24,1.23,.22)])]:
        for a,X,Y,Z in chain:parent=bone(a+'_'+L,(X,s*Y,Z),parent)
    for a in ('inner','middle','outer','hallux'):bone(a+'_'+L,(-.24,s*1.23,.22),'foot_'+L)
    for k in range(12):bone(f'fan{k}_{L}',(3.85,s*2.85,3.95),'wingtip_'+L)
arm=bpy.data.armatures.new('Ren')
rig=bpy.data.objects.new('Ren',arm)
scene.collection.objects.link(rig)
bpy.context.view_layer.objects.active=rig
bpy.ops.object.mode_set(mode='EDIT')
for name,(p,parent) in joints.items():
    b=arm.edit_bones.new(name); b.head=p;b.tail=V(p)+V((0,.22,0))
    if parent:b.parent=arm.edit_bones[parent]
bpy.ops.object.mode_set(mode='OBJECT')
groups={}
def vert(p,j,c,t=.5,w=.5,shape=None):
    g=groups.setdefault(part,dict(points=[],uv=[],weights=[],faces=[],shapes={}))
    i=len(g['points'])
    g['points'].append(tuple(p));g['weights'].append({j:1} if isinstance(j,str) else j)
    g['uv'].append((.01+.98*t,(c+.04+.92*w)/16))
    if shape:g['shapes'].setdefault(shape[0],[]).append((i,tuple(shape[1])))
    return i
def face(*idx):groups[part]['faces'].append(idx)
def grid(m,n,fn,flip=False):
    rows=[[fn(i/m,k/n) for k in range(n+1)] for i in range(m+1)]
    for a,b in zip(rows,rows[1:]):
        for k in range(n):
            q=[a[k],b[k],b[k+1],a[k+1]]
            face(*(q[::-1] if flip else q))
def tube(path,radius,j,c,steps=10,flat=1,shape=None):
    prev=None
    for i in range(steps+1):
        t=i/steps;p=V(path(t));d=(V(path(t+.001))-V(path(t-.001))).normalized()
        a=d.cross(V((0,1,0))).normalized();b=d.cross(a)
        row=[vert(p+radius(t)*(a*flat*cos(k*pi/6)+b*sin(k*pi/6)),j,c,t,k/12,shape(t) if shape else None) for k in range(12)]
        if prev:
            for k in range(12):face(prev[k-1],prev[k],row[k],row[k-1])
        else:face(*row[::-1])
        prev=row
    face(*row)
# Smooth asymmetric loft. Sampling the same surface keeps the down rooted.
profile=np.array([[1.32,.35,0,0],[1.6,.36,1.74,1.36],[2.4,.38,3.25,2.43],[3.6,.34,4.08,3.04],[4.7,.16,4.12,3.17],[5.7,-.18,3.65,2.97],[6.45,-.66,3.12,2.72],[7.3,-1.02,2.88,2.53],[8.15,-1.08,2.33,2.08],[8.88,-1.12,1.25,1.13],[9.12,-1.13,0,0]])
def body(h,a):
    f=max(0,min(9.99999,h*10));i=int(f);t=f-i
    A,B,C,D=profile[[max(i-1,0),i,i+1,min(10,i+2)]]
    z,x,r,b=B+.5*t*(C-A+t*(2*A-5*B+4*C-D+t*(3*(B-C)+D-A)))
    return V((x-r*cos(a),b*sin(a),z))
def skin(z):
    names='pelvis spine_01 spine_02 neck_01 neck_02 neck_03 head'.split()
    # Spread cervical twist over the mantle, reaching rigid head before the eye sockets.
    f=float(np.interp(z,[2.55,3.5,4.12,4.78,5.36,5.9,6.54],range(7)));i=min(5,int(f))
    return {names[i]:1-f+i,names[i+1]:f-i}
def coat_uv(h,a):
    return [.005+.99*math.acos(cos(a))/pi,.005+.99*h]
def shade(p):
    x,y,z=p
    cream=z<6.98 and x<(-1.45+.45*(5-z)+.32*(5-z)**2)
    return (0 if cream else 13 if z<3 else 1),min(.98,max(.02,.5+.105*x+.09*(7-z)))
part='Body'
rows=[]
for i in range(81):
    row=[]
    for k in range(1 if i in (0,80) else 96):
        p=body(i/80,k*pi/48)
        if i==80:p=V((-1.13,0,9.12))
        row.append(vert(p,skin(p.z),*shade(p)))
    rows.append(row)
for a,b in zip(rows,rows[1:]):
    for k in range(96):
        face(*dict.fromkeys([a[(k-1)%len(a)],b[(k-1)%len(b)],b[k%len(b)],a[k%len(a)]]))
part='Down'
# Fine tapered tufts use the same surface coordinates and weights as their roots.
for i in range(1,65):
    h=i/66
    count=round(148*sin(pi*h)**.62)
    for k in range(count):
        a=(k+random.random())*2*pi/count
        p=body(h,a)
        if (p.x+2.28)**2+(abs(p.y)-2.2)**2+(p.z-7.19)**2<.54:continue
        length=random.uniform(.018,.046)
        width=random.uniform(.016,.041)
        if h>.85:length*=1.28
        drift=random.uniform(-.018,.018)+sin(a)*length*1.6
        lift=random.uniform(.008,.042)+max(0,h-.86)*.72
        def tuft(u,v):
            H=max(.002,h-u*length)
            A=a+(.5-v)*width*(1-u)+drift*u
            q=body(H,A)
            n=V((-cos(A),sin(A),2*H-1)).normalized()
            index=vert(q+n*(u*lift-.004),skin(q.z),0)
            groups[part]['uv'][index]=coat_uv(H,A)
            return index
        face(tuft(0,0),tuft(1,.5),tuft(0,1))
# A handful of swept crown plumes break up the perfectly spherical top.
for k in range(37):
    a=pi+random.uniform(-1.15,1.15)
    h=random.uniform(.908,.99)
    size=random.uniform(.23,.55)
    root=body(h,a)
    def crest(u,v):
        p=root+V((u*size, (v-.5)*.16*(.08+sin(pi*u)**.67)-sin(a)*u*size*.28,
                  -.052+size*(.72*u-.31*u*u)+.012*sin(pi*v)))
        idx=vert(p,'head',0)
        groups[part]['uv'][idx]=coat_uv(h-.02*u,a)
        return idx
    grid(6,2,crest)
# Curved vanes with a central rachis and falling edges.
def vane(p,end,width,j,c,s,tail=False):
    def point(u,v):
        w=(2*v-1)*width*(.04+sin(pi*u**.84)**.64)
        q=V(p).lerp(V(end),u)
        q+=V((0,w,.15*sin(pi*v)*sin(pi*u)**.45+.24*w)) if tail else V((.26*w,s*(.17*sin(pi*u)+.085*sin(pi*v)),w))
        return vert(q,j,c,u,v)
    grid(18,6,point,s<0 and not tail)
part='Plumage'
for k in range(7):
    d=(k-3)/3
    vane((2.6,d*.56,3.53),(6.68-.63*d*d,d*1.36,3.72-.44*d*d),.41,f'rectrix{k}',4,1,True)
for s,L in [(-1,'L'),(1,'R')]:
    part='Plumage'
    # Cambered shoulder, coverts and primaries share one continuous deformation field.
    def wing(u,v,depth,channel,along,across,index=None):
        x=-1.32+7.28*u
        width=1.58*max(.0001,sin(pi*u**.76))**.49
        z=5.06-1.72*u**1.48+width*v
        y=2.20+1.28*sin(pi*u**.76)**.65-.55*u**3-.26*v*v*width+depth
        # Deep shoulder anchors stay embedded during the entire fold.
        chain=['spine_02','shoulder_'+L,'elbow_'+L,'wrist_'+L,'wingtip_'+L]
        f=float(np.interp(u,[0,.155,.32,.53,.73],range(5)))
        i=min(3,int(f));blend=f-i
        weights={chain[i]:1-blend,chain[i+1]:blend}
        if u>.73 and index is not None:
            factor=min(1,(u-.73)/.14)
            weights={'wingtip_'+L:1-factor,f'fan{index}_{L}':factor}
        return vert((x,s*y,z),weights,channel,along,across)
    # Closed, lenticular underwing. Both halves share exactly the same edge
    # positions and skin weights. End caps taper inside the feather rows.
    def mantle(u,v):
        a=2*pi*v
        thickness=(.25+.26*(1-u))*max(0,sin(pi*u))**.71
        return wing(.008+.731*u,.938*cos(a),-.092-thickness*(1-sin(a)),2,u,.5+.46*cos(a))
    grid(52,36,mantle,s<0)
    # Round scapular feathers sweep across the base of the flight surface.
    # Their medial ends follow the torso and their tips follow the humerus.
    for k in range(15):
        f=k/14
        def scapular(t,v):
            cross=(f-.5)*1.85+(v-.5)*.35*(.08+sin(pi*t)**.58)
            u=.006+t*(.28-.075*abs(2*f-1)**2)
            idx=wing(u,cross,.204+.014*sin(pi*v)+.003*k,5,t,v)
            g=groups[part]
            q=V(g['points'][idx])
            q.x-=.53*(1-t)**2
            q.y-=s*.10*(1-t)
            q.z+=.12*(1-t)
            g['points'][idx]=tuple(q)
            return idx
        grid(14,5,scapular,s>0)
    for row,(start,limit,num,c) in enumerate([(.34,1,12,4),(.20,.79,11,3),(.09,.60,10,2),(.018,.40,8,5)]):
        for k in range(num):
            f=(k+.5)/num
            end=limit-(.205 if row==0 else .11)*abs(2*f-1)**1.7
            def blade(u,v):
                t=start+(end-start)*u
                width=(.04+sin(pi*u**.73)**.48)*1.56/num
                cross=(2*f-1)*.94+width*(2*v-1)
                # Keep the full camber and shingle offset inside each row's depth budget.
                layer=.052*row+.0026*k+.014*sin(pi*v)*sin(pi*u)
                return wing(t,cross,layer,c,u,v,k if row==0 else None)
            grid(18,6,blade,s>0)
    part='Feet'
    tube(lambda t:(.48-.72*t,s*1.23,1.05-.83*t),lambda t:.105+.04*(2*t-1)**2,'ankle_'+L,7)
    tube(lambda t:(-.4+.88*t,s*1.23,1.97-.98*t),lambda t:.16-.04*t,'knee_'+L,12)
    for a,l,d in [('inner',-.89,-.38),('middle',-1.14,0),('outer',-.9,.42),('hallux',.72,.08)]:
        j=a+'_'+L
        tube(lambda t:(-.24+l*t,s*(1.23+d*t),.2-.092*t+.035*sin(pi*t)),lambda t:.124-.056*t,j,7)
        tube(lambda t:(-.24+l*(1+.22*t),s*(1.23+d*(1+.22*t)),.11-.1*t*t),lambda t:.073-.071*t,j,8,6)
    center=V(joints['eye_'+L][0])
    axis=V((-.4,s*.91,.13)).normalized()
    side=V((.91,s*.4,0)).normalized();up=side.cross(axis)*s
    def eyePoint(a,b,r):return center+r*(axis*cos(a)*cos(b)+side*sin(a)*cos(b)+up*sin(b))
    part='Eyes'
    def eye(u,v):
        angle=2*pi*u
        r=.001+v*2.25
        direction=side*cos(angle)+up*sin(angle)
        pos=center+.593*(axis*cos(r)+direction*sin(r))
        idx=vert(pos,'eye_'+L,9)
        d=.488*min(1,sin(r)/.94)
        groups[part]['uv'][idx]=(.5+d*cos(angle),.3125+.625*d*sin(angle))
        return idx
    grid(72,42,eye,s<0)
    part='Orbit'
    def orbit(u,v):
        theta=u*2*pi
        radial=side*cos(theta)+up*sin(theta)
        return vert(center+radial*(.578+.072*v)+axis*(.169+.045*sin(pi*v)-.135*v),'head',12,.16+.8*v,u)
    grid(64,8,orbit,s<0)
    part='Glint'
    glint=eyePoint(-.36,.46,.591)
    grid(16,10,lambda u,v:vert(glint+.052*V((cos(2*pi*u)*sin(pi*v),sin(2*pi*u)*sin(pi*v),cos(pi*v))),'eye_'+L,10),True)
    for label in ('Upper','Lower','Third'):
        part='Lids' if label!='Third' else 'Membrane'
        def lid(u,v):
            angle=(u-.5)*pi
            def point(t):
                b=(1.56-v*(.18+1.41*t))*(-1 if label=='Lower' else 1)
                if label=='Third':return eyePoint(-1.56+v*(.1+3.02*t),angle,.602)
                return eyePoint(angle,b,.615)
            return vert(point(0),'head',11 if label=='Third' else 1,u,v,(label+L,point(1)-point(0)))
        grid(24,10,lid,(s>0)==(label!='Upper'))
part='Bill'
for sign,name in [(1,'upper'),(-1,'lower')]:
    def shell(u,v):
        angle=pi*v
        radius=.58*(1-u)**.83+.005
        crown=sin(angle)**1.32
        pit=exp(-((u-.36)/.048)**2-((abs(v-.5)-.33)/.049)**2) if sign>0 else 0
        x=-3.36-u*(2.05 if sign>0 else 1.97)
        y=cos(angle)*(radius-.042*pit)
        z=7.025+.27*u+.061*sin(pi*u)+sign*(.012+radius*crown*(.94 if sign>0 else .57)-.038*pit)
        idx=vert((x,y,z),'beak_'+name,7,shape=('Chirp',(0,0,sign*u*.055)))
        groups[part]['uv'][idx]=(.009+.982*u,(.8125 if sign>0 else .625)+.007+.1735*v)
        return idx
    grid(40,32,shell,sign<0)
    grid(40,2,lambda u,v:vert((-3.36-u*(2.05 if sign>0 else 1.97),(1-2*v)*(.58*(1-u)**.83+.005),7.025+.27*u+.061*sin(pi*u)+sign*.012),'beak_'+name,8,shape=('Chirp',(0,0,sign*u*.055))),sign>0)
    for i in range(len(groups[part]['uv'])-123,len(groups[part]['uv'])):
        groups[part]['uv'][i]=(.88,.64)
from details import face_atlas
face_atlas(out)
# Keep a smooth undercoat wherever the card layers part.
from mathutils.bvhtree import BVHTree
from PIL import ImageFilter
# Symmetric UV unwrap and short-range cosine hemisphere ambient occlusion.
obstacles=[groups[k] for k in ('Eyes','Bill')]
verts=[];polys=[]
for g in obstacles:
    polys.extend([tuple(i+len(verts) for i in f) for f in g['faces']])
    verts.extend(g['points'])
tree=BVHTree.FromPolygons(verts,polys)
ao=np.ones((129,129));color=np.zeros((129,129,3))
for i in range(129):
    h=.001+.998*i/128
    for k in range(129):
        a=pi*k/128
        p=body(h,a);X,Y,Z=p
        normal=(body(h+.0001,a)-p).cross(body(h,a+.0001)-p).normalized()
        tangent=normal.orthogonal().normalized()
        bitangent=normal.cross(tangent)
        for j in range(16):
            phi=j*2.39996
            ray=normal*sqrt(1-(j+.5)/16)+(tangent*cos(phi)+bitangent*sin(phi))*sqrt((j+.5)/16)
            distance=tree.ray_cast(p+.004*normal,ray,1.2)[3]
            if distance is not None:ao[i,k]-=.038*(1-distance/1.2)
        f=np.clip(.5+.6*(X+1.45-.45*(5-Z)-.32*(5-Z)**2)+max(0,Z-6.68)*2.3,0,1)
        t=np.clip(.44+.095*X+.05*(7-Z),0,1)
        color[i,k]=(1-f)*(rgb('ffedcf')+(rgb('ffaf83')-rgb('ffedcf'))*t)+f*(rgb('ffad47')+(rgb('ff5329')-rgb('ffad47'))*t)
ao=np.array(Image.fromarray((ao*255).astype('uint8')).filter(ImageFilter.GaussianBlur(1.1)))/255
# Bake the supercilium into the undercoat so every vertex follows the same neck skin.
coat=np.array(Image.fromarray((color*ao[...,None]).astype('uint8')).resize((1536,1536),Image.Resampling.BICUBIC),dtype='f')
h,a=np.mgrid[:1536,:1536].astype('f')/1535
u=np.clip((a*pi-.23)/2.22,0,1)
arch=.669+.126*np.sin(pi*u**.92)
border=.038*np.maximum(0,np.sin(pi*u))**.8
mask=np.clip((border-abs(h-arch))*490+.23,0,1)[...,None]
coat=coat*(1-mask)+np.array([255,226,178])*mask
noise=rng.normal(0,1,h.shape)
for d in range(1,12):noise=.75*noise+.25*np.roll(noise,(1,-1),(0,1))
save('body.png',coat+noise[...,None]*9)

for i,row in enumerate(rows):
    for k,index in enumerate(row):
        groups['Body']['uv'][index]=[.005+.99*min(k,96-k)/48,.005+.99*i/80]
for label,g in groups.items():
    mesh=bpy.data.meshes.new(label);mesh.from_pydata(g['points'],[],g['faces']);mesh.update()
    obj=bpy.data.objects.new(label,mesh);scene.collection.objects.link(obj)
    uv=mesh.uv_layers.new(name='st')
    for loop in mesh.loops:uv.data[loop.index].uv=g['uv'][loop.vertex_index]
    for f in mesh.polygons:f.use_smooth=True
    if label=='Down':
        normals=[]
        for p in mesh.vertices:
            x,y,z=p.co
            n=V(((x+(1 if z>6 else 0))*.74,y,z-(6.5 if z>6 else 4.6))).normalized()
            normals.append(tuple(n.lerp(p.normal,.095).normalized()))
        mesh.normals_split_custom_set_from_vertices(normals)
        g['normals']=normals
    else:g['normals']=[tuple(p.normal) for p in mesh.vertices]
    for i,weights in enumerate(g['weights']):
        for j,w in weights.items():
            (obj.vertex_groups.get(j) or obj.vertex_groups.new(name=j)).add([i],w,'REPLACE')
    obj.parent=rig;obj.modifiers.new('Skin','ARMATURE').object=rig
    if g['shapes']:obj.shape_key_add(name='Basis')
    for name,deltas in g['shapes'].items():
        key=obj.shape_key_add(name=name)
        for i,d in deltas:key.data[i].co+=V(d)
    mat=bpy.data.materials.new(label);mat.use_nodes=True;mesh.materials.append(mat)
    nodes=mat.node_tree.nodes;link=mat.node_tree.links.new
    shader=nodes.get('Principled BSDF')
    g['rough']=dict(Eyes=.105,Bill=.29,Feet=.48,Glint=.14).get(label,.61)
    shader.inputs['Roughness'].default_value=g['rough']
    def tex(file,raw=False):
        node=nodes.new('ShaderNodeTexImage');node.image=bpy.data.images.load(str(out/file),check_existing=True)
        if raw:node.image.colorspace_settings.name='Non-Color'
        return node.outputs[0]
    g['color']='body.png' if label in ('Body','Down') else 'portrait.png' if label in ('Eyes','Bill') else 'vane.png'
    link(tex(g['color']),shader.inputs['Base Color'])

    if label=='Membrane':shader.inputs['Alpha'].default_value=.38
    if label=='Glint':shader.inputs['Emission Strength'].default_value=.85
    if label in ('Body','Down','Plumage','Feet'):
        normal=nodes.new('ShaderNodeNormalMap');link(tex('normal.png',True),normal.inputs['Color']);link(normal.outputs[0],shader.inputs['Normal'])
clips={}
rig.animation_data_create()
for clip in ['idlePerch','lookAround','peckAndForage','preenAndFluff','hop','fly']:
    action=bpy.data.actions.new(clip);rig.animation_data.action=action
    frames=[]
    for frame in range(61):
        t=frame/60;phase=t*2*pi;w=sin(phase);pulse=sin(pi*t)**2
        pose={'spine_02':(0,.035*w,0)}
        if clip=='lookAround':
            for neck in ('neck_01','neck_02','neck_03','head'):pose[neck]=(.025*w,0,.12*sin(phase*2))
        if clip=='peckAndForage':
            a=sin(phase*2)**8
            pose.update(pelvis=(0,-.79*a,0),neck_01=(0,-.42*a,0),beak_lower=(0,-.12*a,0))
        if clip=='preenAndFluff':
            for neck in ('neck_01','neck_02','neck_03','head'):pose[neck]=(0,-.07*pulse,.15*pulse)
            pose['spine_01']=(.08*sin(phase*9)*pulse,0,0)
        if clip=='fly':
            pose['pelvis']=(0,-.39*pulse,-.58*pulse)
            for side in ('L','R'):
                pose['hip_'+side]=(0,-1.42*pulse,0)
                pose['knee_'+side]=(0,.49*pulse,0)
                pose['ankle_'+side]=(0,-.44*pulse,0)
        offsets={'root':(0,0,2*pulse if clip=='hop' else 2.8*pulse if clip=='fly' else 0)}
        if clip=='fly':
            for side in ('L','R'):
                for joint,cm in [('elbow_',.9),('wrist_',1.1),('wingtip_',.8)]:
                    offsets[joint+side]=(cm*pulse*(1-.64*max(0,cos(phase*5))),0,0)
                for k in range(12):
                    pose[f'fan{k}_{side}']=(0,-(k/11-.5)*.3*pulse,0)
        for s,L in [(-1,'L'),(1,'R')]:
            if clip in ('fly','preenAndFluff'):
                pose['clavicle_'+L]=(s*(.88*sin(phase*5)+.14)*pulse,0,0)
                pose['shoulder_'+L]=(s*1.42*pulse if clip=='fly' else 0,0,s*pulse*(1.11 if clip=='fly' else .21))
                pose['wrist_'+L]=(0,-.35*pulse*max(0,cos(phase*5)),s*.29*pulse*cos(phase*5))
        frames.append([pose,offsets])
        for j,b in rig.pose.bones.items():
            b.rotation_mode='XYZ';b.rotation_euler=pose.get(j,(0,0,0))
            if j in pose:b.keyframe_insert('rotation_euler',frame=frame+1)
            if j in offsets:b.location=offsets[j];b.keyframe_insert('location',frame=frame+1)
    clips[clip]=frames
    rig.animation_data.action=None
    track=rig.animation_data.nla_tracks.new();track.name=clip;track.strips.new(clip,1,action);track.mute=True
scene.frame_set(1)
for b in rig.pose.bones:b.matrix_basis.identity()
(out/'bird.json').write_text(json.dumps([joints,groups,clips]))
subprocess.run([sys.executable,str(base/'pack.py')],check=True)
bpy.ops.file.pack_all();scene.render.use_persistent_data=False
def aim(obj):obj.rotation_euler=(V((.05,0,4.5))-obj.location).to_track_quat('-Z','Y').to_euler()
bpy.ops.object.camera_add(location=(-12,-32,9))
scene.camera=bpy.context.object;aim(scene.camera);scene.camera.data.type='ORTHO';scene.camera.data.ortho_scale=14.6
for loc,power,size in [((-6,-7,14),1250,8),((5,4,11),1700,6),((3,-9,5),420,5)]:
    bpy.ops.object.light_add(type='AREA',location=loc)
    light=bpy.context.object;light.data.energy=power;light.data.shape='DISK';light.data.size=size;aim(light)
scene.world=bpy.data.worlds.new('Sky');scene.world.color=(.53,.74,1)
bpy.ops.mesh.primitive_plane_add(size=200)
floor=bpy.data.materials.new('SkyBlue');floor.diffuse_color=(.29,.59,.94,1);bpy.context.object.data.materials.append(floor)
scene.render.engine='CYCLES';scene.cycles.samples=12;scene.cycles.use_denoising=True
scene.render.resolution_x=1080;scene.render.resolution_y=960;scene.render.resolution_percentage=100
scene.view_settings.view_transform='Standard'
scene.view_settings.exposure=-1.15
scene.render.filepath=str(base/'Preview.png')
bpy.ops.wm.save_as_mainfile(filepath=str(out/'RenBird.blend'))
bpy.ops.render.render(write_still=True)
import shutil;shutil.copyfile(out/'vane.png',base/'Vane.png')
