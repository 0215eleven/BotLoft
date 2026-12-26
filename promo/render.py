#!/usr/bin/env python3
"""Reproducible 54-second BotLoft launch film. Run capture_ui.py first."""
from __future__ import annotations
import argparse
import math
import subprocess
import wave
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE=Path(__file__).resolve().parent
ROOT=HERE.parent
W,H,FPS,DURATION=540,960,30,54
FONT=HERE/'NotoSansSC-subset.otf'
BOLD=ROOT/'ios/BotLoft/Resources/Fonts/PlusJakartaSans-Bold.ttf'
ASSETS=ROOT/'ios/BotLoft/Resources/Assets.xcassets'
CUTS=[0,3,9,15,21,27,33,39,45,50,54]
SCENES=[
 ('所有 AI 助手','一个 App 里组队干活','ALL YOUR AI. ONE CREW.'),
 ('一个工作台','所有助手，全部就位','THE CREW ASSEMBLES'),
 ('问一个问题','让答案实时生长','IDEAS IN MOTION'),
 ('告别单打独斗','打开 Rooms 群聊','INTRODUCING ROOMS'),
 ('三个 AI','接力完成一件事','BETTER TOGETHER'),
 ('四种协作方式','为每个任务找到节奏','FOUR WAYS TO THINK'),
 ('从草稿到定案','每一步都有回应','BUILD ON EVERY IDEA'),
 ('你的视觉','由你决定','LIGHT / DARK / YOURS'),
 ('对话留在本机','工作空间属于你','ON THIS IPHONE'),
 ('BotLoft','一个人的 AI 团队','ALL YOUR AI. ONE PLACE.'),
]
BLUE='#8c93ff'; TEAL='#62d7cf'; WHITE='#f7f8ff'; MUTED='#9ca4c3'

def font(size,latin=False): return ImageFont.truetype(str(BOLD if latin else FONT),size)
def drawtext(d,xy,s,size,color=WHITE,anchor=None,latin=False):
    d.text(xy,s,font=font(size,latin),fill=color,anchor=anchor,stroke_width=0)
def clamp(v): return max(0,min(1,v))
def ease(v): v=clamp(v);return 1-(1-v)**3

def backdrop():
    y,x=np.mgrid[:H,:W].astype(np.float32)
    a=np.exp(-((x-80)**2/(340**2)+(y-230)**2/(310**2)))
    b=np.exp(-((x-470)**2/(290**2)+(y-680)**2/(380**2)))
    arr=np.empty((H,W,3),np.uint8)
    arr[:,:,0]=6+15*a+8*b;arr[:,:,1]=8+12*a+18*b;arr[:,:,2]=17+38*a+40*b
    return Image.fromarray(arr)
BG=backdrop()

def mark(name):
    return Image.open(ASSETS/f'Mark{name}.imageset'/f'Mark{name}@2x.png').convert('RGBA')
MARKS={name:mark(name) for name in ['Grok','Dot','Muse','Hark','Hermes','Antigravity','Cue','Orca']}
LOGO=Image.open(ASSETS/'BotLoftLogo.imageset'/'BotLoftLogo@2x.png').convert('RGBA')
UI={p.stem:Image.open(p).convert('RGBA') for p in (HERE/'ui-frames').glob('*.png')}

def glow(im,t):
    layer=Image.new('RGBA',(W,H)); d=ImageDraw.Draw(layer,'RGBA')
    for i in range(2):
        cx=(80 if i==0 else 450)+40*math.sin(t*.95+i)
        cy=(360 if i==0 else 600)+55*math.cos(t*.73+i)
        r=120
        d.ellipse((cx-r,cy-r,cx+r,cy+r),fill=(84,84,246,105) if i==0 else (43,183,211,90))
    im.alpha_composite(layer.filter(ImageFilter.GaussianBlur(90)))
    d=ImageDraw.Draw(im,'RGBA')
    for i in range(44):
        xx=(i*137+int(t*19*(1+i%3)))%W; yy=(i*97+int(t*11*(1+i%4)))%H
        d.ellipse((xx,yy,xx+2,yy+2),fill=(160,172,255,50+i%4*13))
    d.line((40,96,W-40,96),fill=(180,200,255,25),width=1)
    d.line((40,866,W-40,866),fill=(180,200,255,25),width=1)

def phone(im,key,x=270,y=568,w=350,tilt=0,alpha=1):
    if key not in UI: key='chat-light-10'
    src=UI[key]
    sw=w-16; sh=int(sw*844/390)
    face=src.resize((sw,sh),Image.Resampling.BILINEAR)
    shell=Image.new('RGBA',(w,sh+17));d=ImageDraw.Draw(shell)
    d.rounded_rectangle((0,0,w-1,sh+16),radius=53,fill='#9ba2c1')
    d.rounded_rectangle((2,2,w-3,sh+14),radius=51,fill='#12141e')
    d.rounded_rectangle((7,7,w-8,sh+9),radius=46,fill='#090a0f')
    mask=Image.new('L',face.size);ImageDraw.Draw(mask).rounded_rectangle((0,0,sw-1,sh-1),radius=42,fill=255)
    shell.paste(face,(8,8),mask)
    d=ImageDraw.Draw(shell,'RGBA'); d.rounded_rectangle((4,4,w-5,sh+12),radius=51,outline=(226,233,255,125),width=2)
    if tilt: shell=shell.rotate(tilt,resample=Image.Resampling.BICUBIC,expand=True)
    if alpha<1: shell.putalpha(shell.getchannel('A').point(lambda a:int(a*alpha)))
    shadow=Image.new('RGBA',shell.size);shadow.putalpha(shell.getchannel('A').filter(ImageFilter.GaussianBlur(20)).point(lambda a:int(a*.55)))
    xx=int(x-shell.width/2);yy=int(y-shell.height/2)
    im.alpha_composite(shadow,(xx+9,yy+18)) if xx+shadow.width+9<=W and yy+shadow.height+18<=H and xx>=0 and yy>=0 else im.paste(shadow,(xx+9,yy+18),shadow)
    im.paste(shell,(xx,yy),shell)

def float_marks(im,t,scene):
    d=ImageDraw.Draw(im,'RGBA'); names=list(MARKS)
    for i,name in enumerate(names):
        phi=i*math.tau/len(names)+t*.18
        targetx=270+205*math.cos(phi);targety=570+245*math.sin(phi)
        if scene==0:
            intro=ease((t-.13-i*.13)/.8)
            x=270+(targetx-270)*intro+(1-intro)*math.cos(phi)*400
            y=560+(targety-560)*intro+(1-intro)*math.sin(phi)*450
        else:
            x=targetx;y=targety
        if scene==0 and 120<x<420 and 280<y<655:
            x=48 if x<270 else 492
        sz=43 if i<4 else 33
        d.ellipse((x-sz/2-6,y-sz/2-6,x+sz/2+6,y+sz/2+6),fill=(98,95,205,36),outline=(153,151,255,60),width=1)
        icon=MARKS[name].resize((sz,sz),Image.Resampling.LANCZOS)
        im.paste(icon,(int(x-sz/2),int(y-sz/2)),icon)

def headline(im,scene,local):
    if scene==0: return
    first,second,english=SCENES[scene]
    enter=ease(local/.42)
    y=int(142+19*(1-enter))
    d=ImageDraw.Draw(im,'RGBA')
    drawtext(d,(270,y-33),english,13,TEAL,anchor='mm',latin=True)
    drawtext(d,(270,y+15),first,34,WHITE,anchor='mm')
    drawtext(d,(270,y+65),second,32,BLUE if scene not in (4,8) else TEAL,anchor='mm')
    d.rounded_rectangle((220,238,320,241),radius=2,fill=(110,124,245,180))

def frame(t):
    t=min(DURATION-.001,max(0,t))
    scene=max(i for i,c in enumerate(CUTS[:-1]) if t>=c)
    local=t-CUTS[scene]
    im=BG.convert('RGBA');glow(im,t)
    if scene==0:
        d=ImageDraw.Draw(im,'RGBA')
        kick=ease((t-.08)/.48)
        drawtext(d,(270,340),'所有 AI 助手',45,WHITE,anchor='mm')
        drawtext(d,(270,420),'一个 App 里',49,BLUE,anchor='mm')
        drawtext(d,(270,494),'组队干活',54,TEAL,anchor='mm')
        float_marks(im,t,0)
    elif scene==9:
        size=int(88+28*ease(local/1.2)+4*math.sin(local*4))
        logo=LOGO.resize((size,size),Image.Resampling.LANCZOS)
        im.paste(logo,((W-size)//2,404-size//2),logo)
        d=ImageDraw.Draw(im)
        if local>.35:drawtext(d,(270,527),'BotLoft',59,WHITE,anchor='mm',latin=True)
        if local>.95:drawtext(d,(270,603),'一个人的 AI 团队',30,TEAL,anchor='mm')
        drawtext(d,(270,773),'ALL YOUR AI. ONE PLACE.',14,MUTED,anchor='mm',latin=True)
    else:
        headline(im,scene,local)
        bob=9*math.sin(local*2.7)
        if scene==1:
            phone(im,'agents-light-00',270+16*math.sin(local*.9),615+bob,w=310,tilt=-5+3*math.sin(local*1.3))
            for i,name in enumerate(list(MARKS)[:6]):
                a=ease((local-.35-i*.3)/.45)
                if a==0:continue
                x=52+(i%2)*435+(-1 if i%2 else 1)*50*(1-a)
                y=327+(i//2)*175
                layer=Image.new('RGBA',(56,56));ld=ImageDraw.Draw(layer,'RGBA');ld.ellipse((0,0,55,55),fill=(133,122,244,145),outline=(215,216,255,190),width=2)
                im.paste(layer,(int(x)-6,int(y)-6),layer)
                ic=MARKS[name].resize((43,43),Image.Resampling.LANCZOS)
                im.paste(ic,(int(x),int(y)),ic)
        elif scene==2:
            phone(im,f'chat-light-{min(10,int(clamp(local/5.2)*10)):02}',270+15*math.sin(local*.7),615+bob,w=315,tilt=3*math.sin(local*.8))
        elif scene==3:
            phone(im,'rooms-light-00',270-14*math.sin(local*.8),615+bob,w=310,tilt=5-3*math.sin(local))
            for i,name in enumerate(['Grok','Dot','Muse']):
                a=ease((local-i*.38)/.65)
                x=30 if i!=1 else 468
                y=385+i*125+20*(1-a)
                layer=Image.new('RGBA',(55,55));ld=ImageDraw.Draw(layer,'RGBA');ld.ellipse((0,0,54,54),fill=(134,121,234,int(125*a)),outline=(220,218,255,int(175*a)),width=2)
                im.paste(layer,(int(x)-4,int(y)-4),layer)
                ic=MARKS[name].resize((46,46),Image.Resampling.LANCZOS)
                im.paste(ic,(int(x),int(y)),ic)
        elif scene==4:
            phone(im,f'room-light-{min(10,int(clamp(local/5.6)*10)):02}',270+12*math.sin(local*.9),615+bob,w=315,tilt=-2+2*math.sin(local))
        elif scene==5:
            idx=min(3,int(local/1.5))
            phone(im,f'modes-light-{idx:02}',270+7*math.sin(local*2),615+bob,w=310,tilt=2*math.sin(local*1.6))
        elif scene==6:
            idx=min(10,int(clamp(local/5.5)*10))
            phone(im,f'room-dark-{idx:02}',270+12*math.sin(local),615+bob,w=315,tilt=-3*math.cos(local))
        elif scene==7:
            dark=(int(local/1.5)%2==1)
            phone(im,'chat-light-10',145+4*math.sin(local*1.5),605+bob,w=205,tilt=-5+2*math.sin(local*1.2))
            phone(im,'chat-dark-10',395+4*math.sin(local*1.5),615-bob,w=205,tilt=5-2*math.sin(local*1.2))
        else:
            phone(im,'settings-'+('light' if local>2.5 else 'dark')+'-00',270+12*math.sin(local*.8),615+bob,w=310,tilt=3*math.sin(local))
    # Editorial flash on every major downbeat, contained to keep text legible.
    if scene>0 and local<.095:
        flash=Image.new('RGBA',(W,H),(217,225,255,int(115*(1-local/.095))))
        im.alpha_composite(flash)
    return im.convert('RGB')

def soundtrack(path):
    sr=48000;n=sr*DURATION;a=np.zeros(n,np.float32);rng=np.random.default_rng(430)
    def add(start,sound):
        p=int(start*sr);end=min(n,p+len(sound));
        if p>=0 and p<end:a[p:end]+=sound[:end-p]
    # 120 BPM: every scene transition hits a whole-number beat.
    chords=[(110,164.81,220),(98,146.83,196),(130.81,164.81,261.63),(87.31,130.81,174.61)]
    for bar in range(27):
        tm=np.arange(2*sr,dtype=np.float32)/sr
        chord=chords[bar%4]
        pad=sum(np.sin(2*np.pi*f*tm+0.25*np.sin(2*np.pi*.4*tm)) for f in chord)/3
        add(bar*2,pad*np.minimum(1,tm*5)*np.minimum(1,(2-tm)*4)*.14)
        for step in range(8):
            tt=np.arange(int(.22*sr),dtype=np.float32)/sr
            note=chord[(step+bar)%3]* (4 if step%2==0 else 2)
            add(bar*2+step*.25,(np.sin(2*np.pi*note*tt)+.25*np.sin(4*np.pi*note*tt))*np.exp(-tt*15)*.064)
    for beat in range(DURATION*2):
        tt=np.arange(int(.25*sr),dtype=np.float32)/sr
        if beat%2==0:
            phase=2*np.pi*(50*tt+150*(1-np.exp(-40*tt))/40)
            add(beat*.5,np.sin(phase)*np.exp(-tt*20)*.48)
        else:
            noise=rng.standard_normal(len(tt)).astype(np.float32)
            add(beat*.5,(noise-np.roll(noise,1))*np.exp(-tt*27)*.095)
        for sub in range(2):
            tt2=np.arange(int(.055*sr),dtype=np.float32)/sr
            ns=rng.standard_normal(len(tt2)).astype(np.float32)
            add(beat*.5+sub*.25,(ns-np.roll(ns,1))*np.exp(-tt2*85)*.028)
    for cut in CUTS[1:-1]:
        tt=np.arange(int(.48*sr),dtype=np.float32)/sr
        add(cut,(np.sin(2*np.pi*(90*tt+800*tt*tt))*.16+rng.standard_normal(len(tt))*.024)*np.exp(-tt*12))
        tt=np.arange(int(.22*sr),dtype=np.float32)/sr
        add(cut,np.sin(2*np.pi*(70*tt+170*(1-np.exp(-30*tt))/30))*np.exp(-tt*12)*.38)
        tt=np.arange(int(.55*sr),dtype=np.float32)/sr
        add(cut-.55,rng.standard_normal(len(tt)).astype(np.float32)*np.linspace(0,.05,len(tt)))
    fade=np.minimum(1,np.arange(n,dtype=np.float32)/(sr*.13))*np.minimum(1,(n-np.arange(n,dtype=np.float32))/(sr*.6))
    a=np.tanh(a*1.9)*fade
    rms=float(np.sqrt(np.mean(a*a)))
    a=np.tanh(a*(10**(-14/20)/max(.0001,rms)))
    a*=.88/max(float(np.max(np.abs(a))),.88)
    with wave.open(str(path),'wb') as wf:
        wf.setnchannels(1);wf.setsampwidth(2);wf.setframerate(sr);wf.writeframes((a*32767).astype('<i2').tobytes())

def cover():
    base=frame(4.8).resize((810,1440),Image.Resampling.LANCZOS)
    im=Image.new('RGB',(1080,1440),'#080b1b');im.paste(base,(135,0));d=ImageDraw.Draw(im)
    d.rounded_rectangle((100,100,980,385),radius=38,fill='#10142be8')
    drawtext(d,(540,165),'BOTLOFT  /  iOS',28,TEAL,anchor='mm',latin=True)
    drawtext(d,(540,242),'所有 AI 助手',72,WHITE,anchor='mm')
    drawtext(d,(540,329),'一个 App 里组队干活',56,BLUE,anchor='mm')
    return im

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--preview',action='store_true');parser.add_argument('--crf',type=int,default=27);args=parser.parse_args()
    missing=[k for k in ['agents-light-00','room-light-10','settings-dark-00'] if k not in UI]
    if missing:raise RuntimeError(f'Run python3 promo/capture_ui.py first: {missing}')
    checks=HERE/'checks';checks.mkdir(exist_ok=True)
    for i,t in enumerate([1,5,11,17,23,29,35,41,47,52]):
        frame(t).resize((1080,1920),Image.Resampling.LANCZOS).save(checks/f'{i:02}-{t:02}s.png')
    cover().save(HERE/'cover.png')
    if args.preview:return
    wav=HERE/'soundtrack.wav';soundtrack(wav)
    cmd=['ffmpeg','-y','-loglevel','error','-f','rawvideo','-pixel_format','rgb24','-video_size',f'{W}x{H}','-framerate',str(FPS),'-i','pipe:0','-i',str(wav),'-vf','scale=1080:1920:flags=lanczos,format=yuv420p','-c:v','libx264','-preset','veryfast','-crf',str(args.crf),'-maxrate','1550k','-bufsize','3100k','-frames:v',str(DURATION*FPS),'-c:a','aac','-b:a','128k','-af','volume=0.94,volume=1.55,asoftclip=type=tanh:threshold=0.72,volume=0.84','-movflags','+faststart','-shortest',str(HERE/'botloft-promo.mp4')]
    proc=subprocess.Popen(cmd,stdin=subprocess.PIPE)
    try:
        for i in range(DURATION*FPS):
            proc.stdin.write(frame(i/FPS).tobytes())
            if i%150==0:print(f'{i}/{DURATION*FPS}',flush=True)
    finally:proc.stdin.close()
    if proc.wait():raise RuntimeError('ffmpeg failed')
    wav.unlink()
if __name__=='__main__':main()
