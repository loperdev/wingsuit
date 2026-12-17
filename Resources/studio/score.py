#!/usr/bin/env python3
"""Music, sounds and voice for a Wingsuit film. score.py plan.json out.wav
Everything is made here from the film's own plan, so there is nothing to license."""
import json,os,sys,wave
import numpy as np
R=48000
plan=json.load(open(sys.argv[1]));here=os.path.dirname(os.path.abspath(sys.argv[1]))
D=plan['end'];B=plan['beat'];BR=4*B;n=int(R*D);rng=np.random.default_rng(4);SC=plan['scenes'];MK=plan['marks']
blank=lambda:np.zeros((n+R*4,2))
mus,fxs,rev,drm,bss,ld=(blank() for _ in range(6))
T=lambda d:np.arange(max(1,int(d*R)))/R
hz=lambda m:440*2**((m-69)/12)
def add(b,x,at,g=1,pan=0,send=0):
    k=int(at*R)
    if k<0:x=x[-k:];k=0
    m=min(len(x),len(b)-k)
    if m<=0:return
    s=np.stack([x[:m]*np.cos((pan+1)*np.pi/4),x[:m]*np.sin((pan+1)*np.pi/4)],1)*1.414*g;b[k:k+m]+=s
    if send:rev[k:k+m]+=s*send
def filt(x,lo=0,hi=24000):
    F=np.fft.rfft(x);f=np.fft.rfftfreq(len(x),1/R);H=1/np.sqrt(1+(f/max(hi,1))**6)
    if lo:H*=1/np.sqrt(1+(lo/np.maximum(f,1))**6)
    return np.fft.irfft(F*H,len(x))
noise=lambda d:rng.standard_normal(max(1,int(d*R)))
# ---- instruments
def pluck(m,d=.9):
    t=T(d);f=hz(m);return sum(np.sin(2*np.pi*f*k*t+k)*np.exp(-t*(4.5+3.2*k))/k**1.25 for k in range(1,8))*np.minimum(1,t/.003)*.5
def pad(ch,d,hi):
    t=T(d);x=np.zeros((len(t),2))
    for m in ch:
        for dt,p in((-.07,-.7),(0,0),(.07,.7)):
            f=hz(m+dt);w=filt(sum(np.sin(2*np.pi*f*k*t+rng.random()*6)/k for k in range(1,9)),120,hi);x[:,0]+=w*(1-p)/2;x[:,1]+=w*(1+p)/2
    return x*(np.minimum(1,t/.35)*np.minimum(1,np.maximum(0,d-t)/.45))[:,None]/len(ch)*.22
def lay(x,at,g,s=.25):
    i=int(max(0,at)*R);o=int(max(0,-at)*R);m=min(len(x)-o,len(mus)-i)
    if m>0:mus[i:i+m]+=x[o:o+m]*g;rev[i:i+m]+=x[o:o+m]*s
def kick():
    t=T(.5);f=47+150*np.exp(-t*48)+38*np.exp(-t*14);x=np.sin(2*np.pi*np.cumsum(f)/R)*np.exp(-t*7.2)*np.minimum(1,t/.0012);return np.tanh(x*1.7)*.8+filt(noise(.5)*np.exp(-t*330),1500,9000)*.20
def soft():t=T(.42);return filt(np.sin(2*np.pi*(48*t+(105/34)*(1-np.exp(-34*t))))*np.exp(-t*8.5)*np.minimum(1,t/.002),0,170)
def clap():
    t=T(.34);e=sum(np.exp(-np.maximum(0,t-o)*(140 if o<.02 else 26))*(t>=o) for o in(0,.010,.021))*(t<.22);return filt(noise(.34)*e,900,7500)*.5+np.sin(2*np.pi*(188*t+3*(1-np.exp(-40*t))))*np.exp(-t*24)*.30+filt(noise(.34)*np.exp(-t*15),1800,9500)*.13
def hat(o=0):d=.26 if o else .05;t=T(d);return filt(noise(d)*np.exp(-t*(13 if o else 90)),7300,15500)
def shk():t=T(.09);return filt(noise(.09)*np.minimum(1,t/.02)*np.exp(-t*45),5200,12000)
def bass(m,d,br):
    t=T(d);f=hz(m);s=sum(np.sin(2*np.pi*f*k*t)/k for k in range(1,14));s=filt(s,0,br)+.25*filt(s,0,br*2.6)*np.exp(-t*16);return np.tanh((s*.75+np.sin(2*np.pi*f*t))*.95)*np.minimum(1,t/.006)*np.minimum(1,(d-t)/.03)
def lead(m,d):
    t=T(d);f=hz(m);p=2*np.pi*np.cumsum(f*(1+.0035*np.sin(2*np.pi*5.2*t)*np.minimum(1,t/.25)))/R;return filt(sum(np.sin(p*k*(1+dt)+k)/k**1.35 for k in range(1,9) for dt in(-.0022,.0024)),200,5200)*np.minimum(1,t/.012)*np.exp(-t*1.5)*np.minimum(1,(d-t)/.08)*.30
def echo(x,at,g,p=0,send=.5):
    add(ld,x,at,g,p,send)
    for i in(1,2,3):add(ld,x,at+i*.75*B,g*.40**i,.75*(-1)**i,send)
KICK,CLAP,HAT,OHAT,SHK,SOFT=kick(),clap(),hat(),hat(1),shk(),soft()
# ---- effects
def whoosh(d,lo,hi,peak=.5):
    t=T(d);x=noise(d);o=np.zeros_like(x);N=24;L=max(1,len(x)//N)
    for i in range(N+1):
        c=lo*(hi/lo)**(1-abs(i/N-peak)/max(peak,1-peak));o+=filt(x,c*.55,c*1.5)*np.maximum(0,1-np.abs(np.arange(len(x))-i*L)/L)
    p=t/d;return o*np.where(p<peak,(p/peak)**2,(np.maximum(0,1-p)/(1-peak))**1.6)
def tap(at,f=1250,g=.3,p=0):t=T(.09);add(fxs,np.sin(2*np.pi*f*t)*np.exp(-t*75)+filt(noise(.09)*np.exp(-t*220),2500,9000)*.7,at,g,p,.25)
def bell(fs,at,g):
    for j,f in enumerate(fs):t=T(1.3);add(fxs,np.sin(2*np.pi*f*t)*np.exp(-t*4.5)+.2*np.sin(4*np.pi*f*t)*np.exp(-t*8),at+j*.085,g,.1,.7)
def pop(f,at,g,p=0):t=T(.14);add(fxs,np.sin(2*np.pi*(f*t+2.2*f*t*t))*np.exp(-t*28),at,g,p,.3)
def key(at,g,lo=1600):t=T(.05);add(fxs,filt(noise(.05)*np.exp(-t*150),lo,6500)+.4*np.sin(2*np.pi*(210+20*rng.integers(4))*t)*np.exp(-t*110),at,g,rng.random()*.6-.3,.1)
def crash(at,g):t=T(2.4);add(drm,filt(noise(2.4)*np.exp(-t*2.3),3200,14000),at,g,-.15,.4);add(drm,filt(noise(2.4)*np.exp(-t*2.6),3600,15000),at,g*.8,.25,.4)
def riser(a,b,g):d=b-a;t=T(d);add(fxs,filt(noise(d),700,9500)*(t/d)**2.2,a,g,-.3,.3);add(fxs,np.sin(2*np.pi*np.cumsum(180*2**(2.2*(t/d)**1.5))/R)*(t/d)**2*.5,a,g*.55,.2,.3)
for m in MK:
    t,k,g,p=m['t'],m['k'],m.get('g'),m.get('p',0)
    if k=='whoosh':add(fxs,whoosh(m.get('d',.6),300,m.get('hi',3600),m.get('pk',.5)),t,g or .16,p,.32)
    elif k=='key':key(t,.11)
    elif k=='tick':f=(1046.5,1174.7,1318.5,1568,1760)[m['i']%5];pop(f*.5,t,.13,.3*(-1)**m['i']);key(t,.06)
    elif k=='tap':tap(t,1250,.34,.15);pop(330,t+.01,.12)
    elif k=='pop':pop(m.get('f',480),t,.20,p)
    elif k=='bell':bell((987.8,1318.5),t,g or .05)
    elif k=='ask':bell((659.3,987.8),t,.07)
    elif k=='deal':add(fxs,whoosh(.28,700,4800,.4),t-.05,.15,(-.3,.3)[m['i']%2],.2);tap(t+.05,800+70*m['i'],.12,.2)
    elif k=='clock':tap(t,2100,.16);tap(t+.11,1600,.14)
    elif k=='gust':add(fxs,whoosh(1.1,240,5600,.3),t,.48,0,.4);x=T(1.1);add(fxs,np.sin(2*np.pi*(38*x+6*(1-np.exp(-9*x))))*np.exp(-x*3.6),t+.05,.42)
# ---- the tune: each scene says how full it should be, and the parts come and go on the beat
CH=[[53,57,60,64],[55,59,62,67],[57,60,64,67],[52,55,59,64]];BS=[41,43,45,40]
HOOK=[[(0,72,1),(1,76,.5),(1.5,79,1),(2.75,76,.75)],[(0,74,1),(1,79,.5),(1.5,83,1.4)],[(0,84,1),(1,83,.5),(1.5,79,1),(2.75,76,.75)],[(0,79,1.4),(1.75,76,.5),(2.5,74,1.2)]]
lv=lambda t:next((s['level'] for s in SC if s['t']-.01<=t<s['t']+s['d']-.01),0)
HIT=next((s['t'] for s in SC if s['level']=='hit'),None);stop=HIT if HIT is not None else D-B
groove=lambda l:isinstance(l,(int,float)) and l>0
bars=int(np.ceil(stop/BR-.01));first=True
for k in range(bars):
    at=k*BR;c=CH[k%4];l=lv(at+.02)
    hi={'tense':620,'stop':420,'calm':1300}.get(l,[700,1500,2000,2600][int(l)] if groove(l) or l==0 else 900)
    lay(pad(c+[c[0]+12]+([c[2]+12] if groove(l) and l>1 else []),min(BR+.4,max(.6,stop-at)),hi),at,{'tense':.62,'stop':.42,'calm':1.0}.get(l,.95))
    for j in range(8):
        u=at+j*B/2;l=lv(u+.01)
        if u>=stop-.05:break
        m=c[[0,2,1,3,2,0,3,1][j]]
        if l=='tense':
            if j%2==0:add(mus,pluck(m,.7),u,.07+.05*min(1,u/4),(-1)**j*.4,.6)
        elif l=='calm':
            if j%2==0:add(mus,pluck(m+12,1.6),u,.13,(-1)**(j//2)*.4,.9)
        elif l!='stop':
            add(mus,pluck(m+(12 if j%2 else 24)),u,.15,(-1)**j*.45,.5)
            if groove(l) and l>1 and j in(1,4,6):add(mus,pluck(c[(j+k)%4]+24,.6),u+B/4,.06,(-1)**j*-.6,.6)
    for b,m,d in HOOK[k%4]:
        l=lv(at+b*B+.01)
        if groove(l) and l>1 and at+b*B<stop-.2:echo(lead(m,d*B+.25),at+b*B,.115 if l==2 else .15,.08)
    for j in range(4):
        u=at+j*B;l=lv(u+.01)
        if u>=stop-.05:break
        if l=='tense':
            add(drm,SOFT,u,.30+.16*min(1,u/4));t=T(.03);add(drm,np.sin(2*np.pi*(2300 if j%2 else 2750)*t)*np.exp(-t*190),u,.10,.2,.15)
            if u>2:add(drm,SHK,u+B/2,.05,-.3)
        elif l=='stop':
            if j in(0,2):add(drm,SOFT,u,.34);add(drm,SOFT,u+.21,.20)
        elif groove(l):
            add(drm,KICK,u,.62)
            if j%2:add(drm,CLAP,u,.36,.04,.30)
            add(drm,OHAT if l>1 else HAT,u+B/2,.15,.22,.05)
            for q in(1,3):add(drm,SHK,u+q*B/4,.11 if l>1 else .06,-.35)
            for b,d in(((0,.42),(.5,.40)) if l<3 else((0,.30),(.5,.22),(.75,.22))):add(bss,bass(BS[k%4]+(12 if l==3 and b==.75 and j%2 else 0),d*B*1.1,[0,420,560,760][int(l)]),u+b*B,.155)
for a,b in zip(SC,SC[1:]):
    x=b['t'];la,l=a['level'],b['level']
    if l=='hit':continue
    if groove(l) and not groove(la):riser(max(0,x-BR*.6),x-.02,.10);crash(x,.13)
    elif groove(l) and groove(la):
        crash(x,.08)
        if l>la:riser(x-BR*.6,x-.02,.07)
        for q in range(4):add(drm,CLAP,x-B+q*B/4,.07+.07*q,-.25+.16*q,.3)
    elif groove(la):add(drm,KICK,x,.5);add(drm,CLAP,x,.26,0,1.1)
L=HIT if HIT is not None else None
if L is not None:
    F=L-BR*.75;riser(F,L-.03,.17);u=F
    while u<L-.05:
        p=(u-F)/(L-F);add(drm,CLAP,u,.04+.22*p**1.5,.5*np.sin(u*40),.2);add(drm,SOFT,u,.12+.2*p);u+=B/2 if p<.35 else B/4 if p<.72 else B/8
    for q,g in((48,.3),(60,.26),(64,.22),(67,.22),(72,.2),(76,.16),(79,.12)):add(mus,pluck(q,2.8),L,g*1.35,(q%5-2)*.2,.9)
    lay(pad([48,55,60,64,67,72,76],max(2,min(6,D-L+.4)),2600),L-.12,1.6,.4)
    add(drm,KICK,L,.72);add(drm,CLAP,L,.30,0,.9);crash(L,.18);t=T(2.2);add(bss,np.sin(2*np.pi*(hz(24)*2*t+9*(1-np.exp(-8*t))))*np.exp(-t*1.7),L,.27);add(bss,bass(36,1.6,700),L,.12)
    for j,q in enumerate((72,76,79,84)):echo(lead(q,1.1),L+j*B/2,.12,.1*(-1)**j)
# the music ducks under every kick
g=np.ones(len(mus));u=0
while u<stop-.05:
    if groove(lv(u+.01)):k=int(u*R);t=T(.34);g[k:k+len(t)]*=1-.50*np.exp(-t*10)
    u+=B
mus=mus*g[:,None]+ld*(1-.5*(1-g))[:,None]+bss*(1-1.2*(1-g))[:,None]+drm
ir=rng.standard_normal((int(1.9*R),2))*np.exp(-np.arange(int(1.9*R))/R*3.4)[:,None]
def wet(x,hp=250):N=len(x)+len(ir);return np.stack([np.fft.irfft(np.fft.rfft(x[:,c],N)*np.fft.rfft(filt(ir[:,c],hp,6000),N),N)[:len(x)] for c in(0,1)],1)*.64/np.sqrt((ir**2).sum()/2)
bed=(mus*.95+fxs+wet(rev))[:n];tt=np.arange(n)/R
# ---- the voice, with the bed pulled down beneath it
vo=np.zeros((n,2));duck=np.ones(n)
for v in plan.get('voice',[]):
    f=v.get('file') and os.path.join(here,v['file'])
    if not f or not os.path.exists(f):print('no recording for:',v.get('text'));continue
    w=wave.open(f);x=np.frombuffer(w.readframes(w.getnframes()),'<i2').astype(float)/32768
    if w.getnchannels()==2:x=x.reshape(-1,2).mean(1)
    if w.getframerate()!=R:x=np.interp(np.arange(int(len(x)*R/w.getframerate()))*w.getframerate()/R,np.arange(len(x)),x)
    x=filt(x,85,15000);a=abs(x)>.02;x=x*.205/np.sqrt((x[a]**2).mean());i=max(0,int(v['t']*R));m=min(len(x),n-i);vo[i:i+m]+=x[:m,None];duck[max(0,i-int(.08*R)):i+m]=.42
vo+=wet(vo,400)*.05;z=int(.12*R);c=np.cumsum(np.r_[np.full(z,1.),duck]);duck=(c[z:]-c[:-z])/z
loud=np.concatenate([bed[int(s['t']*R):int((s['t']+s['d'])*R)] for s in SC if groove(s['level'])] or [bed]);bed*=.19/max(1e-6,np.sqrt((loud**2).mean()))*(1 if any(groove(s['level']) for s in SC) else .6)
x=(bed*duck[:,None]+vo)*np.minimum(1,np.maximum(0,D-tt)/.9)[:,None]
p=np.abs(x).max(1);w=240;pk=np.array([p[i:i+w].max() for i in range(0,n,w)]);G=1.16;gain=np.minimum(1,.87/np.maximum(pk*G,1e-6));gain=np.minimum(gain,np.r_[gain[1:],1])
for i in range(1,len(gain)):gain[i]=min(gain[i],gain[i-1]+.02)
x=np.clip(x*G*np.interp(np.arange(n),np.arange(len(gain))*w+w/2,gain)[:,None],-.89,.89)
o=wave.open(sys.argv[2],'wb');o.setnchannels(2);o.setsampwidth(2);o.setframerate(R);o.writeframes((x*32767).astype('<i2').tobytes());o.close()
print('ok',round(D,2),'s; limiter',round(float(gain.min()),2),'mean',round(float(gain.mean()),3));print([(s['type'],round(float(np.sqrt((x[int(s['t']*R):int((s['t']+s['d'])*R)]**2).mean())),3)) for s in SC])
