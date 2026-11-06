"""T173 결과 집계: cv/<설정>/fold*_probs.json(자체 사진 held-out) + fold*_field.json(현장 프레임).

실행 (워크트리 루트): PYTHONIOENCODING=utf-8 python train/t173/t173_report.py a b c
json은 t173_cv.py가 시스템 기본 인코딩(cp949)으로 써서 같은 기본값으로 읽는다.
판정은 앱·groupkfold_cv.py와 같은 임계값(decide): 최고 클래스가 임계값 미만이면 '무판정'.
주 지표는 근사중복 클러스터당 1장(dupc) — T102/T103과 같은 집계.
야간(추정): 촬영 시각이 06시 전이거나 그 달 서울 일몰+20분 이후. 확인 방법: 시트로 표본 확인.
"""
import json
import statistics as st
import sys
from collections import defaultdict
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
CLASSES = ["none", "approach", "front", "left", "right", "crossed"]
TH = {"front": 0.5, "none": 0.5, "approach": 0.5}
SUNSET = {1: "17:55", 2: "18:25", 3: "18:50", 4: "19:15", 5: "19:40", 6: "20:00", 7: "20:15",
          8: "19:50", 9: "19:10", 10: "18:25", 11: "17:35", 12: "17:30"}  # 서울 근사 일몰+20분


def decide(p):
    lab = max(p, key=p.get)
    return lab if p[lab] >= TH.get(lab, 0.55) else None


def is_night(month, hhmm):
    return hhmm < "06:00" or hhmm >= SUNSET[month]


def load(tag):
    d = HERE / "cv" / tag
    recs, field = [], []
    for k in range(5):
        p = d / f"fold{k}_probs.json"
        if p.exists():
            recs += json.load(open(p))
        q = d / f"fold{k}_field.json"
        if q.exists():
            field += json.load(open(q))
    seen, ded = set(), []
    for r in recs:
        if r["dupc"] not in seen:
            seen.add(r["dupc"])
            ded.append(r)
    for r in ded:
        dt = datetime.fromisoformat(r["dt"])
        r["night"] = is_night(dt.month, dt.strftime("%H:%M"))
    for f in field:
        m = int(f["date"].split("/")[0])
        f["night"] = is_night(m, f["time"][:5])
    return ded, field


def image_metrics(recs):
    out = {"n": len(recs)}
    out["acc_decide"] = sum(decide(r["probs"]) == r["true"] for r in recs) / len(recs)
    out["acc_argmax"] = sum(max(r["probs"], key=r["probs"].get) == r["true"] for r in recs) / len(recs)
    for c in CLASSES:
        sub = [r for r in recs if r["true"] == c]
        pred = [r for r in recs if decide(r["probs"]) == c]
        out[f"{c}_recall"] = (sum(decide(r["probs"]) == c for r in sub), len(sub))
        out[f"{c}_prec"] = (sum(r["true"] == c for r in pred), len(pred))
    out["none_to_approach"] = sum(1 for r in recs if r["true"] == "none" and decide(r["probs"]) == "approach")
    out["approach_to_none"] = sum(1 for r in recs if r["true"] == "approach" and decide(r["probs"]) == "none")
    out["front_to_lr"] = sum(1 for r in recs if r["true"] == "front" and decide(r["probs"]) in ("left", "right"))
    return out


def fmt(t):
    k, n = t
    return f"{k}/{n} ({k / n * 100:.1f}%)" if n else "-"


def main(tags):
    data = {t: load(t) for t in tags}
    lines = []
    P = lines.append
    P("## 자체 사진 CV (근사중복 1장 집계)")
    P("| 지표 | " + " | ".join(tags) + " |")
    P("|---|" + "---|" * len(tags))
    for sub_name, filt in (("전체", lambda r: True), ("주간", lambda r: not r["night"]),
                           ("야간", lambda r: r["night"])):
        ms = {t: image_metrics([r for r in data[t][0] if filt(r)]) for t in tags}
        P(f"| **{sub_name}** 표본 | " + " | ".join(str(ms[t]["n"]) for t in tags) + " |")
        P(f"| {sub_name} 6클래스 정확도(임계값 판정) | " + " | ".join(f"{ms[t]['acc_decide']*100:.1f}%" for t in tags) + " |")
        P(f"| {sub_name} 6클래스 정확도(argmax) | " + " | ".join(f"{ms[t]['acc_argmax']*100:.1f}%" for t in tags) + " |")
        for c in CLASSES:
            P(f"| {sub_name} {c} 재현 | " + " | ".join(fmt(ms[t][f'{c}_recall']) for t in tags) + " |")
        P(f"| {sub_name} approach 정밀도 | " + " | ".join(fmt(ms[t]['approach_prec']) for t in tags) + " |")
        P(f"| {sub_name} none 정밀도 | " + " | ".join(fmt(ms[t]['none_prec']) for t in tags) + " |")
        P(f"| {sub_name} none→approach 오인 | " + " | ".join(str(ms[t]['none_to_approach']) for t in tags) + " |")
        P(f"| {sub_name} approach→none | " + " | ".join(str(ms[t]['approach_to_none']) for t in tags) + " |")
        P(f"| {sub_name} front→좌우 오경보 | " + " | ".join(str(ms[t]['front_to_lr']) for t in tags) + " |")

    # 같은 사진 짝 비교 (기준선 대비)
    base = tags[0]
    bmap = {r["file"]: r for r in data[base][0]}
    for t in tags[1:]:
        gain = loss = 0
        for r in data[t][0]:
            b = bmap.get(r["file"])
            if not b:
                continue
            ok_b = decide(b["probs"]) == b["true"]
            ok_t = decide(r["probs"]) == r["true"]
            gain += (not ok_b) and ok_t
            loss += ok_b and (not ok_t)
        P(f"\n- {base}→{t} 같은 사진 짝: 틀림→맞음 {gain}, 맞음→틀림 {loss}")

    P("\n## 현장 프레임 (각 프레임은 자기 그룹이 빠진 fold 모델 하나로 평가)")

    def ap(f):
        return f["probs"]["approach"]

    def summ(fs):
        if not fs:
            return "-"
        a = [ap(f) for f in fs]
        n_dec = sum(decide(f["probs"]) == "approach" for f in fs)
        return f"평균 {st.mean(a):.2f} · 0.5 이상 {sum(x >= 0.5 for x in a)}/{len(a)} · 판정 approach {n_dec}"

    sets = [
        ("새 none 25장(사용자 포함)", lambda f: f["use"] == "none25"),
        ("제외 86장 전체", lambda f: f["decision"] == "exclude"),
        ("  └ 그중 approach로 쓴 44장", lambda f: f["use"] == "ap44"),
        ("  └ 안 쓴 42장", lambda f: f["decision"] == "exclude" and f["use"] != "ap44"),
        ("모름 79장", lambda f: f["decision"] == "unsure"),
        ("T168 T/M 구간 프레임(S 27장)", lambda f: f["kind"] == "S"),
        ("  └ S 중 사용자 포함(none)", lambda f: f["kind"] == "S" and f["decision"] == "include"),
        ("  └ S 중 사용자 제외(정면 줄무늬)", lambda f: f["kind"] == "S" and f["decision"] == "exclude"),
    ]
    P("| 묶음 | " + " | ".join(tags) + " |")
    P("|---|" + "---|" * len(tags))
    for name, fl in sets:
        P(f"| {name} | " + " | ".join(summ([f for f in data[t][1] if fl(f)]) for t in tags) + " |")

    P("\n### T168 구간별 approach 확률 평균 (구간 = seed)")
    P("| 구간 | 장수 | 사용자 판정 | 앱 기록 avg | " + " | ".join(tags) + " |")
    P("|---|---|---|---|" + "---|" * len(tags))
    seeds = sorted({f["why"] for f in data[base][1] if f["kind"] == "S"})
    for s in seeds:
        fs = {t: [f for f in data[t][1] if f["kind"] == "S" and f["why"] == s] for t in tags}
        decs = ",".join(sorted({f["decision"][:3] for f in fs[base]}))
        app = st.mean(float(f["app_approach_avg"]) for f in fs[base])
        P(f"| {s} | {len(fs[base])} | {decs} | {app:.2f} | " +
          " | ".join(f"{st.mean(ap(f) for f in fs[t]):.2f}" for t in tags) + " |")

    P("\n### 그룹(장소·세션)별 — 새 none 25장·approach 44장의 approach 확률 평균")
    P("| 그룹 | fold | 묶음 | 장수 | 야간 | " + " | ".join(tags) + " |")
    P("|---|---|---|---|---|" + "---|" * len(tags))
    groups = sorted({(f["group"], f["fold"]) for f in data[base][1]})
    for g, k in groups:
        for use in ("none25", "ap44"):
            fs = {t: [f for f in data[t][1] if f["group"] == g and f["use"] == use] for t in tags}
            if not fs[base]:
                continue
            nn = sum(f["night"] for f in fs[base])
            P(f"| {g} | {k} | {use} | {len(fs[base])} | {nn} | " +
              " | ".join(f"{st.mean(ap(f) for f in fs[t]):.2f}" for t in tags) + " |")
    out = HERE / ("report_" + "_".join(tags) + ".md")
    out.write_text("\n".join(lines), encoding="utf-8")
    print("\n".join(lines))
    print(f"\n저장: {out}")


if __name__ == "__main__":
    main(sys.argv[1:] or ["a", "b", "c"])
