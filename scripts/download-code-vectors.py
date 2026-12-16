"""Independent JM2 / JMDL1 fixtures. Run with --check to verify the tracked corpus."""
import base64
import hashlib
import json
from pathlib import Path
import random
import sys

OUTPUT = Path(__file__).resolve().parents[1] / "android/app/src/test/resources/DownloadCodeVectors.json"
MAX = 2**64 - 1
cases = []


def jm(n):
    return f"jmcomic:{n}"


def pica(value):
    return "picacg:" + value


def leb(n):
    assert n >= 0
    length = max(1, (n.bit_length() + 6) // 7)
    return bytes(((n >> (7*i)) & 127) | (128 if i+1 < length else 0) for i in range(length))


def signed(payload):
    data = payload + hashlib.sha256(payload).digest()[:4]
    return "JM2." + base64.urlsafe_b64encode(data).decode().rstrip("=")


def reference(rows):
    numbers = sorted({int(x[8:]) for x in rows if x.startswith("jmcomic:")})
    hexes = sorted({bytes.fromhex(x[7:]) for x in rows if x.startswith("picacg:")})
    assert all(0 < x <= MAX for x in numbers) and all(len(x) == 12 for x in hexes)
    data = leb(len(numbers)) + b"".join(leb(b-a) for a, b in zip([0]+numbers, numbers))
    data += leb(len(hexes))
    for a, b in zip([b""]+hexes, hexes):
        same = next((i for i, pair in enumerate(zip(a, b)) if pair[0] != pair[1]), len(a))
        data += bytes([same]) + b[same:]
    return signed(data), [jm(n) for n in numbers] + [pica(h.hex()) for h in hexes]


def case(name, *, rows=None, code=None, expected=None, **extra):
    item = dict(name=name, success=expected is not None)
    if rows is not None:
        item["input"] = rows
    if code is not None:
        item["code"] = code
    if expected is not None:
        item.update(expected=expected, count=len(expected))
        if rows is None:
            item["canonicalCode"] = reference(expected)[0]
    cases.append(dict(item, **extra))


def share(name, rows, fixed=None):
    code, expected = reference(rows)
    if fixed:
        assert code == fixed
    case(name, rows=rows, code=code, expected=expected)


one = "JM2.AQEAn0Ssag"
a, b = "584a00ff0000000000000001", "584a00ff0000000000000002"
share("minimum", [jm(1)], one)
share("aliases", [jm("0001"), jm("01"), jm(1), jm(1)], one)
share("android-nine", list(map(jm, [123448,234567,345678,456789,567890,678901,789012,890123,901234])),
      "JM2.CbjEB4_kBofkBofkBv3jBqPjBp_cBveVBudWANEKv0s")
share("android-mixed", [jm(MAX), pica(a.upper()), pica(b)], "JM2.Af___________wECAFhKAP8AAAAAAAAAAQsCqdg8nA")
share("prefixes", [pica(x) for x in [b, a.upper(), a, "ff"*12, "00"*12, "80"*12, "7f"*12]])
bounds = [1,127,128,129,16383,16384,16385,2**32-1,2**32,2**63-1,2**63,MAX-1,MAX]
for n in bounds:
    share(f"single-{n}", [jm(n)])
share("unsigned-order", [jm(n) for n in reversed(bounds)])
# A range expands to 1...rangeEnd in both runners, keeping the fixture small.
for k, suffix in [(1000,[jm(1),jm("0001")]), (999,[pica(a),pica(a.upper()),jm("01")])]:
    code, expected = reference(list(map(jm, range(1,k+1))) + suffix)
    case(f"capacity-{k}", rows=suffix, code=code, rangeEnd=k, expected=expected[k:])
    cases[-1]["count"] = 1000
case("too-many", rangeEnd=1000, rows=[jm(1001)])
case("too-many-mixed", rangeEnd=1000, rows=[pica(a)])
case("empty", rows=[])
for i, value in enumerate(["", "0", "000", "+1", "-1", "1.2", "1e3", "１", "١", "1x", " 1", "1\n",
                           str(MAX+1), "0"*20+"1", "1\u0000"]):
    case(f"bad-jm-{i}", rows=[jm(1),jm(value)])
for i, value in enumerate(["0"*23, "0"*25, "g"*24, "０"*24, "0"*23+"+"]):
    case(f"bad-pica-{i}", rows=[pica(value)])
rng = random.Random(20261202)
for index in range(24):
    rows = [jm(rng.randint(1, MAX)) for _ in range(index+1)]
    rows += [pica(f"{rng.getrandbits(96):024X}") for _ in range(index%7)]
    rows += [jm("00001"),jm(1),rows[-1]]
    rng.shuffle(rows)
    share(f"seed-{index}", rows)

for name, value in [
    ("spaces"," J M2.\tAQEA\r\nn0Ssag\n"),("unicode-space","\u00a0JM2.AQE\u3000An0Ssag\u0085"),
    ("partial",one+"="), ("padded",one+"=="), ("unused-bits",one[:-1]+"h"),
    ("long-number", signed(bytes.fromhex("01810000"))), ("long-count",signed(bytes.fromhex("81000100"))),
]:
    case(name, code=value, expected=[jm(1)])
max_code, _ = reference([jm(MAX)])
case("standard-base64", code=max_code.replace("_","/").replace("-","+"), expected=[jm(MAX)])
for i, value in enumerate(["", "JM1."+one[4:], "JM3."+one[4:], "JM2.", "JM2.A", one+"===", one+"="+"a",
                           one[:-1]+"*", one[:-2], one[:-1]+"A", one+"A", one.replace("Q","="),
                           "JM2.====", one+"\u200b", "JMDL2.AA.123", "JMDL1.AA", "JM2.AAAA"]):
    case(f"bad-envelope-{i}", code=value)
for name, payload in {
    "no-records":b"\0\0", "zero-delta":b"\1\0\0", "short":b"\1\x80",
    "unterminated":b"\1"+10*b"\x80"+b"\0", "tenth-high":b"\1"+9*b"\xff"+b"\2\0",
    "addition-wrap":b"\2"+leb(MAX)+b"\1\0", "count-overflow":leb(MAX)+b"\0",
    "count-1001":leb(1001)+b"\1"*1001+b"\0", "combined-1001":leb(1000)+b"\1"*1000+b"\1\0"+bytes(12),
    "extra":b"\1\1\0\0", "first-prefix":b"\0\1\1"+bytes(11), "prefix-12":b"\0\2\0"+bytes(12)+b"\x0c",
    "prefix-255":b"\0\1\xff", "short-pica":b"\0\1\0"+bytes(11),
    "duplicate":b"\0\2\0"+bytes(12)+b"\x0b\0", "backwards":b"\0\2\0"+bytes.fromhex(b)+b"\x0b\1",
}.items():
    case(name, code=signed(payload), payloadHex=payload.hex())

nonce = "00000000-0000-0000-0000-000000000001"
entry = dict(platform="jmcomic", id="1", title="旧标题")
base = dict(version=1, nonce=nonce, comics=[entry])


def legacy(obj):
    data = obj if isinstance(obj, bytes) else json.dumps(obj, ensure_ascii=False, separators=(",",":")).encode()
    return "JMDL1." + base64.b64encode(data).decode() + "." + hashlib.sha256(data).hexdigest()[:32]


def old(name, entries, expected=None, titles=None):
    case(name, code=legacy(dict(base, comics=entries)), expected=expected, titles=titles or [])


old("legacy-alias", [dict(entry,id="01"), entry, dict(entry,id="0001",title="后出现"),
                     dict(entry,platform="picacg",id=a.upper(),title=" \t"),dict(entry,platform="picacg",id=a)],
    [jm(1),pica(a)], ["旧标题","PicACG "+a])
old("legacy-empty-first",[dict(entry,id="01",title=" \r\n"),entry],[jm(1)],["JMComic 1"])
old("legacy-max",[dict(entry,id=str(MAX))],[jm(MAX)],["旧标题"])
old("legacy-overflow",[entry,dict(entry,id=str(MAX+1))])
old("legacy-0",[dict(entry,id="000")])
old("legacy-fake-digit",[dict(entry,id="１")])
old("legacy-pica",[dict(entry,platform="picacg",id="x"*24)])
old("legacy-raw-limit",[entry]*1001)
for i, cluster in enumerate(["字","e\u0301","👩‍💻","🇯🇵"]):
    old(f"title-{i}-300",[dict(entry,title=cluster*300)],[jm(1)],[cluster*300])
    old(f"title-{i}-301",[dict(entry,title=cluster*301)])
old("trim",[dict(entry,title="\u0085\u00a0　Привет e\u0301 🥳\t\r\n")],[jm(1)],["Привет e\u0301 🥳"])
for key, values in {"nonce":[1,None,"1-1-1-1-1",nonce[:-1]+"Z",nonce+" "],
                    "version":[None,"1",True,1.5,2],"comics":[[],{},None,True,[1],["bad"]],
                    "id":[1,True,None,[]],"title":[0,None,{}],"platform":[1,None,"JM","unknown"]}.items():
    for i, value in enumerate(values+["missing"]):
        obj = (base if key in base else entry).copy()
        if value == "missing":
            del obj[key]
        else:
            obj[key] = value
        if key in base:
            case(f"{key}-{i}",code=legacy(obj))
        else:
            old(f"{key}-{i}",[entry,obj])
valid = legacy(base)
case("legacy-checksum", code=valid[:-1])
case("legacy-valid-upper", code=legacy(dict(base, nonce="ABCDEF12-ABCD-4321-ABCD-0000000000AB")),
     expected=[jm(1)], titles=["旧标题"])
for size in range(3):
    title = "𠮷・🥳" + "a"*size
    prefix,body,digest = legacy(dict(base,comics=[dict(entry,title=title)])).split(".")
    url = body.replace("+","-").replace("/","_").rstrip("=")
    case(f"legacy-url-{size}",code=f"{prefix}.{url}.{digest}",expected=[jm(1)],titles=[title])
    if body.endswith("=="):
        case("legacy-partial",code=f"{prefix}.{url}=.{digest}",expected=[jm(1)],titles=[title])
case("legacy-unquoted-title", code=legacy(json.dumps(base).replace(json.dumps(entry["title"]), "falsee").encode()))
case("legacy-utf16",code=legacy(json.dumps(base).encode("utf-16-le")))
old("legacy-duplicate-invalid-title",[entry, dict(entry,id="001",title="x"*301)])
old("legacy-apostrophe",[dict(entry,title="Author's \u200b")],[jm(1)],["Author's \u200b"])
old("legacy-spaces",[dict(entry,title="　\r\n\u00a0")],[jm(1)],["JMComic 1"])
case("control-space",code=one+"\x1c")
case("plus-and-slash",code=reference([jm(183)])[0].replace("_","/").replace("-","+"),expected=[jm(183)])
case("legacy-invalid-utf8",code=legacy(json.dumps(base).encode().replace(b'"title": "',b'"title": "\xff')))
case("legacy-trailing",code=legacy(json.dumps(base).encode()+b"garbage"))
case("legacy-single-quote",code=legacy(json.dumps(base).replace('"',"'").encode()))
case("legacy-surrogate",code=legacy(json.dumps(dict(base,comics=[dict(entry,title="\ud800")])).encode()))
assert len({x["name"] for x in cases}) == len(cases)
content = json.dumps(cases, ensure_ascii=False, indent=2) + "\n"
if sys.argv[1:] == ["--check"]:
    if OUTPUT.read_text(encoding="utf8") != content:
        sys.exit("Protocol vectors differ. Regenerate with scripts/download-code-vectors.py.")
elif len(sys.argv) == 1:
    OUTPUT.parent.mkdir(exist_ok=True, parents=True)
    OUTPUT.write_text(content, encoding="utf8", newline="\n")
else:
    sys.exit("Usage: download-code-vectors.py [--check]")
print(len(cases), "vectors")

