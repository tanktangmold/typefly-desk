#!/usr/bin/env python3
"""检查一种语言的翻译：python3 check.py ja  —— 键和 en.json 一样、占位符对得上、没有空的、（中文以外）没有剩下的中文。"""
import json, re, sys, os
here = os.path.dirname(os.path.abspath(__file__))
lang = sys.argv[1]
en = json.load(open(os.path.join(here, "en.json"), encoding="utf-8"))
try:
    d = json.load(open(os.path.join(here, lang + ".json"), encoding="utf-8"))
except Exception as e:
    print("FAIL cannot read:", e); sys.exit(1)
ph = lambda s: sorted(re.sub(r"\d+\$", "", m) for m in re.findall(r"%(?:\d+\$)?(?:@|lld|ld|d)", s))
bad = []
for k in en:
    if k not in d: bad.append(("missing", k)); continue
    v = d[k]
    if not isinstance(v, str) or not v.strip(): bad.append(("empty", k)); continue
    if ph(k) != ph(v): bad.append(("placeholders differ", k, v)); continue
    pos = re.findall(r"%\d+\$", v); allp = re.findall(r"%(?:\d+\$)?(?:@|lld|ld|d)", v)
    if pos and len(pos) != len(allp): bad.append(("mix of %1$@ and %@", k, v)); continue
    if k.count("%%") != v.count("%%"): bad.append(("%% differs", k, v)); continue
    if k.endswith("…") != (v.endswith("…") or v.endswith("...")) and len(k) < 30: bad.append(("… at the end differs", k, v)); continue
    v = v.replace("做法.json", "")
    if not lang.startswith("zh") and lang != "ja" and re.search(r"[一-鿿]", v): bad.append(("Chinese left", k, v)); continue
    if lang == "ja" and re.search(r"[这们说对吗没请击]", v): bad.append(("Chinese left", k, v)); continue
    if lang == "zh-Hant" and re.search(r"[这们说对吗没请击设软载]", v): bad.append(("Simplified left", k, v)); continue
for k in d:
    if k not in en: bad.append(("extra key", k))
for b in bad[:40]: print("FAIL", *b)
print(lang, "OK" if not bad else f"{len(bad)} problems", len(d), "of", len(en))
sys.exit(1 if bad else 0)
