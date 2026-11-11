"""T188 — T173 b(배포 b92d606b 레시피 = 기준선 + 새 none 25장) CV에 11/11 놓친 진입 approach 22장(설정 d)을 더한 CV.
T173 `t173_cv.py`를 복사해 아래만 바꿨다(나머지 순서·난수는 그대로):
  - 설정 d 추가: b의 none25 + 11/11 approach 22장(train/t188/labels.csv use=1)을 '자기 fold가 아닌' 모델 train에.
  - 11/11 프레임(labels.csv 전부, 101장)을 별도 그룹(같은 기록 안 180초 간격)으로 fold에 배정해
    자기 fold 모델로 평가 → fold{k}_field1111.json. T170 현장 프레임의 fold 배정은 T173과 같다(따로 배정).
  - 출력 train/t188/cv/<설정>/, 모델 train/t188/models/<설정>/ (커밋 안 함)
--- 아래는 T173 원문 설명 ---
T173 — 분류기 6클래스 CV: 기준선 vs +새 음성 25장 vs +25 + 현장 approach 44장.

기준선 = T102/T103 c6 레시피 그대로 (`groupkfold_cv.py`, CROSSED_MODE=class,
T96 f10: AI Hub/Surface 학습 전용 1,672장 @10%, 같은 세션 5-fold).
`groupkfold_cv.py`의 함수(load_images/assign_sessions/dup_clusters/split_folds/
load_extra_train)를 그대로 불러 쓰고, run_fold만 이 파일에 옮겨 아래 두 가지를 더했다.
  1) 현장 프레임(T170 후보 190장)을 장소·세션 그룹 단위로 fold에 배정하고,
     설정에 따라 일부(새 none 25 / approach 44)를 '자기 fold가 아닌' 모델의 train에 넣는다.
     자체 사진과 똑같이 클래스 집계·손실가중에 들어간다(학습 전용 추가 소스 아님).
  2) 각 fold 모델로 그 fold에 배정된 현장 프레임 전부를 평가한다(DataLoader를 쓰지 않아
     전역 난수를 쓰지 않는다 — 기준선의 난수 흐름이 groupkfold_cv.py와 같게).
현장 프레임 입력: 앱과 같게 센서 방향 원본(세로 장착 crot=0이면 회전 없음) → Resize 224.
  (앱은 image 패키지 average 축소, 여기는 torchvision Resize — 차이는 미측정)

환경변수
  T173_CONFIG  a | b | c        (a 기준선, b +none25, c +none25 +ap44)
  T173_FOLDS   "0,1,2,3,4"      (기본 전부, 순서대로 한 프로세스에서)
  T173_REPRO   1 이면 T102 이동 전 라벨·로딩 순서로 되돌려 재현 확인(설정 a만)
  T173_DATA_ROOT  image/ image_extra/ train/cache224 logs/ frames 가 있는 메인 체크아웃
실행 (워크트리 루트에서):
  PYTHONIOENCODING=utf-8 T173_CONFIG=a python train/t173/t173_cv.py
"""
import csv
import json
import os
import sys
import time
from pathlib import Path

DATA_ROOT = Path(os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk"))
CONFIG = os.environ.get("T173_CONFIG", "d")
assert CONFIG in ("a", "b", "c", "d"), CONFIG
REPRO = os.environ.get("T173_REPRO") == "1"
FOLDS = [int(x) for x in os.environ.get("T173_FOLDS", "0,1,2,3,4").split(",")]

EXTRA = ["0_none_aihub", "0_none_surface", "0_none_surface_far", "1_approach_surface",
         "2_front_surface", "3_left_surface", "4_right_surface", "5_crossed_surface"]
os.environ["CROSSED_MODE"] = "class"
os.environ["EXTRA_TRAIN_DIRS"] = ",".join(str(DATA_ROOT / "image_extra" / d) for d in EXTRA)
os.environ["EXTRA_SAMPLE_SHARE"] = "0.10"

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))
import build_cache  # noqa: E402
import groupkfold_cv as G  # noqa: E402  (import 시 시드 고정 — 원본과 같음)
import common  # noqa: E402
import t188_field  # noqa: E402

import random  # noqa: E402
import numpy as np  # noqa: E402
import torch  # noqa: E402
import torch.nn as nn  # noqa: E402
import torch.optim as optim  # noqa: E402
from PIL import Image  # noqa: E402
from torch.utils.data import DataLoader, Dataset, WeightedRandomSampler  # noqa: E402
from torchvision.models import MobileNet_V3_Small_Weights, mobilenet_v3_small  # noqa: E402

# 데이터는 메인 체크아웃에서 읽는다(워크트리에는 image/가 없다).
G.DATA_DIR = DATA_ROOT / "image"
build_cache.SRC = DATA_ROOT / "image"
build_cache.DST = DATA_ROOT / "train" / "cache224"

TAG = f"{CONFIG}_repro" if REPRO else CONFIG
OUT = HERE / "cv" / TAG
OUT.mkdir(parents=True, exist_ok=True)
MODEL_DIR = HERE / "models" / TAG   # git 제외(.gitignore)


class DS(Dataset):
    """items: (path, label, kind, is_extra, crot). kind: cache | raw | frame."""

    def __init__(self, items, tf):
        self.items, self.tf = items, tf

    def __len__(self):
        return len(self.items)

    def __getitem__(self, i):
        path, label, kind, _, crot = self.items[i]
        if kind == "cache":
            path = build_cache.cache_path(Path(path))
        im = Image.open(path).convert("RGB")
        if kind == "frame" and crot:
            im = im.rotate(-crot, expand=True)  # 앱 copyRotate(시계방향)과 같은 방향
        return self.tf(im), label


def field_items():
    rows = common.candidates()
    dec = common.decisions()
    gid = common.group_ids(rows)
    crot = common.crotations(rows)
    ap = common.approach_use()
    out = []
    for r in rows:
        k = (r["folder"], r["file"])
        d = dec.get(k)
        use = None
        if d == "include":
            use = "none25"
        elif k in ap:
            use = "ap44"
        out.append({"path": str(common.frame_path(r)), "folder": r["folder"], "file": r["file"],
                    "kind": r["kind"], "why": r["why"], "decision": d or "", "group": gid[k],
                    "use": use, "crot": crot.get(r["file"], 0), "date": r["date"],
                    "time": r["time"], "app_approach_avg": r["approach_avg"],
                    "surf_cw": r["surf_cw"]})
    # 그룹 → fold: 새 none 많은 그룹부터, (none25, ap44, 전체) 부하가 가장 작은 fold로
    groups = {}
    for it in out:
        g = groups.setdefault(it["group"], {"none25": 0, "ap44": 0, "all": 0})
        g["all"] += 1
        if it["use"]:
            g[it["use"]] += 1
    load = [{"none25": 0, "ap44": 0, "all": 0} for _ in range(G.N_FOLDS)]
    fold_of = {}
    for g in sorted(groups, key=lambda g: (-groups[g]["none25"], -groups[g]["ap44"],
                                           -groups[g]["all"], g)):
        # 그룹이 가진 묶음의 부하만 본다(새 none이 없는 그룹이 none 0인 fold로 몰리지 않게)
        gg = groups[g]
        best = min(range(G.N_FOLDS), key=lambda f: (load[f]["none25"] if gg["none25"] else 0,
                                                    load[f]["ap44"] if gg["ap44"] else 0,
                                                    load[f]["all"], f))
        fold_of[g] = best
        for c in load[best]:
            load[best][c] += groups[g][c]
    for it in out:
        it["fold"] = fold_of[it["group"]]
    return out, fold_of, load


def repro_reorder(items):
    """T102 c6 실행 시점(이동 전)의 라벨·로딩 순서로 되돌린다."""
    mv = {}
    with open(DATA_ROOT / "train" / "class_move_t102.csv", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            mv[r["filename"]] = r["from"]
    n = 0
    for r in items:
        if r["file"] in mv:
            src = mv[r["file"]]
            r["src"] = src
            r["cls"] = G.CLASSES[G.CLASS_DIRS.index(src)]
            r["ci"] = G.CLASSES.index(r["cls"])
            n += 1
    items.sort(key=lambda r: (G.CLASS_DIRS.index(r["src"]), r["file"]))
    print(f"[재현] 이동 전 라벨로 되돌림 {n}장", flush=True)


def run_fold(k, items, device, extra, fitems, f1111):
    """groupkfold_cv.run_fold와 같은 순서·같은 난수 사용 + 현장 프레임 추가·평가."""
    test_items = [r for r in items if r["fold"] == k]
    rest_sess = sorted({r["session"] for r in items if r["fold"] != k})
    rnd = random.Random(G.SEED + 100 + k)
    rnd.shuffle(rest_sess)
    n_val_sess = max(1, len(rest_sess) // 8)
    val_sess = set(rest_sess[:n_val_sess])
    train_items = [r for r in items if r["fold"] != k and r["session"] not in val_sess]
    val_items = [r for r in items if r["fold"] != k and r["session"] in val_sess]

    add = []
    if CONFIG in ("b", "c", "d"):
        add += [f for f in fitems if f["use"] == "none25" and f["fold"] != k]
    if CONFIG == "d":
        add += [f for f in f1111 if f["use"] == "ap1111" and f["fold"] != k]
    if CONFIG == "c":
        add += [f for f in fitems if f["use"] == "ap44" and f["fold"] != k]
    add_rows = [{"path": f["path"], "cls": "none" if f["use"] == "none25" else "approach",
                 "frame": True, "crot": f["crot"]} for f in add]
    for r in add_rows:
        r["ci"] = G.CLASSES.index(r["cls"])

    own_items = train_items + add_rows
    train_all = own_items + list(extra)
    tc = G.Counter_cls(own_items)  # EXTRA_SAMPLE_SHARE 설정 → 추가 소스는 집계 제외(원본과 같음)
    for c in G.CLASSES:
        if tc[c] == 0:
            raise RuntimeError(f"fold {k}: train에 '{c}' 0장")
    print(f"[fold {k}] train={len(train_all)} val={len(val_items)} test={len(test_items)} "
          f"현장추가={len(add_rows)} ({sum(r['cls']=='none' for r in add_rows)} none, "
          f"{sum(r['cls']=='approach' for r in add_rows)} approach)", flush=True)
    print(f"[fold {k}] train 클래스별: {dict(tc)}", flush=True)

    def tup(r, extra_flag=False):
        if r.get("frame"):
            return (r["path"], r["ci"], "frame", False, r["crot"])
        if extra_flag:
            return (r["path"], r["ci"], "raw", True, 0)
        return (r["path"], r["ci"], "cache", False, 0)

    train_ds = DS([tup(r) for r in own_items] + [tup(r, True) for r in extra], G.TRAIN_TF)
    # 원본 순서: own(train_items) 다음 extra. 현장 추가는 own 끝에 붙인다(설정 a에서는 0장).
    val_ds = DS([tup(r) for r in val_items], G.EVAL_TF)
    test_ds = DS([tup(r) for r in test_items], G.EVAL_TF)

    own_mass = float(len(G.CLASSES))
    extra_mass = own_mass * G.EXTRA_SAMPLE_SHARE / (1.0 - G.EXTRA_SAMPLE_SHARE)
    n_extra = sum(1 for it in train_ds.items if it[3])
    sw = [extra_mass / n_extra if it[3] else 1.0 / tc[G.CLASSES[it[1]]] for it in train_ds.items]
    sampler = WeightedRandomSampler(sw, num_samples=len(sw), replacement=True)
    train_loader = DataLoader(train_ds, batch_size=G.BATCH_SIZE, sampler=sampler, num_workers=0)
    val_loader = DataLoader(val_ds, batch_size=G.BATCH_SIZE, shuffle=False, num_workers=0)
    test_loader = DataLoader(test_ds, batch_size=G.BATCH_SIZE, shuffle=False, num_workers=0)

    mc = max(tc[c] for c in G.CLASSES)
    class_weights = torch.tensor([mc / tc[c] for c in G.CLASSES], dtype=torch.float).to(device)
    criterion = nn.CrossEntropyLoss(weight=class_weights)
    print(f"[fold {k}] 손실가중 ON: {[round(mc / tc[c], 2) for c in G.CLASSES]}", flush=True)

    model = mobilenet_v3_small(weights=MobileNet_V3_Small_Weights.DEFAULT)
    model.classifier[3] = nn.Linear(model.classifier[3].in_features, len(G.CLASSES))
    model = model.to(device)

    def train_epoch(opt):
        model.train()
        tot, corr, n = 0.0, 0, 0
        for imgs, labels in train_loader:
            imgs, labels = imgs.to(device), labels.to(device)
            opt.zero_grad()
            out = model(imgs)
            loss = criterion(out, labels)
            loss.backward()
            opt.step()
            tot += loss.item() * imgs.size(0)
            corr += (out.argmax(1) == labels).sum().item()
            n += imgs.size(0)
        return tot / n, corr / n

    def eval_acc(loader):
        model.eval()
        corr, n = 0, 0
        with torch.no_grad():
            for imgs, labels in loader:
                imgs, labels = imgs.to(device), labels.to(device)
                corr += (model(imgs).argmax(1) == labels).sum().item()
                n += imgs.size(0)
        return corr / max(n, 1)

    t0 = time.time()
    for p in model.features.parameters():
        p.requires_grad = False
    opt = optim.Adam(filter(lambda p: p.requires_grad, model.parameters()), lr=G.LR_FROZEN)
    for e in range(G.EPOCHS_FROZEN):
        tl, ta = train_epoch(opt)
        print(f"[fold {k}] frozen {e+1:02d}/{G.EPOCHS_FROZEN} loss={tl:.4f} acc={ta:.4f} "
              f"val={eval_acc(val_loader):.4f} ({time.time()-t0:.0f}s)", flush=True)
    for p in model.parameters():
        p.requires_grad = True
    opt = optim.Adam(model.parameters(), lr=G.LR_FINETUNE)
    sched = optim.lr_scheduler.CosineAnnealingLR(opt, T_max=G.EPOCHS_FINETUNE)
    best, best_state = -1.0, None
    for e in range(G.EPOCHS_FINETUNE):
        tl, ta = train_epoch(opt)
        va = eval_acc(val_loader)
        sched.step()
        print(f"[fold {k}] ft     {e+1:02d}/{G.EPOCHS_FINETUNE} loss={tl:.4f} acc={ta:.4f} "
              f"val={va:.4f} ({time.time()-t0:.0f}s)", flush=True)
        if va > best:
            best, best_state = va, {kk: v.detach().cpu().clone() for kk, v in model.state_dict().items()}
    if best_state:
        model.load_state_dict(best_state)
    print(f"[fold {k}] best val_acc={best:.4f}", flush=True)
    MODEL_DIR.mkdir(parents=True, exist_ok=True)
    torch.save(model.state_dict(), MODEL_DIR / f"fold{k}.pt")

    model.eval()
    recs, idx = [], 0
    with torch.no_grad():
        for imgs, _ in test_loader:
            probs = torch.softmax(model(imgs.to(device)), dim=1).cpu().numpy()
            for row in probs:
                r = test_items[idx]
                recs.append({"file": r["file"], "true": r["cls"], "fold": k, "src": r["src"],
                             "session": r["session"], "dupc": r["dupc"],
                             "dt": r["dt"].isoformat(),
                             "probs": {G.CLASSES[j]: float(row[j]) for j in range(len(G.CLASSES))}})
                idx += 1
    json.dump(recs, open(OUT / f"fold{k}_probs.json", "w"), ensure_ascii=False)

    # 현장 프레임 평가 — DataLoader 없이(전역 난수 미사용)
    mine = [f for f in fitems if f["fold"] == k]
    frecs = []
    with torch.no_grad():
        for s in range(0, len(mine), 32):
            chunk = mine[s:s + 32]
            x = torch.stack([DS([(f["path"], 0, "frame", False, f["crot"])], G.EVAL_TF)[0][0]
                             for f in chunk]).to(device)
            probs = torch.softmax(model(x), dim=1).cpu().numpy()
            for f, row in zip(chunk, probs):
                d = {kk: f[kk] for kk in ("folder", "file", "kind", "why", "decision", "group",
                                          "use", "fold", "date", "time", "app_approach_avg",
                                          "surf_cw")}
                d["trained_other_folds"] = bool(f["use"] and (
                    (f["use"] == "none25" and CONFIG in ("b", "c")) or
                    (f["use"] == "ap44" and CONFIG == "c")))
                d["probs"] = {G.CLASSES[j]: float(row[j]) for j in range(len(G.CLASSES))}
                frecs.append(d)
    json.dump(frecs, open(OUT / f"fold{k}_field.json", "w"), ensure_ascii=False)
    r1111 = t188_field.eval_items(model, [f for f in f1111 if f["fold"] == k], device,
                                  lambda f: DS([(f["path"], 0, "frame", False, f["crot"])], G.EVAL_TF)[0][0],
                                  G.CLASSES)
    json.dump(r1111, open(OUT / f"fold{k}_field1111.json", "w"), ensure_ascii=False)
    print(f"[fold {k}] 완료 — held-out {len(recs)}장, 현장 {len(frecs)}장 ({time.time()-t0:.0f}s)",
          flush=True)
    return recs, frecs


def main():
    device = torch.device("cpu")
    print(f"T173 설정={CONFIG} 재현={REPRO} folds={FOLDS} 데이터={DATA_ROOT} "
          f"torch 스레드={torch.get_num_threads()}", flush=True)
    made, kept = build_cache.build(verbose=False)
    print(f"224 캐시: 신규 {made} / 유지 {kept}", flush=True)
    items = G.load_images()
    if REPRO:
        repro_reorder(items)
    n_sess = G.assign_sessions(items)
    n_dupc = G.dup_clusters(items)
    print(f"이미지 {len(items)}장 / 세션 {n_sess}개 / 근사중복 클러스터 {n_dupc}개", flush=True)
    G.split_folds(items, n_sess)
    extra = G.load_extra_train()
    fitems, fold_of, load = field_items()
    f1111, fold1111 = t188_field.items_1111(G.N_FOLDS)
    print(f"11/11 그룹→fold: {json.dumps(fold1111, ensure_ascii=False)}", flush=True)
    print(f"현장 그룹→fold: {json.dumps(fold_of, ensure_ascii=False)}", flush=True)
    print(f"현장 fold 부하: {load}", flush=True)
    json.dump([{"file": r["file"], "fold": r["fold"], "session": r["session"], "cls": r["cls"]}
               for r in items], open(OUT / "folds_image.json", "w"), ensure_ascii=False)
    for k in FOLDS:
        run_fold(k, items, device, extra, fitems, f1111)


if __name__ == "__main__":
    main()
