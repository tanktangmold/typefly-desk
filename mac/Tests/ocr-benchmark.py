import json, math, pathlib, re, statistics, sys, time, unicodedata, urllib.request
p = pathlib.Path(sys.argv[1])
truth = {case["file"]:case for case in json.loads((p/"truth.json").read_text())}
paths = sorted(p.glob("case-*.png"))
def chrome():
    result=[]
    for k in range(5):
        for i in range(len(paths)):
            f=paths[(k+i)%len(paths)]
            t=time.perf_counter()
            raw=f.read_bytes()
            body=(f'--desk-bench-boundary\r\nContent-Disposition: form-data; name="file"; filename="{f.name}"\r\n'
                  'Content-Type: image/png\r\n\r\n').encode()+raw+b'\r\n--desk-bench-boundary--\r\n'
            req=urllib.request.Request("http://127.0.0.1:8000/api/ocr",data=body,headers={"Content-Type":"multipart/form-data; boundary=desk-bench-boundary"})
            with urllib.request.urlopen(req,timeout=20) as r:
                j=json.load(r)
            lines=[]
            for page in j["result"]["pages"]:
                w0=1280 if int(f.stem.split("-")[-1])%3==0 else 1600
                sx=w0/(page.get("width") or w0)
                sy=960/(page.get("height") or 960)
                for block in page["blocks"] or []:
                    for line in block["lines"] or []:
                        if b:=line.get("bounding_box"):
                            lines.append(dict(text=line["text"],x=b["x"]*sx,y=b["y"]*sy,w=b["width"]*sx,h=b["height"]*sy))
            result.append(dict(file=f.name,ms=(time.perf_counter()-t)*1000,engine_ms=j["duration_seconds"]*1000,lines=lines))
    (p/"tank.json").write_text(json.dumps(dict(engine="Tank-OCR / Screen AI",cold_ms=result[0]["ms"],samples=result),ensure_ascii=False))
def norm(s):
    return re.sub(r"\s+","",unicodedata.normalize("NFKC",s).casefold())
def dist(a,b):
    return math.hypot(a["x"]+a["w"]/2-b["x"]-b["w"]/2,a["y"]+a["h"]/2-b["y"]-b["h"]/2)
def percentile(xs, f):
    return sorted(xs)[max(0, math.ceil(f*len(xs))-1)] if xs else None
def summary(j):
    bylang={}
    for row in j["samples"]:
        case=truth[row["file"]]
        a=bylang.setdefault(case["locale"],dict(total=0,exact=0,within12px=0,offset=[]))
        for target in case["targets"]:
            a["total"]+=1
            hits=[line for line in row["lines"] if norm(line["text"])==norm(target["text"])]
            if hits:
                off=min(dist(target,line) for line in hits)
                a["exact"]+=1
                a["within12px"]+=off<=12
                a["offset"].append(off)
    for a in bylang.values():
        offs=a.pop("offset")
        a["center_p95_px"]=percentile(offs,.95)
    warm=[x["ms"] for x in j["samples"][1:]]
    return dict(engine=j["engine"],cold_ms=j["cold_ms"],warm_p50_ms=statistics.median(warm),warm_p95_ms=percentile(warm,.95),
                languages=j["samples"][0].get("languages"),revision=j["samples"][0].get("revision"),per_locale=bylang)
if sys.argv[2]=="tank":
    try: chrome()
    except Exception as e: (p/"tank-status.txt").write_text(f"Benchmark did not complete: {e}\n")
else:
    result=[summary(json.loads((p/f).read_text())) for f in ("vision-accurate.json","vision-fast.json","vision-accurate-ja.json","tank.json") if (p/f).exists()]
    data=dict(measurements=result)
    if (p/"tank-status.txt").exists(): data["tank_status"]=(p/"tank-status.txt").read_text().strip()
    print(json.dumps(data,ensure_ascii=False,indent=2))
    (p/"summary.json").write_text(json.dumps(data,ensure_ascii=False,indent=2))
