"""T173-1: image/1_approach 전수에서 '정면이 아닌 옆 횡단보도만 보이는' 후보 찾기 (규칙 부분).

노면 분할 모델(앱 배포본 crosswalk_surface.onnx, 9클래스, 3=횡단보도)을 사진에 돌려
횡단보도 픽셀이 화면 가운데 세로 1/3 칸에 얼마나 있는지 본다.
입력: EXIF 회전을 적용한 똑바른 사진 → 224x224로 누름 → ImageNet 정규화
(앱: 화면 방향 전체를 224로 누름, average 축소 — 여기는 PIL BILINEAR, 차이 미측정).

판정표 (적용 전에 정함):
| 조건 | 결과 |
|---|---|
| 횡단보도 픽셀 < 전체의 2% | 후보 R1 (모델이 줄무늬를 거의 못 찾음 — 멀거나 없음) |
| 2% 이상 & 횡단보도 픽셀 중 가운데 1/3 칸 비율 < 25% | 후보 R2 (줄무늬가 옆에 몰림) |
| 그 밖 | 규칙 비후보 (눈으로 본 V 표시는 visual_flags.csv에서 따로 더함) |
출력: candidates_rule.csv (209행 전부, 값과 판정)
실행: python train/approach_audit_t173/audit_candidates.py   (워크트리 루트에서)
"""
import csv, os
from pathlib import Path
import numpy as np
import onnxruntime as ort
from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
DATA_ROOT = Path(os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk"))
SRC = DATA_ROOT / "image" / "1_approach"
MODEL = HERE.parent.parent / "crosswalk_app" / "assets" / "model" / "crosswalk_surface.onnx"
MEAN = np.array([0.485, 0.456, 0.406], np.float32); STD = np.array([0.229, 0.224, 0.225], np.float32)

def main():
    sess = ort.InferenceSession(str(MODEL), providers=["CPUExecutionProvider"])
    name = sess.get_inputs()[0].name
    rows = []
    for f in sorted(os.listdir(SRC)):
        if not f.lower().endswith((".jpg", ".jpeg", ".png")): continue
        im = ImageOps.exif_transpose(Image.open(SRC / f)).convert("RGB").resize((224, 224), Image.BILINEAR)
        x = ((np.asarray(im, np.float32) / 255.0 - MEAN) / STD).transpose(2, 0, 1)[None]
        lab = sess.run(None, {name: x})[0][0].argmax(0)
        cw = lab == 3
        tot = cw.mean()
        center = cw[:, 75:149].sum() / max(cw.sum(), 1)
        left = cw[:, :75].sum() / max(cw.sum(), 1); right = cw[:, 149:].sum() / max(cw.sum(), 1)
        bottom6 = (lab[-37:] == 3).mean()
        side = lab[-37:]; walk = np.isin(side, [1, 4, 5]).mean()
        rule = "R1" if tot < 0.02 else ("R2" if center < 0.25 else "")
        rows.append({"file": f, "cw_total": f"{tot:.3f}", "cw_center_share": f"{center:.2f}",
                     "cw_left_share": f"{left:.2f}", "cw_right_share": f"{right:.2f}",
                     "foot_cw": f"{bottom6:.2f}", "foot_walk": f"{walk:.2f}", "rule": rule})
    with open(HERE / "candidates_rule.csv", "w", encoding="utf-8-sig", newline="") as fo:
        w = csv.DictWriter(fo, fieldnames=list(rows[0])); w.writeheader(); w.writerows(rows)
    from collections import Counter
    print(len(rows), Counter(r["rule"] for r in rows))

if __name__ == "__main__":
    main()
