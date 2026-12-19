#!/usr/bin/env python3
"""生成 Localization/strings.json：Typefly Desk（Windows）界面文字的 11 种语言表（编译进 exe，Loc.cs 读）。
源文是 guide/*.cs 里 L.T("…") / L.F("…") 的简体中文（再加几张给 L.T 查的名字表，见 EXTRA_ARRAYS）。
译文先找 Windows 自己的补充表 Localization/<语言>.json（同 Mac 的格式：中文 → 译文，占位符写 {0}），
再找 Mac 版 Typefly Desk 的 MacIME/Guide/Localization/<语言>.json（%@ / %lld 换成 {0} {1}）。
  python3 make_table.py           生成 strings.json，列出缺的
  python3 make_table.py --missing 只把缺的源文按 JSON 打出来（写补充表用）"""
import itertools, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
GUIDE = os.path.dirname(HERE)
REPO = os.path.dirname(GUIDE)
MAC = os.path.join(REPO, "mac", "Localization")
if not os.path.isdir(MAC):
    MAC = os.path.join(os.path.dirname(REPO), "MacIME", "Guide", "Localization")
LANGS = ["en", "ja", "ko", "zh-Hant", "de", "fr", "es", "pt-BR", "ru", "th", "vi"]
# L.T(某个数组[i])：数组里的字也要译
EXTRA_ARRAYS = ["AutoWaitNames", "PanelLookNames"]

PAT = re.compile(r'L\.[TF]\(\s*"((?:[^"\\]|\\.)*)"')

def sources():
    out = {}
    for f in sorted(os.listdir(GUIDE)):
        if not f.endswith(".cs"):
            continue
        text = open(os.path.join(GUIDE, f), encoding="utf-8").read()
        for m in PAT.finditer(text):
            out.setdefault(json.loads('"' + m.group(1) + '"'), f)
        for name in EXTRA_ARRAYS:
            for m in re.finditer(name + r'\s*=\s*\{([^}]*)\}', text):
                for s in re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(1)):
                    out.setdefault(json.loads('"' + s + '"'), f)
    return out

FMT = re.compile(r"%(\d+\$)?(@|lld|ld|d)")

def to_net(s):
    """%@ %lld %1$@ → {0} {1}"""
    i = itertools.count()
    s = s.replace("{", "{{").replace("}", "}}")
    return FMT.sub(lambda m: "{%d}" % (int(m.group(1)[:-1]) - 1 if m.group(1) else next(i)), s)

def candidates(zh):
    n = len(re.findall(r"\{\d+\}", zh))
    if n == 0:
        yield zh
        return
    if re.search(r"\{[1-9]\}", zh) and "{0}" not in zh:
        return
    for combo in itertools.product(["%@", "%lld"], repeat=n):
        it = iter(combo)
        yield re.sub(r"\{\d+\}", lambda m: next(it), zh)

def load(path):
    try:
        return json.load(open(path, encoding="utf-8"))
    except FileNotFoundError:
        return {}

def build():
    src = sources()
    table, missing = {}, {}
    for lang in LANGS:
        mac = load(os.path.join(MAC, lang + ".json"))
        own = load(os.path.join(HERE, lang + ".json"))
        col = {}
        for zh in src:
            if zh in own and own[zh].strip():
                col[zh] = own[zh]
                continue
            for c in candidates(zh):
                if c in mac and mac[c].strip():
                    col[zh] = to_net(mac[c]) if c != zh else mac[c]
                    break
            else:
                missing.setdefault(lang, []).append(zh)
        table[lang] = dict(sorted(col.items()))
    return src, table, missing

def main():
    src, table, missing = build()
    if "--missing" in sys.argv:
        allm = sorted({z for v in missing.values() for z in v})
        json.dump({z: src[z] for z in allm}, sys.stdout, ensure_ascii=False, indent=1)
        return
    with open(os.path.join(HERE, "strings.json"), "w", encoding="utf-8") as f:
        json.dump(table, f, ensure_ascii=False, separators=(",", ":"))
    print(f"strings.json: {len(src)} 条源文，{len(LANGS)} 种语言", file=sys.stderr)
    for lang, v in missing.items():
        print(f"  {lang} 缺 {len(v)} 条", file=sys.stderr)

if __name__ == "__main__":
    main()
