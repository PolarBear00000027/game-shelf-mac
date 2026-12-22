# tiny linker: one i386 COFF object -> Windows DLL that forwards every winmm function to winmm_orig.dll
import struct,sys,re
obj,dfn,out=sys.argv[1:4]; d=open(obj,"rb").read()
mach,ns,_,sy,nsy,oh,_=struct.unpack_from("<HHIIIHH",d,0); assert mach==0x14c
st=sy+nsy*18
def nm(b):
    if b[:4]==b"\0\0\0\0": o=st+struct.unpack_from("<I",b,4)[0]; return d[o:d.index(b"\0",o)].decode()
    return b.rstrip(b"\0").decode()
secs=[]
for i in range(ns):
    n,vs,va,rs,ro,rel,_,nr,_,ch=struct.unpack_from("<8sIIIIIIHHI",d,20+oh+i*40)
    n=n.rstrip(b"\0").decode()
    if n.startswith("/"): o=st+int(n[1:]); n=d[o:d.index(b"\0",o)].decode()
    secs.append(dict(n=n,size=rs,data=(b"\0"*rs if ch&0x80 else d[ro:ro+rs]),rel=[struct.unpack_from("<IIH",d,rel+k*10) for k in range(nr)],ch=ch,skip=bool(ch&0xa00) or n.startswith((".debug",".drectve",".llvm"))))
syms=[]; i=0
while i<nsy:
    b=d[sy+i*18:sy+i*18+18]; v,sn,ty,cl,ax=struct.unpack_from("<IhHBB",b,8); syms.append((nm(b[:8]),v,sn,cl)); syms+= [None]*ax; i+=1+ax
IB=0x6b000000
al=lambda v,a:(v+a-1)//a*a
text=bytearray(); data=bytearray(); TVA=0x1000
for s in secs:
    if s["skip"] or not s["size"]: s["skip"]=True; continue
    t=text if s["ch"]&0x20 else data
    t+=b"\xcc"*(al(len(t),16)-len(t)) if t is text else b"\0"*(al(len(t),16)-len(t)); s["code"]=t is text; s["off"]=len(t); t+=s["data"]
DVA=al(TVA+len(text),0x1000)
user="PeekMessageA GetCursorPos GetKeyState GetAsyncKeyState GetForegroundWindow wsprintfA".split()
need=sorted({x[0] for x in syms if x and x[2]==0 and x[0].startswith("__imp_")})
by={"KERNEL32.dll":[],"USER32.dll":[]}
for x in need:
    f=re.sub(r"@\d+$","",x[len("__imp__"):]); by["USER32.dll" if f in user else "KERNEL32.dll"].append((x,f))
addr={}
def app(b,a=4):
    data.extend(b"\0"*(al(len(data),a)-len(data))); o=len(data); data.extend(b); return DVA+o
desc=[]
for dll,fs in by.items():
    if not fs: continue
    hints=[app(b"\0\0"+f.encode()+b"\0",2) for _,f in fs]; tbl=b"".join(struct.pack("<I",h) for h in hints)+b"\0"*4
    ilt=app(tbl); iat=app(tbl); name=app(dll.encode()+b"\0",1); desc.append(struct.pack("<5I",ilt,0,0,name,iat))
    for k,(x,_) in enumerate(fs): addr[x]=iat+4*k
idir=app(b"".join(desc)+b"\0"*20); isz=20*(len(desc)+1)
# exports: all forwarders
ex=[]; named=[]
for l in open(dfn):
    m=re.match(r"\s+(\S+)\s*=\s*(\S+)(?:\s+@(\d+)\s+NONAME)?\s*$",l)
    if m: ex.append((m[1],m[2],int(m[3]) if m[3] else 0))
taken={o for _,_,o in ex if o}; nxt=1; full=[]
for n,f,o in ex:
    if not o:
        while nxt in taken: nxt+=1
        o=nxt; taken.add(o); named.append((n,o))
    full.append((o,f))
mx=max(taken); named.sort(key=lambda x:x[0].encode())
base=len(data)+ (al(len(data),16)-len(data)); data.extend(b"\0"*(base-len(data))); E=DVA+base
hdr=40; fa=E+hdr; na=fa+4*mx; oa=na+4*len(named); so=oa+2*len(named); blob=bytearray(); pos=lambda: so+len(blob)
fw={}
for o,f in full: fw[o]=pos(); blob+=f.encode()+b"\0"
nr=[]
for n,o in named: nr.append(pos()); blob+=n.encode()+b"\0"
dn=pos(); blob+=b"winmm.dll\0"
data+=struct.pack("<IIHHIIIIIII",0,0,0,0,dn,1,mx,len(named),fa,na,oa)+b"".join(struct.pack("<I",fw.get(o,0)) for o in range(1,mx+1))+b"".join(struct.pack("<I",x) for x in nr)+b"".join(struct.pack("<H",o-1) for _,o in named)+blob
esz=DVA+len(data)-E
fix=[]
def where(i):
    n,v,sn,cl=syms[i]
    if sn>0:
        s=secs[sn-1]; assert not s["skip"],n; return (TVA if s["code"] else DVA)+s["off"]+v
    if n in addr: return addr[n]
    raise SystemExit("undefined: "+n)
for s in secs:
    if s["skip"]: continue
    t,b=(text,TVA) if s["code"] else (data,DVA)
    for va,si,ty in s["rel"]:
        o=s["off"]+va; a=struct.unpack_from("<I",t,o)[0]
        if ty==0: continue
        if ty==6: v=IB+where(si)+a; fix.append(b+o)
        elif ty==7: v=where(si)+a
        elif ty==20: v=where(si)+a-(b+o+4)
        else: raise SystemExit("relocation %d"%ty)
        struct.pack_into("<I",t,o,v&0xffffffff)
entry=[ (TVA+secs[x[2]-1]["off"]+x[1]) for x in syms if x and x[0]=="_DllMain@12"][0]
rel=bytearray(); pages={}
for f in sorted(fix): pages.setdefault(f&~0xfff,[]).append(f&0xfff)
for p,l in pages.items():
    e=[0x3000|x for x in l]; e+= [0] if len(e)&1 else []
    rel+=struct.pack("<II",p,8+2*len(e))+b"".join(struct.pack("<H",x) for x in e)
RVA=al(DVA+len(data),0x1000); end=al(RVA+len(rel),0x1000)
fa_=lambda v:al(v,0x200); raw=0x400; S=[]
for n,b,va,ch in ((b".text",text,TVA,0x60000020),(b".data",data,DVA,0xc0000040),(b".reloc",rel,RVA,0x42000040)):
    S.append((n,b,va,ch,raw)); raw+=fa_(len(b))
dirs=[(E,esz),(idir,isz),(0,0),(0,0),(0,0),(RVA,len(rel))]+[(0,0)]*10
h=bytearray(0x400); h[0:2]=b"MZ"; struct.pack_into("<I",h,0x3c,0x80); h[0x80:0x84]=b"PE\0\0"
struct.pack_into("<HHIIIHH",h,0x84,0x14c,3,0,0,0,0xe0,0x2102)
struct.pack_into("<HBBIIIIIIIIIHHHHHHIIIIHHIIIIII",h,0x98,0x10b,14,0,fa_(len(text)),fa_(len(data)),0,entry,TVA,DVA,IB,0x1000,0x200,6,0,0,0,6,0,0,end,0x400,0,2,0x140,0x100000,0x1000,0x100000,0x1000,0,16)
for i,(a,b) in enumerate(dirs): struct.pack_into("<II",h,0x98+96+8*i,a,b)
for i,(n,b,va,ch,ro) in enumerate(S): struct.pack_into("<8sIIIIIIHHI",h,0x98+0xe0+40*i,n,len(b),va,fa_(len(b)),ro,0,0,0,0,ch)
with open(out,"wb") as f:
    f.write(h)
    for n,b,va,ch,ro in S: f.write(bytes(b)+b"\0"*(fa_(len(b))-len(b)))
print(out,"text",len(text),"data",len(data),"exports",len(ex),"imports",len(need),"entry",hex(entry))
