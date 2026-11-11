"""T173 공용: T170 후보·판정 읽기, 프레임 회전, 그룹(장소·세션) 정의."""
import csv, json, os, sys
from pathlib import Path
from PIL import Image

HERE = Path(__file__).resolve().parent
DATA_ROOT = Path(os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk"))
T170 = DATA_ROOT / "train" / "tactile_neg_t170"

def candidates():
    with open(T170 / "candidates.csv", encoding="utf-8-sig") as f:
        return list(csv.DictReader(f))

def decisions():
    out = {}
    with open(T170 / "review.csv", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            out[(r["folder"], r["file"])] = r["decision"]   # 마지막 줄이 이김
    return out

_rot = None
def rotations(rows):
    global _rot
    if _rot is None:
        _rot = {}
        for logname in sorted({r["log"] for r in rows}):
            p = DATA_ROOT / "logs" / logname
            if not p.exists():
                print("기록 없음:", p, file=sys.stderr); continue
            with open(p, encoding="utf-8") as f:
                for line in f:
                    if '"frame"' not in line: continue
                    try: e = json.loads(line)
                    except ValueError: continue
                    if e.get("ev") == "frame" and e.get("file"):
                        _rot[e["file"]] = int(e.get("rot") or 0)
    return _rot

def frame_path(r):
    return DATA_ROOT / "train" / r["folder"] / r["file"]

def load_frame(r, rot):
    im = Image.open(frame_path(r)).convert("RGB")
    deg = rot.get(r["file"], 0)
    if deg:
        im = im.rotate(-deg, expand=True)
    return im

def group_ids(rows, gap=180):
    """장소·세션 그룹: 같은 기록 안에서 시각순으로 놓고 간격 > gap초면 새 그룹.
    반환 {(folder,file): gid}. gid 예: '1104_e_18:17'(날짜_기록머리_그룹 첫 시각)."""
    def sec(t):
        h, m, s = map(int, t.split(":")); return h * 3600 + m * 60 + s
    by = {}
    for r in rows:
        by.setdefault((r["date"], r["log"]), []).append(r)
    out = {}
    for (d, lg), rs in sorted(by.items()):
        rs.sort(key=lambda r: sec(r["time"]))
        prev, start = None, None
        for r in rs:
            if prev is None or sec(r["time"]) - prev > gap:
                start = r["time"][:5]
            out[(r["folder"], r["file"])] = f"{d.replace('/', '')}_{start}"
            prev = sec(r["time"])
    return out

def crotations(rows):
    """분류기 입력 회전(crot): 세로 장착이면 0 = 센서 방향 원본 그대로."""
    out = {}
    for logname in sorted({r["log"] for r in rows}):
        p = DATA_ROOT / "logs" / logname
        if not p.exists(): continue
        with open(p, encoding="utf-8") as f:
            for line in f:
                if '"frame"' not in line: continue
                try: e = json.loads(line)
                except ValueError: continue
                if e.get("ev") == "frame" and e.get("file"):
                    out[e["file"]] = int(e.get("crot") or 0)
    return out

def approach_use():
    """approach_from_excl.csv에서 use=1인 (folder,file) 집합."""
    out = set()
    with open(HERE / "approach_from_excl.csv", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            if r["use"] == "1":
                fo, fi = r["file"].split("/"); out.add((fo, fi))
    return out
