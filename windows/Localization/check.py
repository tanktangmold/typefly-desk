#!/usr/bin/env python3
"""检查界面文字表：python3 check.py
每条 L.T / L.F 的源文 11 种语言都要有译文（Windows 补充表 <语言>.json 或 Mac 版的表），
占位符 {0} {1} 对得上，（中文、日文以外）没有剩下的中文。顺手重新生成 strings.json。不过就退出码 1。"""
import os, re, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_table

src, table, missing = make_table.build()
bad = []
for lang, zhs in missing.items():
    for zh in zhs:
        bad.append((lang, "missing", zh))
ph = lambda s: sorted(set(re.findall(r"(?<!\{)\{(\d+)(?::[^}]*)?\}(?!\})", s)))
for lang, col in table.items():
    for zh, v in col.items():
        if ph(zh) != ph(v):
            bad.append((lang, "placeholders differ", zh, v))
        elif lang not in ("zh-Hant", "ja") and re.search(r"[一-鿿]", v.replace("装浏览器扩展.txt", "").replace("做法.json", "")):
            bad.append((lang, "Chinese left", zh, v))
        elif lang == "zh-Hant" and re.search(r"[这们说对吗没请击设软载]", v):
            bad.append((lang, "Simplified left", zh, v))
        elif lang == "ja" and re.search(r"[这们说对吗没请击]", v):
            bad.append((lang, "Chinese left", zh, v))
subprocess.run([sys.executable, os.path.join(make_table.HERE, "make_table.py")], check=False)
for b in bad[:60]:
    print("FAIL", *b)
print(f"{len(src)} strings × {len(make_table.LANGS)} languages:", "OK" if not bad else f"{len(bad)} problems")
sys.exit(1 if bad else 0)
