"""T188: 11/11 프레임(labels.csv) 그룹·fold 배정과 평가 공용 함수.

그룹: T173 common.group_ids와 같은 규칙 — 같은 기록 안에서 시각순, 간격 > 180초면 새 그룹.
  (같은 횡단·가까운 장소의 프레임이 학습/평가에 섞이지 않게. 18:07 두 진입, 18:16·18:17 두 진입은 한 그룹)
fold: approach 사용 장수 많은 그룹부터 (ap 부하, 전체 부하)가 가장 작은 fold로. T170 배정과 독립.
"""
import csv, os
from pathlib import Path
import torch

HERE = Path(__file__).resolve().parent
DATA_ROOT = Path(os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk"))
FR = DATA_ROOT / "train" / "frame_1111"
GAP = 180.0


def items_1111(n_folds):
    rows = list(csv.DictReader(open(HERE / "labels.csv", encoding="utf-8-sig")))
    for r in rows:
        r["ms"] = int(r["file"][2:-4])
    rows.sort(key=lambda r: r["ms"])
    prev, gid = None, None
    for r in rows:
        if prev is None or (r["ms"] - prev) / 1000 > GAP:
            gid = "1111_" + r["time"][:5]
        r["group"] = gid
        prev = r["ms"]
    groups = {}
    for r in rows:
        g = groups.setdefault(r["group"], {"ap": 0, "all": 0})
        g["all"] += 1
        g["ap"] += r["use"] == "1"
    load = [{"ap": 0, "all": 0} for _ in range(n_folds)]
    fold_of = {}
    for g in sorted(groups, key=lambda g: (-groups[g]["ap"], -groups[g]["all"], g)):
        best = min(range(n_folds), key=lambda f: (load[f]["ap"], load[f]["all"], f))
        fold_of[g] = best
        for c in ("ap", "all"):
            load[best][c] += groups[g][c]
    out = []
    for r in rows:
        out.append({"path": str(FR / r["file"]), "file": r["file"], "id": r["id"], "kind": r["kind"],
                    "idx": int(r["idx"]), "dt": float(r["dt"]), "time": r["time"],
                    "group": r["group"], "fold": fold_of[r["group"]], "crot": 0,
                    "use": "ap1111" if r["use"] == "1" else None, "reason": r["reason"]})
    return out, fold_of


def eval_items(model, items, device, load_tensor, classes):
    model.eval()
    recs = []
    with torch.no_grad():
        for s in range(0, len(items), 32):
            chunk = items[s:s + 32]
            x = torch.stack([load_tensor(f) for f in chunk]).to(device)
            probs = torch.softmax(model(x), dim=1).cpu().numpy()
            for f, row in zip(chunk, probs):
                d = {k: f[k] for k in ("file", "id", "kind", "idx", "dt", "time", "group", "fold", "use")}
                d["probs"] = {classes[j]: float(row[j]) for j in range(len(classes))}
                recs.append(d)
    return recs
