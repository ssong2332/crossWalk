"""T188 최종 학습: T173 t173_final.py 복사 + 설정 d(= b + 11/11 놓친 진입 approach 22장을 train/1_approach에만).
  T173_FINAL=d (기본) 앱에 넣을 후보.  출력 train/t188/models/final_d/ (커밋 안 함)
실행 (워크트리 루트): PYTHONIOENCODING=utf-8 T173_FINAL=d python train/t188/t188_final.py
11/11 프레임도 crot 0(세로 장착, 기록 frame 줄 1,739개 모두 crot 0)이라 원본 파일을 그대로 복사한다.
--- 아래는 T173 원문 설명 ---
T173 최종 학습: 배포 레시피(train_model.py, T103과 같은 80/10/10 분할·하이퍼파라미터·T96 f10 추가 소스)
그대로 + 설정 b면 새 none 25장(review.csv include)을 train/0_none에만 추가.

  T173_FINAL=b  (기본) 새 none 25장 추가 = 앱에 넣을 모델
  T173_FINAL=a  추가 없음 = 같은 스크립트로 T103 재학습(재학습 잡음 확인용, 배포 안 함)

실행 (워크트리 루트): PYTHONIOENCODING=utf-8 T173_FINAL=b python train/t173/t173_final.py
사진은 메인 체크아웃(T173_DATA_ROOT, 기본 C:/vibecoding/crossWalk)의 image/, image_extra/에서 읽는다.
새 none 25장의 crot은 전부 0(세로 장착)이라 회전 없이 원본 파일을 그대로 복사한다(CV와 같은 입력).
출력: train/t173/models/final_<설정>/crosswalk_model.{pt,onnx}, labels.json (앱 에셋은 건드리지 않음)
"""
import hashlib
import json
import os
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA_ROOT = Path(os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk"))
CONFIG = os.environ.get("T173_FINAL", "d")
assert CONFIG in ("a", "b", "d")
EXTRA = ["0_none_aihub", "0_none_surface", "0_none_surface_far", "1_approach_surface",
         "2_front_surface", "3_left_surface", "4_right_surface", "5_crossed_surface"]
os.environ["CROSSED_MODE"] = "class"
os.environ["EXTRA_TRAIN_DIRS"] = ",".join(str(DATA_ROOT / "image_extra" / d) for d in EXTRA)
os.environ["EXTRA_SAMPLE_SHARE"] = "0.10"

sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))
import torch  # noqa: E402
import train_model as TM  # noqa: E402  (import 시 SEED 42 고정 — T103과 같은 순서)
import common  # noqa: E402

OUT = HERE / "models" / f"final_{CONFIG}"
OUT.mkdir(parents=True, exist_ok=True)
TM.DATA_DIR = DATA_ROOT / "image"
TM.PREPARED_DIR = HERE / f"data_prepared_final_{CONFIG}"
TM.MODEL_OUT = OUT / "crosswalk_model.pt"
TM.ONNX_OUT = OUT / "crosswalk_model_dynamo.onnx"
TM.CONFUSION_MATRIX_OUT = OUT / "confusion_matrix.png"

_orig_prepare = TM.prepare_data


def prepare_data():
    _orig_prepare()
    if CONFIG not in ("b", "d"):
        return
    rows = common.candidates()
    dec = common.decisions()
    crot = common.crotations(rows)
    inc = [r for r in rows if dec.get((r["folder"], r["file"])) == "include"]
    assert len(inc) == 25, len(inc)
    assert all(crot.get(r["file"], 0) == 0 for r in inc), "crot != 0 프레임 있음 — 회전 처리 필요"
    dst = Path(TM.PREPARED_DIR) / "train" / "0_none"
    for r in inc:
        shutil.copy(common.frame_path(r), dst / f"t173_{r['folder']}_{r['file']}")
    print(f"[T173] 새 none {len(inc)}장 -> train/0_none (지금 {len(os.listdir(dst))}장)")
    if CONFIG == "d":
        import csv
        rows = [r for r in csv.DictReader(open(HERE / "labels.csv", encoding="utf-8-sig")) if r["use"] == "1"]
        assert len(rows) == 22, len(rows)
        dst = Path(TM.PREPARED_DIR) / "train" / "1_approach"
        for r in rows:
            shutil.copy(DATA_ROOT / "train" / "frame_1111" / r["file"], dst / f"t188_frame_1111_{r['file']}")
        print(f"[T188] 11/11 approach {len(rows)}장 -> train/1_approach (지금 {len(os.listdir(dst))}장)")


TM.prepare_data = prepare_data


def export_app_onnx(model):
    """export_onnx.py와 같은 설정(opset 12, dynamo=False, 입력 input·출력 output)."""
    import onnx
    onnx_out = OUT / "crosswalk_model.onnx"
    model = model.cpu().eval()
    torch.onnx.export(model, torch.randn(1, 3, TM.IMG_SIZE, TM.IMG_SIZE), onnx_out,
                      input_names=["input"], output_names=["output"], opset_version=12, dynamo=False)
    m = onnx.load(str(onnx_out), load_external_data=False)
    dims = [d.dim_value for d in m.graph.output[0].type.tensor_type.shape.dim]
    assert dims == [1, len(TM.LABELS)], dims
    sha = hashlib.sha256(onnx_out.read_bytes()).hexdigest()
    payload = {"labels": TM.LABELS, "class_dirs": TM.CLASS_DIRS, "num_classes": len(TM.LABELS),
               "model_sha256": sha}
    (OUT / "labels.json").write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
                                     encoding="utf-8")
    print(f"ONNX(앱 형식) 저장: {onnx_out} sha256={sha}")


if __name__ == "__main__":
    torch.set_num_threads(int(os.environ.get("T173_THREADS", "2")))
    device = torch.device("cpu")
    print(f"[T173] 설정 {CONFIG}, 출력 {OUT}")
    print("\n[1] 데이터 준비 중...")
    TM.prepare_data()
    print("\n[2] DataLoader 구성 중...")
    train_loader, val_loader, test_loader, class_to_idx = TM.get_loaders()
    print("\n[3] 모델 구성 중...")
    model = TM.build_model().to(device)
    print("\n[4] 학습 시작...")
    model = TM.run_training(model, train_loader, val_loader, device, class_to_idx)
    print("\n[5] 최적 모델 로드 후 평가...")
    model.load_state_dict(torch.load(TM.MODEL_OUT, map_location=device))
    TM.evaluate(model, test_loader, device, class_to_idx)
    print("\n[6] ONNX 변환(앱 형식)...")
    export_app_onnx(model)
    print("\n완료!")
