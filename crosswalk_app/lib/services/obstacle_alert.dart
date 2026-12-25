import 'dart:math' as math;

import 'vehicle_approach.dart';

/// T233(사용자 결정 2026-12-12): 검출 상자로 **가까운 장애물만** 진동으로 알린다.
/// 플러그인에 의존하지 않는 순수 로직이라 단위 테스트로 판정을 고정한다.
/// 사용자 결정 2026-12-24: AGPL-3.0인 yolo11n 10종 모델을 뺐다. 상자는 차량 모델
/// (YOLOX-tiny, `vehicle_detector.dart`)에서 온다([obstacleBoxesOf]).
/// T251(2026-12-25): 볼라드·라바콘·차선규제봉·돌 등을 한 종류 "낮은 장애물"([obsLow])로 찾는
/// 머리를 그 모델에 붙여 다시 알린다.

/// 장애물 종류 순서(뺀 모델의 출력 순서를 이름표로 계속 쓴다. 볼라드 자리는 T251부터 낮은 장애물).
const obstacleClassNames = [
  'kickboard', 'obstacle', 'cone', 'car', 'person', //
  'bicycle', 'motorcycle', 'pole', 'sign', 'other',
];
const obsKickboard = 0;
const obsLow = 1;
const obsCone = 2;
const obsCar = 3;
const obsPerson = 4;
const obsBicycle = 5;
const obsMotorcycle = 6;

/// 검출 상자 하나. 좌표는 똑바로 선 화면 기준 0~1(가로 x, 세로 y).
class ObstacleBox {
  const ObstacleBox(this.cls, this.score, this.x0, this.y0, this.x1, this.y1);

  final int cls;
  final double score;
  final double x0, y0, x1, y1;

  double get w => math.max(0, x1 - x0);
  double get h => math.max(0, y1 - y0);
  double get cx => (x0 + x1) / 2;
  String get name => obstacleClassNames[cls];

  @override
  String toString() => 'ObstacleBox($cls, $score, $x0, $y0, $x1, $y1)';
}

double obstacleIoU(ObstacleBox a, ObstacleBox b) {
  final iw = math.min(a.x1, b.x1) - math.max(a.x0, b.x0);
  final ih = math.min(a.y1, b.y1) - math.max(a.y0, b.y0);
  if (iw <= 0 || ih <= 0) return 0;
  final inter = iw * ih;
  final union = a.w * a.h + b.w * b.h - inter;
  return union <= 0 ? 0 : inter / union;
}

/// 사용자 추가 요청(2026-12-12): 시험할 때 화면에 그리는 종류와 점수 기준(개발용 표시).
/// 아래 근거 수치는 뺀 yolo11n 모델의 것이다 — YOLOX로는 다시 재지 않았다(2026-12-24).
/// 킥보드·콘은 따로 나오지 않는다. 낮은 장애물은 0.5부터 그리고 [ObstacleAlerter.lowScore]부터
/// 진동한다 — 녹화에서 기준을 다시 잡을 수 있게.
/// 차·사람·볼라드 0.5 = 경고 기준과 같음(1회차 검증 정밀도 볼라드 1.00·사람 0.91, 차 0.70 —
/// `train/obstacle_t230/eval_r1_last.json` conf0.5, 앱과 같은 416 정사각 입력으로 다시 재도 같음).
/// 킥보드 0.25 = ultralytics predict 기본값. 검증 사진 66장에서 킥보드 점수가 0.011을 넘은 적이
/// 없어(정답 킥보드 3개 위 점수 < 0.01) 근거가 될 값이 없다 — 낮게 둬도 거의 안 그려질 것(추정).
const obstacleDrawScore = {
  obsCar: 0.5,
  obsPerson: 0.5,
  obsLow: 0.5,
  obsKickboard: 0.25,
  // T234(12/13 실기기 "자전거·오토바이·라바콘이 안 보인다"): 모델은 잡는데 안 그렸다 — 시험
  // 사진 672장에 1회차 모델을 다시 돌리면 오토바이 54장·자전거 48장·콘 10장에서 잡힘
  // (`train/field_1213/offline_det.py`). 자전거는 0.86짜리 오검출(짐 카트)도 있어 0.5,
  // 콘은 1회차 재현율이 낮아(검증 4/14) 킥보드처럼 0.25.
  obsCone: 0.25,
  obsBicycle: 0.5,
  obsMotorcycle: 0.5,
};

/// 차량 모델(COCO80)의 상자를 장애물 상자로 바꾼다. [obstacleDrawScore] 미만은 버린다.
List<ObstacleBox> obstacleBoxesOf(List<VehicleBox> vehicles,
    List<VehicleBox> people, List<VehicleBox> obstacles) {
  final out = <ObstacleBox>[];
  void add(int cls, VehicleBox b) {
    if (b.score < obstacleDrawScore[cls]!) return;
    out.add(ObstacleBox(cls, b.score, b.x0, b.y0, b.x1, b.y1));
  }

  for (final p in people) {
    add(obsPerson, p);
  }
  for (final o in obstacles) {
    add(obsLow, o);
  }
  for (final v in vehicles) {
    final kind = v.kind;
    if (kind == null) continue;
    add(
        switch (kind) {
          VehicleKind.car => obsCar,
          VehicleKind.motorcycle => obsMotorcycle,
          VehicleKind.bicycle => obsBicycle,
        },
        v);
  }
  return out;
}

/// 알림 한 건. [side]는 상자 중심이 화면 가로 3등분 중 어디인가(left·front·right).
class ObstacleAlert {
  const ObstacleAlert(this.cls, this.side, this.h, this.score);
  final int cls;
  final String side;
  final double h;
  final double score;
}

/// 폰 좌표(오른쪽 x, 위 y, 화면 쪽 z)로 본 하늘 방향. 길이 1.
typedef PhoneUp = ({double x, double y, double z});

/// T252(사용자 결정 2026-12-24): 상자가 바닥에 닿은 곳이 내가 걷는 앞길에서 옆으로 몇 m 떨어졌나.
/// 가장 가까운 가장자리까지이고(왼쪽 -, 오른쪽 +), 앞길 가운데에 걸치면 0. 폰을 눕혔거나 바닥이
/// 아닌 곳이면 null(모름). 폰이 향한 쪽으로 걷는다고 본다.
double? sideOffsetM(ObstacleBox b, PhoneUp up, {double aspect = 2 / 3}) {
  // 카메라 높이 1.3m, 4:3 짧은 변 화각 51도에서 긴 변을 그대로 쓴다고 본다(둘 다 가정값).
  const cameraHeight = 1.3, tanLong = 0.636;
  if (up.z.abs() > 0.9) return null;
  // 몸 앞 = 카메라가 보는 쪽(-z)에서 위 성분을 뺀 것, 오른쪽 = 앞 x 위.
  final m = math.sqrt(1 - up.z * up.z);
  final fx = up.x * up.z / m, fy = up.y * up.z / m, fz = (up.z * up.z - 1) / m;
  final rx = fy * up.z - fz * up.y, ry = fz * up.x - fx * up.z;
  final rz = fx * up.y - fy * up.x;
  double? at(double x) {
    final u = (x - 0.5) * 2 * tanLong * aspect;
    final v = (0.5 - b.y1) * 2 * tanLong;
    final down = up.z - u * up.x - v * up.y;
    if (down < 0.05) return null;
    return cameraHeight * (u * rx + v * ry - rz) / down;
  }

  final l = at(b.x0), r = at(b.x1);
  if (l == null || r == null) return null;
  if (l <= 0 && r >= 0) return 0;
  return l > 0 ? l : r;
}

class ObstacleAlerter {
  /// T252: 앞길에서 옆으로 이만큼 넘게 떨어졌으면 걸리지 않는다고 보고 알리지 않는다. 몸 폭의
  /// 절반 0.25m + 여유 0.1m. 사용자가 표시한 가까운 장애물 62개 중 16개가 옆(폰 숙임 20도일 때,
  /// 10~30도면 10~24개). 추정값 — 실기기로 조정.
  static const pathHalfWidthM = 0.35;

  /// 직전 [pick]에서 옆이라 알리지 않은 것(기록용, 같은 쪽 4초에 한 번). 없으면 null.
  ({ObstacleAlert alert, double offM})? passed;

  /// 경고 종류(사용자 결정 2026-12-12). 차는 T232 차량 접근 경고가 맡는다.
  static const alertClasses = {obsLow, obsPerson};

  /// 1회차 검증(`eval_r1_last.json` conf0.5): 정밀도 볼라드 1.00(11/11)·사람 0.91(10/11).
  /// 0.4로 내리면 볼라드 0.92·사람 0.92, 0.6은 재현율만 줄어 0.5에서 시작한다.
  static const alertScore = 0.5;

  /// T251: 낮은 장애물의 점수 기준. 12/14·12/24 저장 사진 2,217장에서 0.5면 거짓 10번(일행 다리·
  /// 그림자 등), 0.75면 1번이고 볼라드·콘은 39→38번(`train/obstacle_t251/check/report.md`).
  /// 그 사진들로 고른 시작값 — 실기기로 조정.
  static const lowScore = 0.75;

  /// 가까움: 상자 높이가 화면 세로의 이 비율 이상. 추정값 — 세로 화면 시야(약 90°, 추정)에서
  /// 사람(1.7 m)은 약 3 m, 볼라드(0.8 m)는 약 1.5 m 안쪽에 해당. 실기기로 조정.
  static const nearHeight = 0.25;

  /// 가까움: 상자 아래 끝이 화면 세로의 이 위치보다 아래(발밑 쪽). 추정값 — 폰을 가슴 높이에서
  /// 앞으로 들면 아래쪽일수록 가까운 바닥이다. 실기기로 조정.
  static const nearBottom = 0.8;

  /// 같은 종류·같은 쪽은 이 간격에 한 번. 추정값(T232 차량 쿨다운과 같은 값).
  static const cooldown = Duration(seconds: 4);

  static bool isNear(ObstacleBox b) => b.h >= nearHeight && b.y1 >= nearBottom;

  /// T248(12/24 밤 실기기): 가로등·해를 등지면 내 그림자가 사람으로 잡혀 진동했다. 내 그림자는
  /// 발에서 이어져 늘 화면 맨 아래에 닿고, 바닥에 누워 위 끝이 낮다. 저장 사진의 가까운 상자에서
  /// 그림자 29/54를 막고 사람 0/100을 놓침(0.45면 43/54·1/100). 어린이·앉은 사람 사진은 없다 —
  /// 발이 화면 안에 보이는 거리(아래 끝 < 0.97)에서는 그대로 알린다. 벽 그림자·긴 그림자는 못 막는다.
  static const shadowTop = 0.5;
  static const shadowBottom = 0.97;

  static bool isOwnShadow(ObstacleBox b) =>
      b.cls == obsPerson && b.y0 >= shadowTop && b.y1 >= shadowBottom;

  static String sideOf(double cx) =>
      cx < 1 / 3 ? 'left' : (cx > 2 / 3 ? 'right' : 'front');

  final Map<String, DateTime> _lastAlert = {};
  DateTime? _stillSince;

  void reset() {
    _lastAlert.clear();
    _stillSince = null;
  }

  /// 알릴 것 하나(가장 큰 상자)를 고른다. 쿨다운은 [commit]해야 걸린다 — 진동을
  /// 못 냈으면(이탈 진동 중) 다음 검출에서 다시 고를 수 있게.
  ///
  /// T234(12/13 실기기, 결정 D): 서 있는 동안([still])은 같은 종류·같은 쪽을 한 번만 —
  /// 신호를 기다리며 볼라드 옆에 서 있을 때 4~5초마다 17번 울렸다. 서기 직전 [cooldown]
  /// 안에 알린 것도 이미 알린 것으로 본다. 다시 걸으면 4초 쿨다운으로 돌아간다.
  ///
  /// T252: [up]을 주면 옆으로 지나칠 것은 고르지 않고 [passed]에 남긴다. 모르면(null) 종전대로.
  ObstacleAlert? pick(List<ObstacleBox> boxes, DateTime now,
      {bool still = false, PhoneUp? up}) {
    passed = null;
    _stillSince = still ? (_stillSince ?? now) : null;
    final stillFrom = _stillSince?.subtract(cooldown);
    ObstacleAlert? best;
    for (final b in boxes) {
      if (!alertClasses.contains(b.cls)) continue;
      if (b.score < (b.cls == obsLow ? lowScore : alertScore)) continue;
      if (!isNear(b) || isOwnShadow(b)) continue;
      final side = sideOf(b.cx);
      final last = _lastAlert['${b.cls}/$side'];
      if (last != null && now.difference(last) < cooldown) continue;
      if (last != null && stillFrom != null && last.isAfter(stillFrom)) continue;
      final off = up == null ? null : sideOffsetM(b, up);
      if (off != null && off.abs() > pathHalfWidthM) {
        final key = 'passed/$side';
        final at = _lastAlert[key];
        if (at == null || now.difference(at) >= cooldown) {
          _lastAlert[key] = now;
          passed = (alert: ObstacleAlert(b.cls, side, b.h, b.score), offM: off);
        }
        continue;
      }
      if (best == null || b.h > best.h) {
        best = ObstacleAlert(b.cls, side, b.h, b.score);
      }
    }
    return best;
  }

  void commit(ObstacleAlert a, DateTime now) =>
      _lastAlert['${a.cls}/${a.side}'] = now;
}

/// `obs.inf` 기록용 요약([window]마다 한 줄). 좌표는 남기지 않는다.
class ObstacleSummary {
  static const window = Duration(seconds: 5);

  DateTime? _start;
  int _runs = 0;
  int _maxMs = 0;
  int _maxInf = 0;
  int _maxPre = 0;

  /// 검출 한 번을 더한다. [window]가 찼으면 기록할 내용을 돌려주고 비운다.
  Map<String, Object?>? add(int ms, int infMs, int preMs, DateTime now) {
    _start ??= now;
    _runs++;
    _maxMs = math.max(_maxMs, ms);
    _maxInf = math.max(_maxInf, infMs);
    _maxPre = math.max(_maxPre, preMs);
    if (now.difference(_start!) < window) return null;
    final out = <String, Object?>{
      'n': _runs,
      'ms': _maxMs,
      'inf': _maxInf,
      'pre': _maxPre,
    };
    _start = null;
    _runs = _maxMs = _maxInf = _maxPre = 0;
    return out;
  }
}
