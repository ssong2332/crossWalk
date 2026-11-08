"""T173 변환 확인: 같은 사진에서 torch(.pt) 확률 vs 앱 형식 onnx 확률, 그리고 기존 앱 모델과 입출력 형식 비교.

실행 (워크트리 루트): PYTHONIOENCODING=utf-8 python train/t173/t173_onnx_check.py [b]
사진: data_prepared_final_<설정>/test 각 클래스 앞 3장(총 18장). 입력은 같은 텐서(PIL BOX 224, ImageNet 정규화).
"""
import hashlib
import os
import sys
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort
import torch
from PIL import Image

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE.parent))
os.environ.setdefault("CROSSED_MODE", "class")
import train_model as TM  # noqa: E402

CFG = sys.argv[1] if len(sys.argv) > 1 else "b"
OUT = HERE / "models" / f"final_{CFG}"
OLD = ROOT / "crosswalk_app" / "assets" / "model" / "crosswalk_model.onnx"
MEAN = np.array([0.485, 0.456, 0.406], np.float32)
STD = np.array([0.229, 0.224, 0.225], np.float32)


def io(path):
    m = onnx.load(str(path), load_external_data=False)
    f = lambda v: (v.name, [d.dim_value for d in v.type.tensor_type.shape.dim])  # noqa: E731
    return [f(v) for v in m.graph.input], [f(v) for v in m.graph.output], m.opset_import[0].version


def main():
    print("기존:", io(OLD))
    print("새  :", io(OUT / "crosswalk_model.onnx"))
    model = TM.build_model()
    model.load_state_dict(torch.load(OUT / "crosswalk_model.pt", map_location="cpu"))
    model.eval()
    sess = ort.InferenceSession(str(OUT / "crosswalk_model.onnx"), providers=["CPUExecutionProvider"])
    test = HERE / f"data_prepared_final_{CFG}" / "test"
    worst = 0.0
    agree = n = 0
    for c in TM.CLASS_DIRS:
        for p in sorted((test / c).iterdir())[:3]:
            im = Image.open(p).convert("RGB").resize((224, 224), Image.BOX)
            x = ((np.asarray(im, np.float32) / 255.0 - MEAN) / STD).transpose(2, 0, 1)[None].astype(np.float32)
            with torch.no_grad():
                pt = torch.softmax(model(torch.from_numpy(x)), 1)[0].numpy()
            ox = sess.run(None, {"input": x})[0][0]
            ox = np.exp(ox - ox.max())
            ox /= ox.sum()
            d = float(np.abs(pt - ox).max())
            worst = max(worst, d)
            agree += int(pt.argmax() == ox.argmax())
            n += 1
            print(f"{c}/{p.name[:40]:40s} pt={np.round(pt, 3)} onnx={np.round(ox, 3)} max|차|={d:.2e}")
    print(f"사진 {n}장: argmax 일치 {agree}/{n}, 확률 최대 |차이| {worst:.2e}")
    print("새 onnx sha256:", hashlib.sha256((OUT / "crosswalk_model.onnx").read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
