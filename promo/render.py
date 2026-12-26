#!/usr/bin/env python3
"""Deterministic, sample-free BotLoft vertical promo. Run from any directory."""
from __future__ import annotations

import argparse
import math
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
W, H, FPS, DURATION = 540, 960, 30, 48
CJK = HERE / 'NotoSansSC-subset.ttf'
LATIN = ROOT / 'ios/BotLoft/Resources/Fonts/PlusJakartaSans-Bold.ttf'
BLUE, VIOLET, TEAL, WHITE, MUTED = '#6879ff', '#af76f8', '#62d7cf', '#f7f8ff', '#a9b0cc'
SCENES = [0, 3, 9, 15, 22, 29, 36, 42, 48]
CAPTIONS = [
    ('你的 AI，', '为什么还在各聊各的？', 'ONE QUESTION. EVERY MIND.'),
    ('一个工作台。', '所有 AI 就位。', 'MEET YOUR CREW'),
    ('想问谁，', '随手切换。', 'ONE TAP AWAY'),
    ('不只是聊天。', '让 AI 组队。', 'INTRODUCING ROOMS'),
    ('并行回答，', '交叉复核。', 'THINK TOGETHER'),
    ('接力推进，', '拆解任务。', 'BUILT TO COLLABORATE'),
    ('原生 iPhone 工作台。', '数据留在设备。', 'YOUR SPACE. YOUR DATA.'),
    ('BotLoft', '一个人的 AI 团队', 'ALL YOUR AI. ONE PLACE.'),
]
AGENTS = [('Grok Bot', '#4b5675', 'G'), ('ChatGPT Dot', '#54c6a0', 'D'),
          ('Meta Muse', '#4488f9', 'M'), ('Hark', '#e6a869', 'H'),
          ('Hermes', '#a477ee', 'H')]


def font(size, latin=False):
    f = ImageFont.truetype(str(LATIN if latin else CJK), size)
    if not latin:
        try:
            f.set_variation_by_axes([760])
        except (OSError, ValueError):
            pass
    return f


def text(draw, xy, value, size, fill=WHITE, latin=False, anchor=None):
    f = font(size, latin)
    draw.text(xy, value, font=f, fill=fill, anchor=anchor, stroke_width=0)
    return draw.textbbox(xy, value, font=f, anchor=anchor)


def pill(draw, box, fill, outline=None, radius=18, width=1):
    draw.rounded_rectangle(tuple(map(int, box)), radius=radius, fill=fill, outline=outline, width=width)


def smooth(x):
    x = min(1., max(0., x))
    return x*x*(3-2*x)


def bg():
    y, x = np.mgrid[:H, :W].astype(np.float32)
    r = np.sqrt(((x-250)/650)**2 + ((y-430)/1100)**2)
    a = np.clip(1-r, 0, 1)
    field = np.zeros((H, W, 3), np.uint8)
    field[:, :, 0] = 8 + 11*a + 10*np.exp(-(((x-70)/250)**2+((y-200)/260)**2))
    field[:, :, 1] = 10 + 13*a + 7*np.exp(-(((x-70)/250)**2+((y-200)/260)**2))
    field[:, :, 2] = 22 + 25*a + 21*np.exp(-(((x-420)/290)**2+((y-620)/400)**2))
    return Image.fromarray(field, 'RGB')

BACKGROUND = bg()


def atmosphere(im, t):
    glow = Image.new('RGBA', (W, H))
    g = ImageDraw.Draw(glow, 'RGBA')
    phase = t*0.25
    for px, py, color, radius in [(115+25*math.sin(phase), 340, (105, 85, 245, 100), 130),
                                   (430+30*math.cos(phase), 670, (40, 172, 225, 75), 135)]:
        g.ellipse((px-radius, py-radius, px+radius, py+radius), fill=color)
    im.paste(Image.alpha_composite(im.convert('RGBA'), glow.filter(ImageFilter.GaussianBlur(80))).convert('RGB'))
    d = ImageDraw.Draw(im, 'RGBA')
    for i in range(42):
        x = (i*163 + 31*math.sin(t*.52+i*1.6)+t*(i%3+1)*3) % W
        y = (i*251 + t*(6+i%5*4)) % H
        r = 1 if i%4 else 2
        d.ellipse((x-r,y-r,x+r,y+r), fill=(146,163,255, 32 if i%3 else 75))
    for y in (94, 866):
        d.line((34,y,506,y), fill=(170,190,255,35), width=1)


def avatar(d, xy, size, label, color):
    x,y = xy
    d.ellipse((x,y,x+size,y+size), fill=color, outline='#ffffff38', width=1)
    text(d,(x+size/2,y+size/2-1),label,int(size*.48),'#ffffff',latin=True,anchor='mm')


def phone(im, t, scene):
    d = ImageDraw.Draw(im, 'RGBA')
    local = t-SCENES[scene]
    entry = smooth(local/.7)
    bob = 3*math.sin(t*1.9)
    scale = 0.96 + .04*entry + .015*math.sin(t*.8)
    pw, ph = 340*scale, 583*scale
    x = (W-pw)/2 + (22 if scene==1 else 0)
    y = (345 if scene==0 else 310)+bob + (1-entry)*100
    x,y,pw,ph = map(int,(x,y,pw,ph))
    # Shadows and metallic edge
    pill(d,(x-7,y+11,x+pw+7,y+ph+17),(0,0,0,95),radius=43)
    pill(d,(x-2,y-2,x+pw+2,y+ph+2),(126,138,194,170),radius=38)
    pill(d,(x,y,x+pw,y+ph),(18,21,33,255),radius=36)
    sx, sy, sw, sh = x+6, y+6, pw-12, ph-12
    pill(d,(sx,sy,sx+sw,sy+sh),(246,247,252,255),radius=31)
    # Light SwiftUI-style canvas with sidebar under chat card
    if scene in (1,3):
        drawer_w = int(sw*.77)
        pill(d,(sx,sy,sx+sw,sy+sh),(231,236,250,255),radius=31)
        text(d,(sx+23,sy+37),'BotLoft',21,'#18213a',latin=True)
        text(d,(sx+22,sy+85),'ROOMS' if scene==3 else 'AGENTS',11,'#7e8eaf',latin=True)
        if scene==1:
            for i,(name,col,letter) in enumerate(AGENTS):
                yy=sy+115+i*73
                if i==0: pill(d,(sx+11,yy-8,sx+drawer_w-8,yy+57),(255,255,255,200),radius=15)
                avatar(d,(sx+23,yy),39,letter,col)
                text(d,(sx+70,yy+4),name,13,'#202a43',latin=True)
                text(d,(sx+70,yy+28),'Ready to chat',10,'#8894af',latin=True)
        else:
            avatar(d,(sx+21,sy+126),33,'G',AGENTS[0][1]); avatar(d,(sx+47,sy+126),33,'D',AGENTS[1][1]); avatar(d,(sx+74,sy+126),33,'M',AGENTS[2][1])
            text(d,(sx+21,sy+180),'灵感实验室',18,'#202a43')
            text(d,(sx+21,sy+216),'3 agents · Relay',11,'#7d8bab',latin=True)
            pill(d,(sx+18,sy+271,sx+drawer_w-4,sy+318),(255,255,255,230),radius=14)
            text(d,(sx+36,sy+282),'+  新建 Room',14,'#5868d6')
        # card shifted to right, mimics actual sidebar gesture
        cx = sx+drawer_w-15
        pill(d,(cx,sy+23,sx+sw+44,sy+sh-10),(255,255,255,255),outline=(200,208,235,210),radius=30)
        text(d,(cx+17,sy+61),'BotLoft',17,'#1d2942',latin=True)
        pill(d,(cx+12,sy+112,cx+118,sy+175),(241,244,253,255),radius=14)
        pill(d,(cx+12,sy+198,cx+108,sy+262),(241,244,253,255),radius=14)
    else:
        pill(d,(sx+sw//2-34,sy+7,sx+sw//2+34,sy+24),(16,18,28,255),radius=13)
        d.line((sx+15,sy+65,sx+sw-15,sy+65),fill=(208,214,230,255),width=1)
        text(d,(sx+19,sy+39),'☰',22,'#282f4a')
        room = scene in (4,5,6,7)
        title = '灵感实验室' if room else 'Grok Bot'
        text(d,(sx+53,sy+40),title,17,'#1e2842',latin=not room)
        d.ellipse((sx+sw-31,sy+44,sx+sw-23,sy+52),fill='#10b981')
        if scene==2:
            pill(d,(sx+45,sy+97,sx+sw-16,sy+156),(233,238,252,255),radius=16)
            text(d,(sx+60,sy+110),'如何让创意更有趣？',14,'#253150')
            avatar(d,(sx+21,sy+182),27,'G',AGENTS[0][1])
            pill(d,(sx+54,sy+178,sx+sw-22,sy+281),(255,255,255,255),outline=(226,230,242,255),radius=16)
            text(d,(sx+69,sy+194),'试试把不同视角',13,'#293450')
            text(d,(sx+69,sy+222),'放在同一个房间。',13,'#293450')
            pill(d,(sx+69,sy+248,sx+191,sy+268),(227,233,255,255),radius=10)
            text(d,(sx+80,sy+249),'继续探索  →',10,'#6674dc')
        elif scene in (4,5,6,7):
            avatar(d,(sx+19,sy+79),27,'G',AGENTS[0][1]); avatar(d,(sx+43,sy+79),27,'D',AGENTS[1][1]); avatar(d,(sx+67,sy+79),27,'M',AGENTS[2][1])
            text(d,(sx+110,sy+85),'3 AGENTS  ·  ROOM',9,'#8694b4',latin=True)
            pill(d,(sx+20,sy+126,sx+sw-22,sy+183),(232,236,253,255),radius=15)
            text(d,(sx+35,sy+140),'一起策划一个新点子',13,'#293450')
            msgs=[('Grok Bot','先提出一个方向。',AGENTS[0][1], 'G'),('ChatGPT Dot','我来补充细节。',AGENTS[1][1], 'D'),('Meta Muse','整合成可执行方案。',AGENTS[2][1], 'M')]
            count = min(3,max(1,int((local+1)*1.5)))
            for j,(name,msg,col,letter) in enumerate(msgs[:count]):
                yy=sy+204+j*85
                avatar(d,(sx+20,yy+3),27,letter,col)
                text(d,(sx+56,yy),name,10,'#6d799e',latin=True)
                pill(d,(sx+53,yy+21,sx+sw-20,yy+68),(255,255,255,255),outline=(220,226,239,255),radius=12)
                text(d,(sx+64,yy+31),msg,12,'#303c59')
            text(d,(sx+20,sy+493),'Parallel  ·  Review  ·  Relay',10,'#7382b1',latin=True)
        if scene != 7:
            pill(d,(sx+19,sy+sh-61,sx+sw-19,sy+sh-21),(239,241,248,255),radius=19)
            text(d,(sx+34,sy+sh-51),'发消息…',12,'#a3aec4')
            d.ellipse((sx+sw-52,sy+sh-56,sx+sw-26,sy+sh-30),fill=BLUE)
            text(d,(sx+sw-39,sy+sh-43),'↑',17,'#ffffff',anchor='mm')
        pill(d,(sx+sw//2-35,sy+sh-12,sx+sw//2+35,sy+sh-8),(24,29,46,200),radius=3)
    return x,y,pw,ph


def caption(im, t, scene):
    d=ImageDraw.Draw(im,'RGBA')
    local=t-SCENES[scene]
    fade=smooth(local/.45)
    enter=int(28*(1-fade))
    first,second,tag=CAPTIONS[scene]
    text(d,(36,122+enter),f'{scene+1:02d} / 08    BOTLOFT  •  iOS',11,TEAL,latin=True)
    d.line((36,154+enter,100,154+enter),fill=VIOLET,width=3)
    if scene==0:
        text(d,(34,171+enter),first,46,WHITE)
        text(d,(34,230+enter),'为什么还在',39,WHITE)
        text(d,(34,289+enter),'各聊各的？',39,TEAL)
    else:
        size=35 if scene==6 else 39
        text(d,(34,189+enter),first,size,WHITE,latin=(scene==7))
        text(d,(34,250+enter),second,39,TEAL)
    text(d,(36,864),tag,11,'#b0bcec',latin=True)
    text(d,(504,864),'✦',17,VIOLET,anchor='ra')
    d.line((36,901,504,901),fill=(200,210,255,45),width=1)
    text(d,(36,914),'BOTLOFT   /   YOUR AI WORKSPACE',10,'#7b87ae',latin=True)
    text(d,(502,914),f'{int(t):02d}s',10,'#7b87ae',latin=True,anchor='ra')


def scene_effects(im,t,scene):
    d=ImageDraw.Draw(im,'RGBA')
    local=t-SCENES[scene]
    if scene==0:
        for i in range(4):
            r=55+i*39+10*math.sin(t*2+i)
            d.arc((270-r,680-r,270+r,680+r),30+i*40,250+i*50,fill=(127,123,255,48+i*12),width=2)
    if scene==4:
        pill(d,(32,741,244,801),(52,65,128,245),outline=(143,166,255,180),radius=17)
        text(d,(48,752),'PARALLEL',14,WHITE,latin=True)
        text(d,(48,776),'同步思考',11,TEAL)
    if scene==5:
        names=['REVIEW','RELAY','COMMANDER']
        for i,name in enumerate(names):
            yy=694+i*45
            pill(d,(32,yy,222,yy+38),(45+i*8,56,113,235),outline=(126,139,215,120),radius=13)
            text(d,(47,yy+10),name,11,WHITE,latin=True)
    if scene==6:
        for i,(label,col) in enumerate([('ON-DEVICE',TEAL),('KEYCHAIN',VIOLET)]):
            yy=706+i*47
            pill(d,(34,yy,201,yy+37),(32,43,81,240),outline=(110,143,214,120),radius=13)
            text(d,(49,yy+10),label,11,col,latin=True)
    if scene==7:
        pill(d,(85,748,455,810),(81,91,213,250),outline=(177,187,255,190),radius=22)
        text(d,(270,777),'让想法，真正发生  ↗',17,'#ffffff',anchor='mm')


def frame(t):
    scene=min(7,next(i for i in range(8) if SCENES[i] <= t < SCENES[i+1]))
    im=BACKGROUND.copy()
    atmosphere(im,t)
    phone(im,t,scene)
    scene_effects(im,t,scene)
    caption(im,t,scene)
    # Beat-locked horizontal flash during cuts.
    dt=t-SCENES[scene]
    if scene and dt < .16:
        layer=Image.new('RGBA',(W,H))
        ImageDraw.Draw(layer,'RGBA').rectangle((0,0,W,H),fill=(128,138,255,int(85*(1-dt/.16))))
        im=Image.alpha_composite(im.convert('RGBA'),layer).convert('RGB')
    return im


def cover():
    im=Image.new('RGB',(540,720),'#0c1127')
    d=ImageDraw.Draw(im,'RGBA')
    for i in range(16):
        r=40+i*32
        d.arc((270-r,510-r,270+r,510+r),210,325,fill=(110,103,255,max(12,115-i*7)),width=2)
    # Dedicated 3:4 layout; keep headline clear of the phone.
    text(d,(34,48),'BOTLOFT   /   iOS',14,TEAL,latin=True)
    text(d,(32,101),'一个人的',57,WHITE)
    text(d,(32,181),'AI 团队',65,TEAL)
    text(d,(35,278),'Grok · Dot · Muse · Hark  +  Rooms',15,'#aab5dd',latin=True)
    # Fit a cropped phone with room collaboration beneath the headline.
    p=frame(26.3).crop((108,312,446,860)).resize((300,486),Image.Resampling.LANCZOS)
    im.paste(p,(120,326))
    d=ImageDraw.Draw(im,'RGBA')
    pill(d,(26,629,514,687),(68,78,145,248),outline=(143,165,255,150),radius=19)
    text(d,(270,658),'让 AI 一起思考，一起完成。',23,WHITE,anchor='mm')
    return im.resize((1080,1440),Image.Resampling.LANCZOS)


def synth(path):
    sr=48000
    n=sr*DURATION
    audio=np.zeros(n,dtype=np.float32)
    beat=60/120
    # Original four-chord progression, procedural synthesis only; no recordings or samples.
    chords=[(220.0,261.63,329.63),(174.61,220.0,261.63),(196.0,246.94,293.66),(164.81,196.0,246.94)]
    for bar in range(DURATION//2):
        start=bar*2*sr
        tm=np.arange(2*sr,dtype=np.float32)/sr
        chord=chords[bar%4]
        env=np.minimum(1,tm*9)*np.minimum(1,(2-tm)*3)
        bed=sum(np.sin(2*np.pi*f*tm+.22*np.sin(2*np.pi*.32*tm)) for f in chord)
        audio[start:start+len(tm)]+=(bed/3 * env *.095).astype(np.float32)
        for step in range(8):
            offset=start+int(step*.25*sr)
            length=int(.21*sr)
            tt=np.arange(length,dtype=np.float32)/sr
            note=chord[(step+bar)%3]* (2 if step%3==0 else 1)
            sound=(np.sin(2*np.pi*note*tt)+.20*np.sin(2*np.pi*2*note*tt))*np.exp(-tt*17)*.046
            audio[offset:offset+length]+=sound
    rng=np.random.default_rng(2305)
    for k in range(DURATION*2):
        at=int(k*beat*sr)
        length=int(.27*sr)
        tt=np.arange(length,dtype=np.float32)/sr
        # Pitch-dropping synthesized kick; phase integration avoids discontinuity.
        freq=55+120*np.exp(-tt*35)
        kick=np.sin(2*np.pi*(55*tt+120*(1-np.exp(-35*tt))/35))*np.exp(-tt*19)*.36
        if k%4 in (0,2): audio[at:at+length]+=kick
        if k%4 in (1,3):
            noise=rng.standard_normal(length).astype(np.float32)
            clap=(noise-np.roll(noise,1))*.055*np.exp(-tt*27)
            audio[at:at+length]+=clap
        for h in (0,.25):
            pos=at+int(h*sr); sz=int(.06*sr)
            noise=rng.standard_normal(sz).astype(np.float32)
            audio[pos:pos+sz]+=(noise-np.roll(noise,1))*.019*np.exp(-np.arange(sz)/sr*70)
    for cut in SCENES[1:-1]:
        pos=int(cut*sr); sz=int(.45*sr)
        tt=np.arange(sz,dtype=np.float32)/sr
        sweep=np.sin(2*np.pi*(210*tt+850*tt*tt))*np.exp(-tt*11)*.10
        audio[pos:pos+sz]+=sweep
    fade=np.minimum(1,np.arange(n,dtype=np.float32)/(sr*.24))*np.minimum(1,(n-np.arange(n,dtype=np.float32))/(sr*.7))
    audio*=fade
    audio=np.tanh(audio*1.6)
    audio*=.89/max(1.,float(np.max(np.abs(audio))))
    import wave
    with wave.open(str(path),'wb') as wf:
        wf.setnchannels(1); wf.setsampwidth(2); wf.setframerate(sr)
        wf.writeframes((audio*32767).astype('<i2').tobytes())


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--preview',action='store_true',help='Only render eight representative stills and cover')
    args=parser.parse_args()
    checks=HERE/'checks'; checks.mkdir(exist_ok=True)
    times=[1,5,11,18,25,32,39,45]
    for i,t in enumerate(times):
        frame(t).resize((1080,1920),Image.Resampling.LANCZOS).save(checks/f'{i+1:02d}-{t:02d}s.png')
    cover().save(HERE/'cover.png')
    if args.preview: return
    wav=HERE/'soundtrack.wav'
    synth(wav)
    command=['ffmpeg','-y','-loglevel','error','-f','rawvideo','-pixel_format','rgb24','-video_size',f'{W}x{H}',
             '-framerate',str(FPS),'-i','pipe:0','-i',str(wav),'-filter:v','scale=1080:1920:flags=lanczos,format=yuv420p',
             '-c:v','libx264','-preset','veryfast','-b:v','1250k','-maxrate','1500k','-bufsize','3000k',
             '-r',str(FPS),'-frames:v',str(DURATION*FPS),'-c:a','aac','-b:a','128k',
             '-af','alimiter=limit=0.89','-movflags','+faststart','-shortest',str(HERE/'botloft-promo.mp4')]
    proc=subprocess.Popen(command,stdin=subprocess.PIPE)
    try:
        for i in range(DURATION*FPS):
            proc.stdin.write(frame(i/FPS).tobytes())
            if i%300==0: print(f'frames {i}/{DURATION*FPS}',flush=True)
    except BrokenPipeError as exc:
        raise RuntimeError('ffmpeg exited early') from exc
    finally:
        proc.stdin.close()
    if proc.wait(): raise RuntimeError(f'ffmpeg failed ({proc.returncode})')
    wav.unlink()

if __name__=='__main__':
    main()
