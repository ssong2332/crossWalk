"""T173: image/1_approach 사진을 한 장씩 보고 '정면에 건널 횡단보도가 있는가'를 고르는 도구.

사용자 확정 기준(2026-11-06): '횡단보도 앞(approach)'은 카메라가 향한 방향(걸어갈 방향)
정면에 건널 횡단보도가 있을 때만이다. 옆·비스듬히 지나가는 다른 횡단보도의 줄무늬는
approach 근거가 아니다.

  1 또는 Y  유지  = 정면에 건널 횡단보도가 있다 (approach 맞음)
  2 또는 N  빼기  = 정면에 건널 횡단보도가 없다. 옆·비스듬한 줄무늬만, 또는 줄무늬 없음
                    (이 도구는 기록만 한다 — 라벨·폴더는 바꾸지 않는다)
  3 또는 U  모름  = 가려지거나 흐려 판단할 수 없다
  ← / Backspace  이전 장     →  다음 장(고르지 않고 넘김)     Esc  종료

후보: candidates.csv (209장 전부, candidate=1이 규칙·눈으로 고른 63장)
결과: review.csv 에 한 장 고를 때마다 즉시 저장. 다시 실행하면 안 고른 첫 장부터 이어서 연다.
      같은 장을 다시 고르면 마지막 줄이 이긴다.

실행 (저장소 루트에서; 사진은 메인 체크아웃 C:/vibecoding/crossWalk/image/1_approach):
    python train/approach_audit_t173/review_t173.py            (후보 63장만)
    python train/approach_audit_t173/review_t173.py --all      (209장 전부, 후보 먼저)
    python train/approach_audit_t173/review_t173.py --start 10 (11번째 장부터)
"""
import argparse
import csv
import datetime
import os
import tkinter as tk

from PIL import Image, ImageOps, ImageTk

HERE = os.path.dirname(os.path.abspath(__file__))
DATA_ROOT = os.environ.get("T173_DATA_ROOT", "C:/vibecoding/crossWalk")
SRC = os.path.join(DATA_ROOT, "image", "1_approach")
CAND_CSV = os.path.join(HERE, "candidates.csv")
OUT_CSV = os.path.join(HERE, "review.csv")
OUT_FIELDS = ["file", "no", "candidate", "decision", "at"]

DECISIONS = {"1": "keep", "y": "keep", "2": "drop", "n": "drop", "3": "unsure", "u": "unsure"}
LABEL_KO = {"keep": "유지(정면 있음)", "drop": "빼기(정면 없음)", "unsure": "모름", None: "-"}


def load_candidates(show_all):
    with open(CAND_CSV, encoding="utf-8-sig") as f:
        rows = list(csv.DictReader(f))
    cand = [r for r in rows if r["candidate"] == "1"]
    if not show_all:
        return cand
    return cand + [r for r in rows if r["candidate"] != "1"]


def load_decisions():
    out = {}
    if not os.path.exists(OUT_CSV):
        return out
    with open(OUT_CSV, encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            out[r["file"]] = r["decision"]
    return out


def append_decision(row, decision):
    new = not os.path.exists(OUT_CSV)
    with open(OUT_CSV, "a", encoding="utf-8-sig" if new else "utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=OUT_FIELDS)
        if new:
            w.writeheader()
        w.writerow({"file": row["file"], "no": row["no"], "candidate": row["candidate"],
                    "decision": decision,
                    "at": datetime.datetime.now().isoformat(timespec="seconds")})


class Reviewer:
    def __init__(self, root, rows, start):
        self.root, self.rows = root, rows
        self.decisions = load_decisions()
        self.i = start if start is not None else self._first_undecided()
        self.photo = None
        root.title("T173 approach 사진 점검 — 정면에 건널 횡단보도가 있는가")
        root.configure(bg="#202020")
        self.head = tk.Label(root, font=("Malgun Gothic", 14, "bold"), fg="white", bg="#202020")
        self.head.pack(pady=(8, 2))
        self.img = tk.Label(root, bg="#202020")
        self.img.pack()
        self.info = tk.Label(root, font=("Malgun Gothic", 11), fg="#d0d0d0", bg="#202020",
                             justify="left")
        self.info.pack(pady=4)
        tk.Label(root, font=("Malgun Gothic", 12), fg="#ffd060", bg="#202020",
                 text="1/Y 유지 (정면에 건널 횡단보도 있음)   "
                      "2/N 빼기 (정면 없음 — 옆·비스듬 줄무늬만)   "
                      "3/U 모름   ←/Backspace 이전   → 넘김   Esc 종료").pack(pady=(0, 8))
        root.bind("<Key>", self.on_key)
        self.show()

    def _first_undecided(self):
        for k, r in enumerate(self.rows):
            if r["file"] not in self.decisions:
                return k
        return len(self.rows)

    def counts(self):
        c = {"keep": 0, "drop": 0, "unsure": 0}
        for r in self.rows:
            d = self.decisions.get(r["file"])
            if d in c:
                c[d] += 1
        return c

    def show(self):
        c = self.counts()
        done = sum(c.values())
        if self.i >= len(self.rows):
            self.img.configure(image="", text="")
            self.head.configure(text=f"끝 — {done}/{len(self.rows)}장 골랐습니다. 유지 {c['keep']} · "
                                     f"빼기 {c['drop']} · 모름 {c['unsure']}")
            self.info.configure(text=f"결과: {OUT_CSV}\n← 로 돌아가 고칠 수 있습니다. Esc로 종료.")
            return
        r = self.rows[self.i]
        im = Image.open(os.path.join(SRC, r["file"]))
        im.draft("RGB", (1200, 1200))  # 12MP JPEG를 빠르게 줄여 읽기
        im = ImageOps.exif_transpose(im).convert("RGB")
        max_h = self.root.winfo_screenheight() - 260
        scale = min(max_h / im.height, 900 / im.width, 1.5)
        im = im.resize((int(im.width * scale), int(im.height * scale)), Image.BILINEAR)
        self.photo = ImageTk.PhotoImage(im)
        self.img.configure(image=self.photo)
        cur = self.decisions.get(r["file"])
        self.head.configure(
            text=f"{self.i + 1}/{len(self.rows)}   [{r['no']}번 {r['file']}]   지금 선택: {LABEL_KO[cur]}   "
                 f"(유지 {c['keep']} · 빼기 {c['drop']} · 모름 {c['unsure']})")
        why = r["why"] or "후보 아님(전수 확인용)"
        self.info.configure(text=f"고른 이유: {why}\n노면 모델 횡단보도 비율 {r['cw_total']}   "
                                 f"그중 가운데 1/3 칸 {r['cw_center_share']}")

    def on_key(self, e):
        key = (e.char or "").lower()
        if e.keysym == "Escape":
            self.root.destroy()
            return
        if e.keysym in ("Left", "BackSpace"):
            self.i = max(0, self.i - 1)
        elif e.keysym == "Right":
            self.i = min(len(self.rows), self.i + 1)
        elif key in DECISIONS and self.i < len(self.rows):
            r = self.rows[self.i]
            d = DECISIONS[key]
            append_decision(r, d)
            self.decisions[r["file"]] = d
            self.i += 1
        else:
            return
        self.show()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--all", action="store_true", help="209장 전부(후보 먼저)")
    ap.add_argument("--start", type=int, help="몇 번째 장부터(0부터 셈). 없으면 안 고른 첫 장")
    a = ap.parse_args()
    rows = load_candidates(a.all)
    root = tk.Tk()
    Reviewer(root, rows, a.start)
    root.mainloop()


if __name__ == "__main__":
    main()
