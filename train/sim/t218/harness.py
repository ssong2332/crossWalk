"""T220 PR4: 시뮬레이터 PC 하네스 — 가상 플레이어 ↔ 앱(에뮬레이터 시뮬레이터 빌드) 닫힌 고리.

설계: train/sim/t218/sim_build.md §3, train/sim/DESIGN.md §2-4(고리·기록 해석)·§5(플레이어 모델).
소켓 와이어 형식은 앱 `crosswalk_app/lib/sim/frame_server.dart` 머리 주석과 같다(이 파일이 PC 쪽 서버):
  메시지 = [u32 BE N][u8 종류][N-1 본문]
  종류 1 frame (PC→앱): [i64 BE 렌더 ms][u16 BE w][u16 BE h][I420 w*h*3/2]
  종류 2 event (앱→PC): UTF-8 JSON 한 줄 (키 t·ms·ev + 사건 데이터)

좌표 (T216 alley 장면, alley.py): 차도 x=0(연석)~6m, 길 방향 +y. 플레이어는 연석(x=-0.4, y=0)에서
+x로 길을 건넌다. 방향 heading: 0° = +x, 양수 = 왼쪽(+y)으로 돈 것.

사용:
  python train/sim/t218/harness.py --selftest
  python train/sim/t218/harness.py --grid <큐브 면 폴더> [--seed 1] [--fps 5] [--seconds 60] [--out truth.jsonl]
  (앱 쪽: adb reverse tcp:47218 tcp:47218 뒤 시뮬레이터 빌드 실행. 앱이 접속해 온다.)
격자 폴더: p<k>_<면>.png (면 px nx py ny pz nz, grid_probe.py 형식) + 선택 grid.json
  {"points": [{"id": "p0", "x": -0.4, "y": 0, "z": 1.1}, ...]}. grid.json이 없으면 grid_probe.py 배치
  (x = -0.4 + 0.25k, y = 0, z = 1.1)로 본다.
표시: [추정] 값은 DESIGN.md §5의 추정값 그대로다(근거 데이터 없음).
"""
import argparse
import json
import math
import os
import random
import re
import select
import socket
import struct
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, '..', '..', '..'))
APP_STRINGS = os.path.join(REPO, 'crosswalk_app', 'lib', 'localization', 'app_strings.dart')

PORT = 47218
KIND_FRAME, KIND_EVENT = 1, 2
MAX_MSG = 16 * 1024 * 1024
ROAD_W = 6.0
START = (-0.4, 0.0)


# ---------------------------------------------------------------- 와이어 형식
def encode_frame(render_ms, w, h, i420):
    assert w % 2 == 0 and h % 2 == 0 and len(i420) == w * h * 3 // 2
    body = struct.pack('>qHH', render_ms, w, h) + bytes(i420)
    return struct.pack('>IB', 1 + len(body), KIND_FRAME) + body


def encode_event(line):
    """가짜 앱용(자체 검증)."""
    b = line.encode('utf-8')
    return struct.pack('>IB', 1 + len(b), KIND_EVENT) + b


class MessageReader:
    """TCP 조각을 이어 (종류, 본문)으로 자른다. 길이가 상한을 넘으면 ValueError."""

    def __init__(self):
        self.buf = bytearray()

    def feed(self, chunk):
        self.buf += chunk
        out = []
        while len(self.buf) >= 4:
            n = struct.unpack('>I', self.buf[:4])[0]
            if n < 1 or n > MAX_MSG:
                raise ValueError('message length %d' % n)
            if len(self.buf) - 4 < n:
                break
            kind = self.buf[4]
            body = bytes(self.buf[5:4 + n])
            del self.buf[:4 + n]
            out.append((kind, body))
        return out


def decode_frame(body):
    ms, w, h = struct.unpack('>qHH', body[:12])
    return ms, w, h, body[12:]


# ---------------------------------------------------------------- 색 (앱 역변환과 같은 full-range BT.601)
def rgb_to_i420(rgb):
    """rgb (H,W,3) uint8 → I420 bytes. 앱 변환(`classifier.dart` _convertYUV420)의 역."""
    h, w, _ = rgb.shape
    f = rgb.astype(np.float32)
    r, g, b = f[..., 0], f[..., 1], f[..., 2]
    y = 0.299 * r + 0.587 * g + 0.114 * b
    u = -0.168736 * r - 0.331264 * g + 0.5 * b + 128
    v = 0.5 * r - 0.418688 * g - 0.081312 * b + 128

    def sub(c):  # 2x2 평균
        return c.reshape(h // 2, 2, w // 2, 2).mean(axis=(1, 3))
    planes = [y, sub(u), sub(v)]
    return b''.join(np.clip(np.rint(p), 0, 255).astype(np.uint8).tobytes() for p in planes)


def i420_to_rgb(buf, w, h):
    """앱과 같은 식(자체 검증용)."""
    a = np.frombuffer(buf, np.uint8)
    y = a[:w * h].reshape(h, w).astype(np.float32)
    c = (w // 2) * (h // 2)
    u = a[w * h:w * h + c].reshape(h // 2, w // 2).repeat(2, 0).repeat(2, 1).astype(np.float32)
    v = a[w * h + c:].reshape(h // 2, w // 2).repeat(2, 0).repeat(2, 1).astype(np.float32)
    r = y + 1.402 * (v - 128)
    g = y - 0.344136 * (u - 128) - 0.714136 * (v - 128)
    b = y + 1.772 * (u - 128)
    return np.clip(np.stack([r, g, b], -1), 0, 255).astype(np.uint8)


def display_to_sensor(display):
    """세로 화면 영상 → 센서(가로) 영상. 앱 `AngleEstimator.sensorCoord` 90°의 역:
    화면(dx,dy) = 센서(dy, H-1-dx) → 센서[r][c] = 화면[c][H-1-r] = np.rot90(화면, 1)."""
    return np.ascontiguousarray(np.rot90(display, 1))


# ---------------------------------------------------------------- 큐브 격자 → 가상 카메라
def _face_basis():
    """grid_probe.py의 Blender 카메라 회전(X, Z)에서 면별 (앞, 오른쪽, 위) 단위벡터.
    Blender 카메라는 -Z를 보고 위가 +Y. X=90°면 수평으로 +Y를 본다."""
    def rz(t, v):
        c, s = math.cos(t), math.sin(t)
        return (c * v[0] - s * v[1], s * v[0] + c * v[1], v[2])
    out = {}
    for name, zdeg in (('px', -90), ('nx', 90), ('py', 0), ('ny', 180)):
        t = math.radians(zdeg)
        out[name] = (rz(t, (0, 1, 0)), rz(t, (1, 0, 0)), (0, 0, 1))
    out['pz'] = ((0, 0, 1), (1, 0, 0), (0, -1, 0))
    out['nz'] = ((0, 0, -1), (1, 0, 0), (0, 1, 0))
    return {k: tuple(np.array(v, np.float64) for v in b) for k, b in out.items()}


FACES = _face_basis()
FACE_ORDER = ['px', 'nx', 'py', 'ny', 'pz', 'nz']


def camera_rays(w, h, vfov_deg, yaw_deg, pitch_down_deg, roll_deg=0.0):
    """세로 화면 (h,w) 픽셀마다 세계 방향 벡터."""
    yaw, pitch, roll = (math.radians(a) for a in (yaw_deg, pitch_down_deg, roll_deg))
    fwd = np.array([math.cos(pitch) * math.cos(yaw), math.cos(pitch) * math.sin(yaw), -math.sin(pitch)])
    right = np.array([math.sin(yaw), -math.cos(yaw), 0.0])
    up = np.cross(right, fwd)
    if roll:
        right, up = (math.cos(roll) * right + math.sin(roll) * up,
                     -math.sin(roll) * right + math.cos(roll) * up)
    f = (h / 2) / math.tan(math.radians(vfov_deg) / 2)
    xs = (np.arange(w) + 0.5 - w / 2) / f
    ys = (np.arange(h) + 0.5 - h / 2) / f
    gx, gy = np.meshgrid(xs, ys)
    return fwd[None, None] + gx[..., None] * right[None, None] - gy[..., None] * up[None, None]


def sample_cube(faces, rays):
    """faces: {이름: (S,S,3) uint8}. 최근접 화소."""
    h, w, _ = rays.shape
    dots = np.stack([rays @ FACES[n][0] for n in FACE_ORDER], -1)
    idx = dots.argmax(-1)
    out = np.zeros((h, w, 3), np.uint8)
    for k, n in enumerate(FACE_ORDER):
        m = idx == k
        if not m.any():
            continue
        F, R, U = FACES[n]
        d = rays[m]
        z = d @ F
        u = (d @ R) / z
        v = (d @ U) / z
        img = faces[n]
        s = img.shape[0]
        col = np.clip(((u + 1) / 2 * s).astype(int), 0, s - 1)
        row = np.clip(((1 - v) / 2 * s).astype(int), 0, s - 1)
        out[m] = img[row, col]
    return out


@dataclass
class GridPoint:
    id: str
    pos: tuple
    faces: dict


def load_grid(folder):
    from PIL import Image
    meta = os.path.join(folder, 'grid.json')
    if os.path.exists(meta):
        pts = json.load(open(meta, encoding='utf-8'))['points']
    else:
        ks = sorted({int(m.group(1)) for f in os.listdir(folder) for m in [re.match(r'p(\d+)_px\.png$', f)] if m})
        pts = [{'id': 'p%d' % k, 'x': -0.4 + 0.25 * k, 'y': 0.0, 'z': 1.1} for k in ks]  # grid_probe.py 배치
    out = []
    for p in pts:
        faces = {n: np.asarray(Image.open(os.path.join(folder, '%s_%s.png' % (p['id'], n))).convert('RGB'))
                 for n in FACE_ORDER}
        out.append(GridPoint(p['id'], (p['x'], p['y'], p['z']), faces))
    assert out, 'no grid points in %s' % folder
    return out


def nearest(grid, x, y):
    return min(grid, key=lambda g: (g.pos[0] - x) ** 2 + (g.pos[1] - y) ** 2)


# ---------------------------------------------------------------- 앱 문장 → 반응 크기
def load_alert_phrases(path=APP_STRINGS):
    """app_strings.dart의 이탈 문장 상수(한·영 모두) → 'mild' | 'strong' | 'recover'.
    보통(10시/2시) = mild, 즉시·가장자리·빠른형(9시/3시) = strong (DESIGN.md §5)."""
    src = open(path, encoding='utf-8').read()
    out = {}
    for key, text in re.findall(r"(\w+): '([^']*)'", src):
        k = key.lower()
        if key == 'recoveredMessage':
            out[text] = 'recover'
        elif ('left' in k or 'right' in k) and 'turned' not in k and (
                'deviationmessage' in k or 'edge' in k or 'severerapid' in k):
            out[text] = 'mild' if k.endswith('mild') else 'strong'
    return out


# ---------------------------------------------------------------- 플레이어 모델 (DESIGN.md §5)
@dataclass
class PlayerParams:
    speed: float = 1.0               # m/s [추정]
    drift_per_10m: float = 0.6       # 10m당 옆으로 휘는 양(m), 0.3~1.0 [추정]
    drift_side: int = 0              # +1 왼쪽, -1 오른쪽, 0이면 씨앗으로 무작위
    think: tuple = (0.5, 1.5)        # 들은 뒤 생각 시간(s) [추정]
    turn_mild: float = 30.0          # 10시/2시 → 30° [추정]
    turn_strong: float = 60.0        # 9시/3시 → 60° [추정]
    vib_only_p: float = 0.7          # 진동만 있을 때 반응 확률 [제안]
    say_wait: float = 4.0            # say.end를 이만큼 못 받으면 말이 버려진 것으로 본다(s)
    pitch_down: float = 30.0         # 폰 아래로 20~40° [추정]
    height: float = 1.1              # 손 높이 [추정]
    sway_m: float = 0.03             # 걸음마다 좌우 ±3cm [추정]
    sway_deg: float = 2.0            # 걸음마다 방향 ±2° [추정]
    step_hz: float = 1.8             # 걸음 빈도 [추정]
    shake_deg: float = 2.0           # 손떨림 ±1~3° [추정]
    shake_hz: float = 2.5            # 1~4Hz [추정]
    wait_s: float = 0.0              # 연석에서 서 있는 시간(10~90s) [추정]
    settle_s: float = 3.0            # 한쪽으로 튼 뒤 같은 쪽 신호를 다시 받기까지(s) [제안]
    heading_max: float = 60.0        # 건너는 방향에서 최대 ±60°(가장 큰 반응 = 9시/3시 60°) [제안]


@dataclass
class Player:
    p: PlayerParams
    seed: int = 0
    x: float = START[0]
    y: float = START[1]
    heading: float = 0.0
    walked: float = 0.0
    done: bool = False
    pending: dict = None             # 말 끝을 기다리는 교정
    scheduled: list = field(default_factory=list)  # (시각, 각도 변화, 이유)
    episode_turn: float = 0.0        # 지난 '직진하세요' 뒤 같은 쪽으로 튼 합(되돌릴 양)
    last_turn_at: dict = field(default_factory=dict)  # 방향 부호(+1/-1) → 마지막으로 그쪽으로 튼 시각
    log: list = field(default_factory=list)

    def __post_init__(self):
        self.rng = random.Random(self.seed)
        side = self.p.drift_side or self.rng.choice((-1, 1))
        # 작은 각에서 옆 거리 ≈ ω·L²/2 → 10m에서 drift_per_10m가 되도록 ω(rad/m).
        self.omega = side * 2 * self.p.drift_per_10m / 100.0
        self.drift_side = side
        self.phase = self.rng.uniform(0, 2 * math.pi)
        self.phrases = load_alert_phrases()

    # 반응
    def _turn_for(self, cls, kind):
        mag = self.p.turn_strong if kind == 'strong' else self.p.turn_mild
        # cls = 치우친 쪽. left로 벗어남 → 오른쪽(-)으로 고친다.
        return -mag if cls == 'left' else mag

    def _busy(self, t, turn):
        """이미 그쪽으로 고치는 중이면 True — 같은 신호를 다시 쌓지 않는다(T218 3회차: 판정마다
        반복되는 진동 alert가 30°씩 쌓여 86°). 그쪽 반응이 예약돼 있거나 말 끝을 기다리는 중이거나,
        그쪽으로 튼 지 settle_s가 안 지났으면 바쁨."""
        sgn = 1 if turn > 0 else -1
        if any((s[1] > 0) == (turn > 0) and s[2] != 'recover' for s in self.scheduled):
            return True
        if self.pending and (self.pending['turn'] > 0) == (turn > 0):
            return True
        last = self.last_turn_at.get(sgn)
        return last is not None and t - last < self.p.settle_s

    def on_event(self, ev, t):
        name = ev.get('ev')
        if name == 'alert':
            if ev.get('recover'):
                # 직진하세요 → 하려던 교정은 버리고, 이번에 튼 만큼 되돌린다 [추정]
                # (4회차: 묵은 vib_nosay가 직진 안내 뒤에 다시 돌렸다).
                self.pending = None
                self.scheduled = [s for s in self.scheduled if s[2] == 'recover']
                self._schedule(t, -self.episode_turn, 'recover')
                return
            cls = ev.get('cls')
            if cls not in ('left', 'right'):
                return
            msg = ev.get('msg')
            kind = self.phrases.get(msg) if msg else None
            if ev.get('edge'):
                kind = 'strong'
            turn = self._turn_for(cls, kind or 'mild')
            if self._busy(t, turn):
                self.log.append({'t': round(t, 3), 'ignored': cls, 'msg': msg, 'why': 'busy'})
                return
            if msg:
                self.pending = {'turn': turn, 'text': msg, 'vib': bool(ev.get('vib')), 'at': t,
                                'why': kind or 'mild'}
            elif ev.get('vib') and self.rng.random() < self.p.vib_only_p:
                self._schedule(t, self._turn_for(cls, 'mild'), 'vib')
        elif name == 'say.end' and self.pending and ev.get('text') == self.pending['text']:
            pd, self.pending = self.pending, None
            self._schedule(t, pd['turn'], pd['why'])
        elif (name == 'say' and ev.get('act') == 'drop' and self.pending
              and ev.get('text') == self.pending['text']):
            self._say_lost(t)  # 앱이 말을 버림 → 들은 것은 진동뿐

    def _say_lost(self, t):
        pd, self.pending = self.pending, None
        if pd['vib'] and not self._busy(t, pd['turn']) and self.rng.random() < self.p.vib_only_p:
            self._schedule(t, pd['turn'], 'vib_nosay')

    def _schedule(self, t, turn, why):
        at = t + self.rng.uniform(*self.p.think)
        self.scheduled.append((at, turn, why))
        self.log.append({'t': round(t, 3), 'plan': why, 'turn': turn, 'at': round(at, 3)})

    def _clamp(self):
        m = self.p.heading_max
        self.heading = max(-m, min(m, self.heading))

    def step(self, t, dt):
        if self.pending and t - self.pending['at'] > self.p.say_wait:
            self._say_lost(t)  # say.end가 안 옴 → 말이 버려진 것으로 본다
        for item in sorted([s for s in self.scheduled if s[0] <= t]):
            self.scheduled.remove(item)
            turn, why = item[1], item[2]
            if why == 'recover':
                self.episode_turn = 0.0
            else:
                # 반대쪽으로 고치기 시작하면 새 묶음(되돌릴 양은 이번 쪽만).
                if self.episode_turn and (self.episode_turn > 0) != (turn > 0):
                    self.episode_turn = 0.0
                self.episode_turn += turn
                self.last_turn_at[1 if turn > 0 else -1] = t
            self.heading += turn
            self._clamp()
            self.log.append({'t': round(t, 3), 'turned': turn, 'why': why, 'heading': round(self.heading, 2)})
        if self.done or t < self.p.wait_s:
            return
        ds = self.p.speed * dt
        self.heading += math.degrees(self.omega * ds)
        self._clamp()
        h = math.radians(self.heading)
        self.x += ds * math.cos(h)
        self.y += ds * math.sin(h)
        self.walked += ds
        if self.x >= ROAD_W + 0.5:
            self.done = True

    def camera(self, t):
        """(x, y, yaw, pitch_down) — 걸음 흔들림 + 손떨림 포함."""
        step = math.sin(2 * math.pi * self.p.step_hz * t + self.phase)
        shake = math.sin(2 * math.pi * self.p.shake_hz * t + 2 * self.phase)
        h = math.radians(self.heading)
        lat = self.p.sway_m * step
        return (self.x - lat * math.sin(h), self.y + lat * math.cos(h),
                self.heading + self.p.sway_deg * step + self.p.shake_deg * shake,
                self.p.pitch_down + 0.5 * self.p.shake_deg * shake)


# ---------------------------------------------------------------- 고리
class Renderer:
    def __init__(self, grid, out_w=720, out_h=480, vfov=70.0):
        self.grid, self.out_w, self.out_h, self.vfov = grid, out_w, out_h, vfov  # out = 센서(가로) 크기

    def frame(self, x, y, yaw, pitch):
        g = nearest(self.grid, x, y)
        rays = camera_rays(self.out_h, self.out_w, self.vfov, yaw, pitch)  # 세로 화면 = (out_w 높이, out_h 폭)
        disp = sample_cube(g.faces, rays)
        sensor = display_to_sensor(disp)
        assert sensor.shape[:2] == (self.out_h, self.out_w)
        return g.id, rgb_to_i420(sensor)


def geo_fix(origin, x, y):
    """로컬 m → 위경도로 adb emu geo fix (경도 먼저)."""
    lat0, lon0 = origin
    lat = lat0 + y / 110540.0  # 길 방향 +y = 북쪽으로 둔다 [제안]
    lon = lon0 + x / (111320.0 * math.cos(math.radians(lat0)))
    subprocess.run(['adb', 'emu', 'geo', 'fix', '%.7f' % lon, '%.7f' % lat],
                   capture_output=True, timeout=5)


def run_session(conn, player, renderer, fps, seconds, out=None, geo_origin=None, clock=time.monotonic,
                start_on_cls=False, stats=None):
    """한 연결 동안 고리를 돈다. 돌려줌: 보낸 프레임 수, 받은 사건 수.
    start_on_cls: 앱의 첫 `cls`(판정 시작)가 올 때까지 플레이어 시계를 멈춘다(모델 로드가 느린 에뮬레이터용).
    stats: dict를 주면 'dropped'(앱이 못 따라와 건너뛴 프레임)·'walk_t'(플레이어 시계)를 채운다."""
    conn.settimeout(0.0)
    reader = MessageReader()
    t0 = clock()
    last = 0.0
    sent = got = 0
    next_geo = 0.0
    stats = stats if stats is not None else {}
    stats.setdefault('dropped', 0)
    walk0 = None if start_on_cls else 0.0  # 플레이어 시계가 시작된 시각(연결 기준)
    while True:
        tw = clock() - t0
        if tw > seconds or player.done:
            break
        t = 0.0 if walk0 is None else tw - walk0
        try:
            while True:
                chunk = conn.recv(65536)
                if not chunk:
                    return sent, got
                for kind, body in reader.feed(chunk):
                    if kind != KIND_EVENT:
                        continue
                    try:
                        ev = json.loads(body.decode('utf-8'))
                    except ValueError:
                        continue
                    got += 1
                    if walk0 is None and ev.get('ev') == 'cls':
                        walk0, t = tw, 0.0
                    player.on_event(ev, t)
                    if out and ev.get('ev') in ('alert', 'say', 'say.end', 'cls', 'vib', 'camera', 'model', 'error'):
                        out.write(json.dumps({'t': round(t, 3), 'app': ev}, ensure_ascii=False) + '\n')
        except (BlockingIOError, socket.timeout):
            pass
        except OSError:
            return sent, got
        if walk0 is not None:
            player.step(t, t - last)
            last = t
        x, y, yaw, pitch = player.camera(t)
        gid, i420 = renderer.frame(x, y, yaw, pitch)
        # 앱이 못 따라오면(소켓 버퍼가 안 비면) 이 프레임은 건너뛴다 — 최신 프레임만 의미가 있다(설계 §3).
        if select.select([], [conn], [], 0)[1]:
            conn.settimeout(30.0)  # 쓰기 시작한 메시지는 끝까지 보낸다(중간에 끊으면 형식이 깨짐)
            try:
                conn.sendall(encode_frame(int(time.time() * 1000), renderer.out_w, renderer.out_h, i420))
            except OSError:
                return sent, got
            conn.settimeout(0.0)
            sent += 1
        else:
            stats['dropped'] += 1
        stats['walk_t'] = t
        if out:
            out.write(json.dumps({'t': round(t, 3), 'x': round(player.x, 3), 'y': round(player.y, 3),
                                  'heading': round(player.heading, 2), 'yaw': round(yaw, 2), 'grid': gid,
                                  'walking': walk0 is not None}) + '\n')
        if geo_origin and t >= next_geo:
            geo_fix(geo_origin, player.x, player.y)
            next_geo = t + 1.0
        wait = ((sent + stats['dropped']) / fps) - (clock() - t0)
        if wait > 0:
            time.sleep(wait)
    return sent, got


def serve(args):
    grid = load_grid(args.grid)
    renderer = Renderer(grid)
    params = PlayerParams(speed=args.speed, drift_per_10m=args.drift, wait_s=args.wait)
    player = Player(params, seed=args.seed)
    origin = tuple(float(v) for v in args.geo.split(',')) if args.geo else None
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', args.port))
    srv.listen(1)
    srv.settimeout(1.0)
    print('대기: 127.0.0.1:%d (격자 %d점, 이탈 쪽 %+d)' % (args.port, len(grid), player.drift_side), flush=True)
    sent = got = 0
    stats = {}
    end = time.monotonic() + args.seconds
    with open(args.out, 'w', encoding='utf-8') as out:
        out.write(json.dumps({'start': True, 'seed': args.seed, 'params': params.__dict__}, default=str) + '\n')
        # 앱이 끊었다가 다시 접속하면(재시작·재개) 같은 플레이어로 이어 간다.
        while time.monotonic() < end and not player.done:
            try:
                conn, addr = srv.accept()
            except socket.timeout:
                continue
            print('앱 접속:', addr, flush=True)
            s1, g1 = run_session(conn, player, renderer, args.fps, end - time.monotonic(), out, origin,
                                 start_on_cls=not args.no_wait_cls, stats=stats)
            conn.close()
            sent, got = sent + s1, got + g1
            print('연결 끝: 프레임 %d장, 사건 %d건, 건너뛴 프레임 누적 %d' % (s1, g1, stats['dropped']), flush=True)
        for row in player.log:
            out.write(json.dumps({'player': row}) + '\n')
    srv.close()
    print('끝: 프레임 %d장 보냄(건너뜀 %d), 사건 %d건 받음, 플레이어 x=%.2f y=%.2f heading=%.1f, 반응 %d건'
          % (sent, stats.get('dropped', 0), got, player.x, player.y, player.heading,
             sum('turned' in r for r in player.log)), flush=True)


# ---------------------------------------------------------------- 자체 검증
def selftest():
    n = 0

    def ok(cond, what):
        nonlocal n
        assert cond, what
        n += 1
        print('  통과:', what)

    # 1 와이어 형식: 조각·묶음
    i420 = bytes(range(4 * 2 * 3 // 2))
    m = encode_frame(1234, 4, 2, i420)
    r = MessageReader()
    ok(r.feed(m[:3]) == [] and r.feed(m[3:9]) == [], '프레임 조각은 다 올 때까지 기다림')
    got = r.feed(m[9:] + encode_event('{"ev":"x"}') + m[:5])
    ok([k for k, _ in got] == [KIND_FRAME, KIND_EVENT], '한 조각에 프레임+사건')
    ok(decode_frame(got[0][1]) == (1234, 4, 2, i420), '프레임 머리·본문 복원')
    ok(struct.unpack('>I', m[:4])[0] == 1 + 12 + len(i420) and m[4] == KIND_FRAME, '길이=종류1+본문 (앱과 같은 규칙)')
    try:
        MessageReader().feed(struct.pack('>IB', MAX_MSG + 1, 1))
        ok(False, '상한 초과 길이 거부')
    except ValueError:
        ok(True, '상한 초과 길이 거부')

    # 2 색: I420 왕복이 앱 식으로 거의 원래 색
    rgb = np.zeros((4, 6, 3), np.uint8)
    rgb[...] = (200, 30, 40)
    back = i420_to_rgb(rgb_to_i420(rgb), 6, 4)
    ok(np.abs(back.astype(int) - rgb).max() <= 2, 'RGB→I420→앱 식 RGB 오차 ≤2')

    # 3 센서 회전 = 앱 sensorCoord(90)의 역
    disp = np.arange(3 * 2).reshape(3, 2)  # 화면 높이3 폭2
    sen = display_to_sensor(disp)  # 센서 높이2 폭3
    Hs = sen.shape[0]
    ok(all(disp[dy, dx] == sen[Hs - 1 - dx, dy] for dy in range(3) for dx in range(2)),
       '화면(dx,dy) = 센서(dy, H-1-dx) (angle_estimator.dart sensorCoord 90)')

    # 4 큐브: 면별 단색 + px 면 왼쪽 절반 표시
    S = 32
    colors = {'px': 10, 'nx': 40, 'py': 70, 'ny': 100, 'pz': 130, 'nz': 160}
    faces = {k: np.full((S, S, 3), c, np.uint8) for k, c in colors.items()}
    faces['px'][:, :S // 2] = 250  # px(+x를 봄)의 영상 왼쪽 = +y 쪽
    def center(yaw, pitch):
        img = sample_cube(faces, camera_rays(9, 9, 60, yaw, pitch))
        return img
    ok(center(0, 0)[4, 7, 0] == 10 and center(0, 0)[4, 1, 0] == 250, '앞(+x)=px, 화면 왼쪽=+y')
    ok(center(90, 0)[4, 4, 0] == 70, '왼쪽 90°(+y)=py')
    ok(center(-90, 0)[4, 4, 0] == 100, '오른쪽 90°(-y)=ny')
    ok(center(0, 89)[4, 4, 0] == 160, '아래(-z)=nz')
    ok(center(0, -89)[4, 4, 0] == 130, '위(+z)=pz')

    # 5 문장 표: app_strings.dart에서 읽음
    ph = load_alert_phrases()
    ok(ph.get('2시 방향으로 가세요') == 'mild' and ph.get('즉시 9시 방향으로 가세요') == 'strong'
       and ph.get('3시 방향으로 가세요. 가장자리입니다') == 'strong' and ph.get('직진하세요') == 'recover'
       and '왼쪽 끝입니다' not in ph, '이탈 문장 → 단계 (app_strings.dart)')

    # 6 플레이어: 이탈 경향, 말 끝 + 생각 뒤 반응
    pp = PlayerParams(drift_per_10m=0.6, drift_side=1, think=(1.0, 1.0), sway_m=0, sway_deg=0, shake_deg=0)
    pl = Player(pp, seed=3)
    pl.x = -20.0  # 길을 다 건너 멈추기(done) 전에 10m를 걷도록 뒤에서 출발
    t = 0.0
    while pl.walked < 10.0 and not pl.done:
        pl.step(t, 0.05)
        t += 0.05
    ok(abs(pl.y - 0.6) < 0.08, '10m 걸으면 왼쪽으로 약 0.6m 휨 (y=%.3f)' % pl.y)
    h0 = pl.heading
    pl.on_event({'ev': 'alert', 'cls': 'left', 'msg': '2시 방향으로 가세요', 'vib': True}, t)
    pl.step(t + 1.5, 0.0)
    ok(abs(pl.heading - h0) < 1e-9, '말 끝(say.end) 전에는 돌지 않음')
    pl.on_event({'ev': 'say.end', 'text': '2시 방향으로 가세요'}, t + 1.6)
    pl.step(t + 2.5, 0.0)
    ok(abs(pl.heading - h0) < 1e-9, '생각 시간(1.0s) 전에는 돌지 않음')
    pl.step(t + 2.7, 0.0)
    ok(abs(pl.heading - (h0 - 30)) < 1e-9, '왼쪽 이탈·2시 → 오른쪽 30° (%.1f→%.1f)' % (h0, pl.heading))
    pl.on_event({'ev': 'alert', 'cls': 'right', 'msg': '즉시 9시 방향으로 가세요', 'vib': True}, t + 3)
    pl.on_event({'ev': 'say.end', 'text': '즉시 9시 방향으로 가세요'}, t + 4)
    pl.step(t + 5.1, 0.0)
    ok(abs(pl.heading - (h0 - 30 + 60)) < 1e-9, '오른쪽 이탈·즉시 9시 → 왼쪽 60°')
    pl.on_event({'ev': 'alert', 'cls': 'front', 'recover': '직진하세요'}, t + 6)
    pl.step(t + 7.1, 0.0)
    ok(abs(pl.heading - (h0 - 30)) < 1e-9, '직진하세요 → 방금 튼 60° 되돌림')
    q = Player(PlayerParams(vib_only_p=1.0, think=(0.1, 0.1)), seed=1)
    q.on_event({'ev': 'alert', 'cls': 'right', 'msg': None, 'vib': True}, 0)
    q.step(0.2, 0.0)
    ok(abs(q.heading - 30) < 1e-9, '진동만(말 없음) → 확률 1이면 왼쪽 30°')
    q2 = Player(PlayerParams(vib_only_p=1.0, think=(0.1, 0.1), say_wait=1.0, speed=0), seed=1)
    q2.on_event({'ev': 'alert', 'cls': 'left', 'msg': '2시 방향으로 가세요', 'vib': True}, 0)
    q2.step(1.5, 0.1)
    q2.step(1.7, 0.1)
    ok(abs(q2.heading + 30) < 1e-9, 'say.end가 안 오면(버려진 말) 진동 반응으로')

    # 6b 회귀 (T218 3회차 cw_run3.jsonl): 같은 이탈의 진동 alert가 판정마다 반복돼도 쌓지 않는다.
    # 기록의 사건 순서 그대로(t초, 사건). 이전 규칙은 이 순서에서 +30°를 3번 쌓아 heading 86°였다.
    run3 = [
        (11.334, {'ev': 'alert', 'cls': 'front', 'msg': None, 'vib': False, 'recover': 'Go straight'}),
        (12.535, {'ev': 'say', 'text': 'Move to the left', 'act': 'speakNow'}),
        (12.535, {'ev': 'alert', 'cls': 'right', 'msg': 'Move to the left', 'vib': True}),
        (13.445, {'ev': 'alert', 'cls': 'right', 'msg': None, 'vib': True}),
        (15.563, {'ev': 'alert', 'cls': 'right', 'msg': None, 'vib': True}),
        (17.602, {'ev': 'alert', 'cls': 'right', 'msg': None, 'vib': True}),
        (19.093, {'ev': 'say', 'text': 'Move to the left', 'act': 'drop'}),
        (19.093, {'ev': 'alert', 'cls': 'right', 'msg': 'Move to the left', 'vib': True}),
        (21.348, {'ev': 'say', 'text': 'Move to the right', 'act': 'speakNow'}),
        (21.348, {'ev': 'alert', 'cls': 'left', 'msg': 'Move to the right', 'vib': True}),
        (34.107, {'ev': 'say.end', 'text': 'Move to the left'}),
        (44.831, {'ev': 'say.end', 'text': 'Move to the right'}),
    ]
    worst, most_left = 0.0, 0
    for seed in range(50):
        pl3 = Player(PlayerParams(speed=0.3, sway_m=0, sway_deg=0, shake_deg=0), seed=seed)
        pl3.x = -3.0
        evs = list(run3)
        tt = 0.0
        while tt < 60.0:
            while evs and evs[0][0] <= tt:
                pl3.on_event(evs.pop(0)[1], tt)
            pl3.step(tt, 0.1)
            worst = max(worst, abs(pl3.heading))
            tt += 0.1
        most_left = max(most_left, sum(1 for r in pl3.log if r.get('turned', 0) > 0 and r['why'] != 'recover'))
    ok(worst <= 60.0 + 1e-9, '3회차 사건 재생(씨앗 50개): 최대 |heading| %.1f° ≤ 60° (이전 86°)' % worst)
    ok(most_left <= 1, '3회차: 같은 오른쪽 이탈에 왼쪽 반응은 씨앗마다 최대 %d번 (이전 3번)' % most_left)

    # 6c 직진 안내가 오면 기다리던 교정(묵은 vib_nosay)은 버린다 (4회차 t=16.4)
    q3 = Player(PlayerParams(vib_only_p=1.0, think=(0.1, 0.1), say_wait=2.0, speed=0), seed=1)
    q3.on_event({'ev': 'alert', 'cls': 'right', 'msg': '10시 방향으로 가세요', 'vib': True}, 0)
    q3.on_event({'ev': 'alert', 'cls': 'front', 'recover': '직진하세요'}, 1.0)
    for k in range(1, 60):
        q3.step(k * 0.1, 0.1)
    ok(abs(q3.heading) < 1e-9 and not any(r.get('why') == 'vib_nosay' for r in q3.log),
       '직진하세요 뒤에는 기다리던 교정이 돌지 않음')

    # 6d 상한: 같은 쪽 강한 안내가 settle_s 넘게 띄엄띄엄 와도 ±60° 안
    q4 = Player(PlayerParams(think=(0.1, 0.1), speed=0), seed=1)
    for k in range(4):
        t4 = k * 5.0
        q4.on_event({'ev': 'alert', 'cls': 'right', 'msg': '즉시 9시 방향으로 가세요', 'vib': True}, t4)
        q4.on_event({'ev': 'say.end', 'text': '즉시 9시 방향으로 가세요'}, t4 + 0.5)
        q4.step(t4 + 1.0, 0.0)
    ok(abs(q4.heading - 60.0) < 1e-9, '같은 쪽 9시 안내 4번 → heading 상한 60°에서 멈춤')

    # 6e 앱이 말을 버리면(say act=drop) 4초를 기다리지 않고 바로 진동 반응으로
    q5 = Player(PlayerParams(vib_only_p=1.0, think=(0.1, 0.1), speed=0), seed=1)
    q5.on_event({'ev': 'alert', 'cls': 'left', 'msg': '2시 방향으로 가세요', 'vib': True}, 0)
    q5.on_event({'ev': 'say', 'text': '2시 방향으로 가세요', 'act': 'drop'}, 0.2)
    q5.step(0.4, 0.0)
    ok(abs(q5.heading + 30) < 1e-9, '말이 버려지면(say drop) 곧바로 진동 반응 → 오른쪽 30°')

    # 7 왕복: 가짜 앱 클라이언트 ↔ run_session
    grid = [GridPoint('g0', (-0.4, 0, 1.1), faces), GridPoint('g1', (2.0, 0, 1.1),
            {k: np.full((S, S, 3), 33, np.uint8) for k in FACE_ORDER})]
    ok(nearest(grid, 1.5, 0.3).id == 'g1' and nearest(grid, 0.0, 0).id == 'g0', '가장 가까운 격자점')
    rend = Renderer(grid, out_w=72, out_h=48)
    pl = Player(PlayerParams(think=(0.05, 0.05), sway_m=0, sway_deg=0, shake_deg=0, drift_per_10m=0.3), seed=5)
    srv = socket.socket()
    srv.bind(('127.0.0.1', 0))
    srv.listen(1)
    port = srv.getsockname()[1]
    res = {}

    def fake_app():
        c = socket.create_connection(('127.0.0.1', port))
        rd = MessageReader()
        frames = []
        c.settimeout(5)
        while len(frames) < 3:
            for kind, body in rd.feed(c.recv(65536)):
                if kind == KIND_FRAME:
                    frames.append(decode_frame(body))
        c.sendall(encode_event(json.dumps({'ev': 'alert', 'cls': 'left', 'msg': '즉시 3시 방향으로 가세요', 'vib': True},
                                          ensure_ascii=False)))
        c.sendall(encode_event(json.dumps({'ev': 'say.end', 'text': '즉시 3시 방향으로 가세요'}, ensure_ascii=False)))
        end = time.time() + 1.0
        while time.time() < end:
            try:
                for kind, body in rd.feed(c.recv(65536)):
                    if kind == KIND_FRAME:
                        frames.append(decode_frame(body))
            except socket.timeout:
                break
        res['frames'] = frames
        c.close()

    th = threading.Thread(target=fake_app)
    th.start()
    conn, _ = srv.accept()
    h_before = pl.heading
    sent, got = run_session(conn, pl, rend, fps=20, seconds=1.2)
    th.join(5)
    conn.close()
    srv.close()
    fr = res.get('frames', [])
    ok(len(fr) >= 3 and all(f[1:3] == (72, 48) and len(f[3]) == 72 * 48 * 3 // 2 for f in fr),
       '가짜 앱이 프레임 %d장 받음(72×48 I420)' % len(fr))
    ok(got == 2, '하네스가 사건 2건 받음')
    turned = [r for r in pl.log if 'turned' in r]
    ok(len(turned) == 1 and turned[0]['turned'] == -60 and pl.heading < h_before - 50,
       '사건 → 플레이어가 오른쪽 60° 돎 (heading %.1f→%.1f)' % (h_before, pl.heading))
    print('자체 검증: 통과 (%d항목)' % n)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--selftest', action='store_true')
    ap.add_argument('--grid')
    ap.add_argument('--port', type=int, default=PORT)
    ap.add_argument('--fps', type=float, default=5.0)
    ap.add_argument('--seconds', type=float, default=60.0)
    ap.add_argument('--seed', type=int, default=0)
    ap.add_argument('--speed', type=float, default=1.0)
    ap.add_argument('--drift', type=float, default=0.6)
    ap.add_argument('--wait', type=float, default=0.0)
    ap.add_argument('--geo', help='위도,경도 — 주면 1초마다 adb emu geo fix')
    ap.add_argument('--out', default='harness_truth.jsonl')
    ap.add_argument('--no-wait-cls', action='store_true', help='앱 첫 cls를 기다리지 않고 바로 걷기 시작')
    a = ap.parse_args()
    if a.selftest:
        selftest()
    elif a.grid:
        serve(a)
    else:
        ap.error('--selftest 또는 --grid 필요')


if __name__ == '__main__':
    main()
