"""Procedural iris and bill atlas. Generate in bands to bound scratch memory."""
import numpy as np
from PIL import Image

def face_atlas(folder):
    rng=np.random.default_rng(74)
    atlas=np.empty((4096,4096,3),dtype='uint8')
    for start in range(0,4096,128):
        y,x=np.mgrid[start:start+128,:4096].astype('f')
        u=x/4095
        if start<2560:
            X=(u-.5)*2
            Y=y/1279.5-1
            r=np.hypot(X,Y)
            a=np.arctan2(Y,X)
            fibers=np.sin(131*a+6*r)+.6*np.sin(237*a-9*r)+.4*np.sin(393*a+20*r)
            light=np.clip((.8-Y)*.96,.15,1.4)
            light*=.78+.09*fibers+.05*np.sin(29*a+3*r)+rng.normal(0,.025,u.shape)
            iris=np.clip((.972-r)*6,0,1)*np.clip((r-.51)*7,0,1)
            pupil=np.clip((np.hypot(X+.12,Y-.09)-.62)*160,0,1)
            color=np.array([16,10,14])+np.array([244,123,26])*(light*iris*pupil)[...,None]
            # Broad studio reflection across the top of the cornea
            color+=np.array([35,39,48])*(np.clip((Y-.22+.14*X*X)*16,0,1)*np.exp(-((Y-.4)/.4)**2))[...,None]
        else:
            v=(y-2560)/1536
            t=v*2%1
            grain=3*np.sin(483*t+9*u)+2*np.sin(921*t+21*u)+rng.normal(0,2,u.shape)
            shade=.58+.38*np.sin(t*np.pi)+.2*np.exp(-((t-.5)*20)**2)
            base=np.array([190,77,44]) if start>=3328 else np.array([119,44,33])
            color=base*shade[...,None]*(1-.63*u[...,None])+grain[...,None]
            color+=np.array([50,32,20])*np.exp(-((u-.22)/.25)**2)[...,None]
            if start>=3328:
                d=np.hypot((u-.365)/.048,(abs(t-.5)-.316+.27*(u-.365))/.043)
                color+=np.array([45,26,22])*np.exp(-((d-1.12)*5)**2)[...,None]
                color*=1-.94*np.clip((1-d)*9,0,1)[...,None]
        atlas[start:start+128]=np.clip(color,0,255)
    Image.fromarray(atlas[::-1]).save(folder/'portrait.png')
