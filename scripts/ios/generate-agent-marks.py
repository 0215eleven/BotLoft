#!/usr/bin/env python3
"""Regenerate the monochrome template brand marks used by the iOS app
(ios/BotLoft/Resources/Assets.xcassets/Mark<Platform>.imageset).

Sources: the desktop platform logos in src/renderer/src/assets/platforms (vector where
available) plus the iOS Orca asset. Each logo is reduced to its mark only (no tile/background),
flattened to black + alpha, trimmed, squared, and exported @2x/@3x with
template-rendering-intent=template so SwiftUI/UIKit tint it with the theme ink color.
Grok's desktop asset is a cropped photo-style tile, so its ghost is redrawn as a clean
circle with two slanted eye slots in the same proportions.

Requires: pip install cairosvg pillow numpy
"""
import re, io, base64, math
import numpy as np, cairosvg
from PIL import Image, ImageDraw, ImageFilter
import os as _os
R=_os.path.abspath(_os.path.join(_os.path.dirname(__file__),'..','..'))+'/'
P=R+'src/renderer/src/assets/platforms/'
A=R+'ios/BotLoft/Resources/Assets.xcassets/'
N=768
def svg_alpha(svg, w=N, h=N):
    png=cairosvg.svg2png(bytestring=svg.encode(), output_width=w, output_height=h)
    return np.asarray(Image.open(io.BytesIO(png)).convert('RGBA'))[:,:,3].astype(float)/255
def paths(svgtxt):
    return re.findall(r'<path[^>]*?\sd="([^"]+)"', svgtxt, re.S)
masks={}
# Dot ring
d=open(P+'dot.svg').read(); p=paths(d)[0]
masks['Dot']=svg_alpha(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><path fill-rule="evenodd" d="{p}" fill="#000"/></svg>')
# Hark
d=open(P+'hark.svg').read(); p=paths(d)[0]
masks['Hark']=svg_alpha(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 36 36"><path d="{p}" fill="#000"/></svg>')
# Muse
d=open(P+'muse.svg').read(); p=paths(d)[0]
masks['Muse']=svg_alpha(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="20 16 56 56"><path d="{p}" fill="#000"/></svg>')
# Cue: blob minus eye-white minus chevron plus pupil
d=open(P+'cue.svg').read(); ps=paths(d)
g='<g transform="translate(1.69, 17.5) scale(2.04) rotate(15 15 15)">'
def cue(i): return svg_alpha(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-16 -16 96 96">{g}<path d="{ps[i]}" fill="#000"/></g></svg>')
blob,chev,eye,pupil=cue(0),cue(1),cue(2),cue(3)
masks['Cue']=np.clip(blob-chev-eye+pupil,0,1)
# Antigravity alpha
masks['Antigravity']=np.asarray(Image.open(P+'antigravity.png').convert('RGBA'))[:,:,3].astype(float)/255
# Hermes line art luminance
h=np.asarray(Image.open(P+'hermes.png').convert('L')).astype(float)
masks['Hermes']=np.clip((h-40)/170,0,1)
# Orca: light strokes inside dark tile; drop bright bevel border
s=open(A+'PlatformOrca.imageset/PlatformOrca.svg').read()
o=Image.open(io.BytesIO(base64.b64decode(re.search(r'base64,([^"]+)',s).group(1)))).convert('RGBA')
ol=np.asarray(o.convert('L')).astype(float); oa=np.asarray(o)[:,:,3]
inner=Image.new('L',o.size,0); ImageDraw.Draw(inner).rounded_rectangle([40,40,o.size[0]-40,o.size[1]-40],radius=30,fill=255)
masks['Orca']=np.clip((ol-60)/50,0,1)*(np.asarray(inner)/255)*(oa>250)
# Grok: redraw clean ghost (full circle + two slanted eye slots), same proportions as the desktop logo
S=N; im=Image.new('L',(S,S),0); dr=ImageDraw.Draw(im)
c=S/2; r=S*0.46; dr.ellipse([c-r,c-r,c+r,c+r],fill=255)
def slot(x0,y0,x1,y1,w):
    dr.line([(x0*S,y0*S),(x1*S,y1*S)],fill=0,width=int(w*S))
    for x,y in((x0,y0),(x1,y1)): dr.ellipse([x*S-w*S/2,y*S-w*S/2,x*S+w*S/2,y*S+w*S/2],fill=0)
slot(0.385,0.40,0.465,0.575,0.105); slot(0.595,0.315,0.675,0.49,0.105)
masks['Grok']=np.asarray(im).astype(float)/255
import json, os
for name,m in masks.items():
    a=Image.fromarray((np.clip(m,0,1)*255).astype('uint8'))
    bb=a.point(lambda v:255 if v>8 else 0).getbbox(); a=a.crop(bb)
    w,h=a.size; side=max(w,h); sq=Image.new('L',(side,side),0); sq.paste(a,((side-w)//2,(side-h)//2))
    d=A+f'Mark{name}.imageset/'; os.makedirs(d,exist_ok=True)
    imgs=[]
    for sc,px in ((2,96),(3,144)):
        al=sq.resize((px,px),Image.LANCZOS)
        out=Image.new('RGBA',(px,px),(0,0,0,0)); out.putalpha(al)
        fn=f'Mark{name}@{sc}x.png'; out.save(d+fn,optimize=True)
        imgs.append({"filename":fn,"idiom":"universal","scale":f"{sc}x"})
        # preview
    json.dump({"images":imgs,"info":{"author":"xcode","version":1},"properties":{"template-rendering-intent":"template"}},open(d+'Contents.json','w'),indent=2)
    print(name,bb,(w,h))
