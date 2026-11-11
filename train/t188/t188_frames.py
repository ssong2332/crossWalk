"""T188 1단계: 11/11 놓친 진입 주변 앱 프레임 목록 + 사람 확인용 시트.

각 진입 시각(state none→위) 기준 -10~+2초 앱 프레임(train/frame_1111, 약 1초 간격)을 모으고,
프레임마다 (1) 앱 기록 approach 확률(프레임 시각 직전 cls probs[1]),
(2) 배포 모델(assets crosswalk_model.onnx, b92d606b) 오프라인 approach 확률을 적는다.
분류기 입력과 같게 원본(crot 0, 회전 없음)을 Resize 224 해서 넣는다. 시트만 사람 보기용으로 90° 세운다.

실행 (워크트리 루트): PYTHONIOENCODING=utf-8 python train/t188/t188_frames.py
출력: train/t188/frames.csv, train/t188/sheets/<id>.jpg  (사진은 외부로 보내지 않음)
"""
import bisect, csv, datetime, json, os, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw
import onnxruntime as ort

HERE = Path(__file__).resolve().parent
DATA_ROOT = Path(os.environ.get("T188_DATA_ROOT", "C:/vibecoding/crossWalk"))
FR = DATA_ROOT / "train" / "frame_1111"
LOG = DATA_ROOT / "logs" / "log_20261111_175418.jsonl"
ONNX = HERE.parents[1] / "crosswalk_app" / "assets" / "model" / "crosswalk_model.onnx"

# (id, 진입 epoch ms, 종류)  종류: miss = 놓친 진입(학습 후보), curb = 18:00:30 연석 오판(평가만),
# pink = 17:54:42 분홍 도로 오진입(보고만)
EVENTS = [
    ("m1756", 1794387373825, "miss"), ("m1758", 1794387532994, "miss"),
    ("m1807a", 1794388034226, "miss"), ("m1807b", 1794388038686, "miss"),
    ("m1816", 1794388563467, "miss"), ("m1817", 1794388634395, "miss"),
    ("m1821", 1794388865738, "miss"),
    ("c1800", 1794387630639, "curb"), ("p1754", 1794387282062, "pink"),
]
WIN = (-10.0, 2.0)

def kst(ms):
    return datetime.datetime.fromtimestamp(ms / 1000).strftime("%H:%M:%S.%f")[:10]

def main():
    files = sorted(int(f[2:-4]) for f in os.listdir(FR) if f.startswith("f_"))
    cls_t, cls_p = [], []
    with open(LOG, encoding="utf-8") as f:
        for line in f:
            if '"ev":"cls"' not in line: continue
            e = json.loads(line)
            if e.get("probs"): cls_t.append(e["t"]); cls_p.append(e["probs"])
    sess = ort.InferenceSession(str(ONNX), providers=["CPUExecutionProvider"])
    mean = np.array([0.485, 0.456, 0.406], np.float32); std = np.array([0.229, 0.224, 0.225], np.float32)
    def infer(path):
        im = Image.open(path).convert("RGB").resize((224, 224), Image.BILINEAR)
        x = ((np.asarray(im, np.float32) / 255 - mean) / std).transpose(2, 0, 1)[None]
        z = sess.run(None, {"input": x})[0][0]; z = np.exp(z - z.max()); return z / z.sum()
    rows = []
    (HERE / "sheets").mkdir(exist_ok=True)
    for eid, t0, kind in EVENTS:
        sel = [ms for ms in files if WIN[0] <= (ms - t0) / 1000 <= WIN[1]]
        tiles = []
        for i, ms in enumerate(sel):
            p = FR / f"f_{ms}.jpg"
            j = bisect.bisect_right(cls_t, ms) - 1
            app_ap = cls_p[j][1] if j >= 0 else None
            pr = infer(p)
            rows.append({"id": eid, "kind": kind, "idx": i, "file": p.name, "entry": kst(t0),
                         "dt": round((ms - t0) / 1000, 2), "time": kst(ms),
                         "app_approach": app_ap, "b92_approach": round(float(pr[1]), 4),
                         "b92_best": ["none", "approach", "front", "left", "right", "crossed"][int(pr.argmax())]})
            im = Image.open(p).convert("RGB").rotate(-90, expand=True).resize((200, 300))
            d = ImageDraw.Draw(im)
            d.rectangle((0, 0, 200, 34), fill=(0, 0, 0))
            d.text((3, 2), f"#{i} {(ms - t0) / 1000:+.1f}s", fill=(255, 255, 0))
            d.text((3, 17), f"app {app_ap if app_ap is not None else '-'}  b92 {pr[1]:.2f}", fill=(0, 255, 255))
            tiles.append(im)
        cols = 7; nr = (len(tiles) + cols - 1) // cols
        sheet = Image.new("RGB", (cols * 200, nr * 300 + 20))
        ImageDraw.Draw(sheet).text((3, 3), f"{eid} entry {kst(t0)} ({kind})", fill=(255, 255, 255))
        for i, im in enumerate(tiles):
            sheet.paste(im, ((i % cols) * 200, 20 + (i // cols) * 300))
        sheet.save(HERE / "sheets" / f"{eid}.jpg", quality=85)
        print(eid, kst(t0), kind, len(sel), "장")
    with open(HERE / "frames.csv", "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys())); w.writeheader(); w.writerows(rows)

if __name__ == "__main__":
    main()
