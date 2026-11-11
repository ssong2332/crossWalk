"""T188: 기준선 b(T173 CV 설정 b fold 모델)로 11/11 프레임 평가 → cv/b/fold{k}_field1111.json.
11/11 프레임은 b의 어떤 fold 학습에도 없으므로, 그룹이 배정된 fold의 모델로 평가(d와 같은 fold 짝).
모델: T173 워크트리 train/t173/models/b/fold{k}.pt (T173_MODELS, 커밋 안 된 파일).
T173 b의 자체 사진 held-out·T170 현장 결과는 T173 cv/b/*.json을 그대로 복사해 쓴다(재실행 안 함).
실행 (워크트리 루트): PYTHONIOENCODING=utf-8 python train/t188/t188_eval_b.py
"""
import json, os, shutil, sys
from pathlib import Path
os.environ["CROSSED_MODE"] = "class"
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent)); sys.path.insert(0, str(HERE))
T173 = Path(os.environ.get("T173_DIR", "C:/vibecoding/crossWalk/.claude/worktrees/t173-classifier-neg-0a84ad/train/t173"))
import groupkfold_cv as G  # noqa: E402
import torch, torch.nn as nn  # noqa: E402
from PIL import Image  # noqa: E402
from torchvision.models import mobilenet_v3_small  # noqa: E402
import t188_field  # noqa: E402

OUT = HERE / "cv" / "b"; OUT.mkdir(parents=True, exist_ok=True)
for k in range(5):
    for nm in (f"fold{k}_probs.json", f"fold{k}_field.json"):
        shutil.copy(T173 / "cv" / "b" / nm, OUT / nm)
items, fold_of = t188_field.items_1111(G.N_FOLDS)
print("11/11 그룹→fold", fold_of, "클래스", G.CLASSES)
for k in range(5):
    m = mobilenet_v3_small(weights=None)
    m.classifier[3] = nn.Linear(m.classifier[3].in_features, len(G.CLASSES))
    m.load_state_dict(torch.load(T173 / "models" / "b" / f"fold{k}.pt", map_location="cpu"))
    mine = [f for f in items if f["fold"] == k]
    recs = t188_field.eval_items(m, mine, "cpu", lambda f: G.EVAL_TF(Image.open(f["path"]).convert("RGB")), G.CLASSES)
    json.dump(recs, open(OUT / f"fold{k}_field1111.json", "w"), ensure_ascii=False)
    print(f"fold {k}: {len(recs)}장")
