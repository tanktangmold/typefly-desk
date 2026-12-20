#!/usr/bin/env python3
"""Runs the SHIPPING adapter against real Inkscape on a synthetic embedded photo.
Not a microphone, NSOpenPanel, or mouse-gesture test; see docs for those gates.
"""
from base64 import b64encode
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from subprocess import run
import os, shutil, sys
from PIL import Image

ink=shutil.which("inkscape") or "/Applications/Inkscape.app/Contents/MacOS/inkscape"
assert os.access(ink,os.X_OK), "needs an existing Inkscape installation"
res=Path(__file__).resolve().parents[1]/"Resources"/"PhotoEdit"
script=str(res/"edit.sh")
def pixels(path):
    with Image.open(path) as im: return im.convert("RGB")
def edit(args, cwd, ok=True):
    p=run(["/bin/sh",script,*args],cwd=cwd,text=True,capture_output=True,timeout=35)
    assert (p.returncode==0)==ok,(p.returncode,p.stdout,p.stderr)
    return p.stdout.strip()
with TemporaryDirectory(prefix="typefly-ink-e2e-") as td:
    root=Path(td)
    source_photo=root/"photo.png"
    im=Image.new("RGB",(80,60),(205,53,27))
    for x in range(40,80):
        for y in range(60): im.putpixel((x,y),(23,151,227))
    im.save(source_photo)
    digest=sha256(source_photo.read_bytes()).digest()
    W,H=400,300
    svg=(res/"layout.svg.in").read_text().replace("@W@",str(W)).replace("@H@",str(H)).replace("@RASTER@",b64encode(source_photo.read_bytes()).decode())
    source=root/"source.svg"; source.write_text(svg); original=sha256(source.read_bytes()).digest()
    state="60 50 50 original"; states=[]; images=[]
    for n,step in enumerate([None,"Make it smaller.","move it left!","把照片改成黑白。","左に移動","make it bigger","make it warmer","make it cooler","restore original colors"]):
        if step is not None: state=edit(["--next",*state.split(),step],root)
        states.append(state)
        p=root/str(n); p.mkdir()
        box=tuple(map(int,edit(["--render",ink,str(source),str(W),str(H),*state.split()],p).split()))
        art=pixels(p/"preview.png")
        assert art.size==(W,H) and art.getpixel((3,3))==(233,231,227)
        assert (p/"edited.svg").stat().st_size and source.read_text()==svg
        rows={r[0]:[float(i) for i in r[1:]] for l in (p/"bounds.csv").read_text().splitlines() if len(r:=l.split(","))==5}
        assert rows["tf-paper"]==[0,0,W,H] and all(abs(a-b)<1 for a,b in zip(box,rows["tf-photo"]))
        x,y,w,h=box
        sample=art.getpixel((x+w//4,y+h//2))
        print("verified",step or "import",state,box,sample,flush=True)
        images.append((box,sample))
    assert images[0][0]==(80,60,240,180) and images[1][0]==(100,75,200,150)
    assert images[2][0]==(68,75,200,150) and images[2][1]==(205,53,27)
    assert images[3][1][0]==images[3][1][1]==images[3][1][2] and (images[4][0][0],images[5][0][2])==(36,240)
    assert images[6][1][0]>images[5][1][0] and images[7][1][2]>images[6][1][2] and images[8][1]==(205,53,27)
    assert sha256(source_photo.read_bytes()).digest()==digest and sha256(source.read_bytes()).digest()==original
    for s in ["make it bigger and send it", "stop", "save", "../other.svg", "right;export-do", ""]:
        edit(["--next","60","50","50","original",s],root,False)
    for st in [("61","0","50","original"),("0","50","50","mono"),("60","50","1000","original"),("60","50","50","url(file)")]:
        edit(["--next",*st,"left"],root,False)
    assert edit(["--next","20","10","50","warm","left"],root)=="20 10 50 warm"
    assert edit(["--next","20","10","50","warm","larger"],root)=="30 15 50 warm"
    edit(["--render",ink,str(source),str(W),str(H),"60","50","50","original"],root/"0",False)
    assert not any(r.name=="other.svg" for r in root.iterdir())
print("PASS: actual Inkscape image geometry, pixel colors, other layer, originals, bounds and rejected commands.")
