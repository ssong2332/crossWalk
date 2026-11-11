#!/usr/bin/env bash
# T188: CV 설정 d 5 fold(각 1스레드, 병렬) + 최종 d(2스레드) 동시 실행. 워크트리 루트에서: bash train/t188/run_all.sh
cd "$(dirname "$0")/../.."
export PYTHONIOENCODING=utf-8
L=train/t188/logs; mkdir -p $L
pids=()
for k in 0 1 2 3 4; do
  OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 T173_CONFIG=d T173_FOLDS=$k python train/t188/t188_cv.py > $L/cv_d_fold$k.txt 2> $L/cv_d_fold$k.err & pids+=($!)
done
T173_THREADS=2 OMP_NUM_THREADS=2 T173_FINAL=d python train/t188/t188_final.py > $L/final_d.txt 2> $L/final_d.err & pids+=($!)
st=""
for p in "${pids[@]}"; do wait $p; st="$st $?"; done
echo "exit:$st $(date)" > $L/run_all.status
