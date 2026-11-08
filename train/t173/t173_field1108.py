"""T173 배포 전 확인: 11/08 실기기 앱 원본 프레임(train/frames_1108)에 기존 앱 모델 vs 새 모델.

실행 (워크트리 루트): PYTHONIOENCODING=utf-8 python train/t173/t173_field1108.py
  모델: old = 앱 에셋 crosswalk_model.onnx(배포 중), 그 밖은 train/t173/models/final_<x>/crosswalk_model.onnx
입력 전처리(앱과 근사): 저장 JPEG(센서 방향, crot=0) → BOX 224x224(앱 Interpolation.average 근사) → ImageNet 정규화.
  앱은 YUV 원본을 쓰고 저장본은 JPEG라 확률이 조금 다르다 — 기존 모델 확률과 같은 시각의 기록 cls 확률을 비교해 차이를 같이 적는다.
  앱은 초당 약 6회 판정·5개 평균, 저장 프레임은 약 1초 1장이라 앱 상태 재생이 아니라 '프레임 단위 approach 확률'(문턱 0.55) 비교다.
묶음 (`train/field_1108/report.md`):
  D절 T168 구간(T/M/N/R, `scripts/d_count.py` 판정) — 창 = 구간 시작 1.5초 전 ~ 끝
  C절 진입 44건(그중 영상상 진짜 40건, 놓친 3건 A 15:08:46·15:10:48·15:11:28) — 창 = 진입 15초 전 ~ 진입
  G4 게이트가 낮춘 자전거 횡단도 옆 묶음 B0·B2·B3·B12·B13 — 창 = 묶음 1초 전 ~ 1초 후
"""
import bisect
import hashlib
import json
import os
import sys
from pathlib import Path

import numpy as np
import onnxruntime as ort
from PIL import Image

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
DATA = Path(os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk"))
FIELD = DATA / "train" / "field_1108"
FR = DATA / "train" / "frames_1108"
OUT = HERE / "field_1108"
LOGS = {"A": DATA / "logs" / "log_20261108_150654.jsonl", "B": DATA / "logs" / "crosswalk log 21c5543.txt"}
TAGT = {"A": "g", "B": "h"}
ON = {"front", "left", "right"}
TH = 0.55  # 앱 approach 문턱
MISSED = {"15:08:46", "15:10:48", "15:11:28"}
J = {"g": {2: 'T', 5: 'T', 6: 'T', 7: 'T', 17: 'T', 8: 'M', 3: 'N', 11: 'N', 20: 'N'},
     "h": {1: 'T', 6: 'T', 7: 'T', 8: 'T', 9: 'T', 10: 'T', 11: 'T', 12: 'T', 13: 'T', 19: 'T', 20: 'T',
           21: 'T', 30: 'T', 18: 'M', 22: 'M', 14: 'N', 15: 'N', 16: 'N', 24: 'N', 25: 'N'}}
G4 = [0, 2, 3, 12, 13]
MEAN = np.array([0.485, 0.456, 0.406], np.float32)
STD = np.array([0.229, 0.224, 0.225], np.float32)


def models():
    m = {"old": ROOT / "crosswalk_app" / "assets" / "model" / "crosswalk_model.onnx"}
    for t in sys.argv[1:] or ["b", "a"]:
        p = HERE / "models" / f"final_{t}" / "crosswalk_model.onnx"
        if p.exists():
            m["new_" + t] = p
    return m


def prep(path):
    im = Image.open(path).convert("RGB").resize((224, 224), Image.BOX)
    x = (np.asarray(im, np.float32) / 255.0 - MEAN) / STD
    return x.transpose(2, 0, 1)[None]


def softmax(z):
    z = z - z.max()
    e = np.exp(z)
    return e / e.sum()


def clk(t):
    import datetime as dt
    return dt.datetime.fromtimestamp(t / 1000, dt.timezone(dt.timedelta(hours=9))).strftime("%H:%M:%S.%f")[:-5]


def load_log(tag):
    R = [json.loads(l) for l in open(LOGS[tag], encoding="utf-8")]
    t0 = R[0]["t"] - R[0]["ms"]
    return R, t0


def main():
    M = models()
    sess = {k: ort.InferenceSession(str(p), providers=["CPUExecutionProvider"]) for k, p in M.items()}
    sha = {k: hashlib.sha256(p.read_bytes()).hexdigest()[:12] for k, p in M.items()}
    print("모델:", sha)
    OUT.mkdir(exist_ok=True)
    stats = json.load(open(FIELD / "frames" / "t168_stats_all.json", encoding="utf-8"))
    drops = json.load(open(FIELD / "frames" / "drop_bundles.json", encoding="utf-8"))
    res = {"models": sha, "frames": {}, "sets": {}}
    lines = [f"# T173 11/08 현장 프레임 — 기존 vs 새 분류기 (프레임 단위 approach 확률, 문턱 {TH})", "",
             "모델 sha256 앞 12자: " + ", ".join(f"{k} `{v}`" for k, v in sha.items()), ""]
    keys = list(M)
    diffs = []
    for tag in "AB":
        R, t0 = load_log(tag)
        cls = [(r["ms"], r["probs"]) for r in R if r["ev"] == "cls" and r.get("probs")]
        cms = [c[0] for c in cls]
        frames = []
        for r in R:
            if r["ev"] == "frame" and r.get("file") and (FR / r["file"]).exists():
                assert int(r.get("crot") or 0) == 0
                ms = int(r["file"][2:-4]) - t0  # 파일명 = 촬영 시각(epoch ms)
                x = prep(FR / r["file"])
                p = {k: softmax(s.run(None, {"input": x})[0][0]).tolist() for k, s in sess.items()}
                i = bisect.bisect_left(cms, ms)
                near = min((j for j in (i - 1, i) if 0 <= j < len(cls)), key=lambda j: abs(cms[j] - ms))
                if abs(cms[near] - ms) <= 200:
                    diffs.append(abs(p["old"][1] - cls[near][1][1]))
                frames.append({"file": r["file"], "ms": ms, "p": p})
        frames.sort(key=lambda f: f["ms"])
        res["frames"][tag] = frames
        print(tag, "프레임", len(frames))

        def win(a, b):
            return [f for f in frames if a <= f["ms"] <= b]

        def summ(fs):
            o = {"n": len(fs)}
            for k in keys:
                ap = [f["p"][k][1] for f in fs]
                o[k] = {"mean": float(np.mean(ap)) if ap else None, "max": max(ap) if ap else None,
                        "hit": sum(a >= TH for a in ap)}
            return o

        # D절 구간
        lmap = {i: r for i, r in enumerate(R, 1)}
        for x in stats[TAGT[tag]]:
            j = J[TAGT[tag]].get(x["k"], "R")
            s = lmap[x["L"]]["ms"]
            fs = win(s - 1500, s + x["dur"] * 1000)
            res["sets"].setdefault("D", []).append({"id": f"{TAGT[tag]}{x['k']}", "j": j, "clk": x["clk"],
                                                    "dur": x["dur"], **summ(fs)})
        # 진입
        prev = None
        for r in R:
            if r["ev"] != "state":
                continue
            if r["to"] in ON and prev not in ON and prev != "hold":
                c = clk(t0 + r["ms"])
                fs = win(r["ms"] - 15000, r["ms"])
                res["sets"].setdefault("E", []).append({"id": f"{tag} {c}", "missed": c[:8] in MISSED and tag == "A",
                                                        **summ(fs)})
            prev = r["to"]
        # G4
        if tag == "B":
            for i in G4:
                d = drops["B"][i]
                fs = win(d["ms"][0] - 1000, d["ms"][2] + 1000)
                res["sets"].setdefault("G4", []).append({"id": f"B{i} {d['clk']}", "cw": d["cw"], **summ(fs)})

    res["old_vs_log_absdiff_approach"] = {"n": len(diffs), "median": float(np.median(diffs)),
                                          "p90": float(np.percentile(diffs, 90))}
    json.dump(res, open(OUT / "field1108.json", "w", encoding="utf-8"), ensure_ascii=False)

    # ── 표 ──
    def cell(e, k):
        v = e[k]
        return f"{v['mean']:.2f}/{v['max']:.2f}/{v['hit']}" if v["mean"] is not None else "-"

    allf = res["frames"]["A"] + res["frames"]["B"]
    lines.append(f"- 프레임 {len(allf)}장 (A {len(res['frames']['A'])}, B {len(res['frames']['B'])}). "
                 f"전체에서 approach ≥ {TH}: " + ", ".join(f"{k} {sum(f['p'][k][1] >= TH for f in allf)}" for k in keys))
    d = res["old_vs_log_absdiff_approach"]
    lines.append(f"- 저장 JPEG로 잰 기존 모델 approach 확률 vs 같은 시각(±0.2초) 앱 기록 cls 확률: |차이| 중앙값 {d['median']:.3f}, "
                 f"90% {d['p90']:.3f} (n={d['n']}) — 입력 차이(YUV vs JPEG·시각 어긋남)")
    lines.append("- 칸 = approach 확률 평균/최대/0.55 이상 프레임 수")
    lines.append("")
    for name, title in (("D", "D절 T168 구간 (창: 시작 1.5초 전~끝)"), ("E", "C절 진입 44건 (창: 진입 15초 전~진입)"),
                        ("G4", "G4 자전거 횡단도 옆 게이트 묶음 (창: ±1초)")):
        S = res["sets"][name]
        lines += [f"## {title}", ""]
        if name == "D":
            for j in "TMNR":
                sub = [e for e in S if e["j"] == j]
                lines.append(f"- {j} {len(sub)}구간: 0.55 이상 프레임이 1장이라도 있는 구간 " +
                             ", ".join(f"{k} {sum(e[k]['hit'] > 0 for e in sub)}" for k in keys) +
                             " | 프레임 합 " + ", ".join(f"{k} {sum(e[k]['hit'] for e in sub)}" for k in keys))
            lost = [e["id"] for e in S if e["j"] == "R" and e["old"]["hit"] > 0 and any(
                e[k]["hit"] == 0 for k in keys if k.startswith("new"))]
            lines.append(f"- R(진짜) 구간 중 기존은 잡고 새 모델은 0장: {lost}")
            lines.append("")
        if name == "E":
            for k in keys:
                lines.append(f"- {k}: 15초 창 안에 0.55 이상 프레임이 있는 진입 {sum(e[k]['hit'] > 0 for e in S)}/{len(S)}")
            lines.append("")
        lines.append("| id | 판정 | " + " | ".join(keys) + " |")
        lines.append("|---|---|" + "---|" * len(keys))
        for e in S:
            tagj = e.get("j") or ("놓침" if e.get("missed") else "") or (f"cw {e.get('cw')}" if "cw" in e else "")
            lines.append(f"| {e['id']} | {tagj} n={e['n']} | " + " | ".join(cell(e, k) for k in keys) + " |")
        lines.append("")
    (OUT / "report.md").write_text("\n".join(lines), encoding="utf-8")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
