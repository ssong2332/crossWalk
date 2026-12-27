import 'dart:math' as math;

import '../localization/app_strings.dart';
import 'route_nav.dart' show clockOf, clockPhrase;

/// T232(사용자 결정 2026-12-11 "자동차 자체도 인식하게 하자"): 차량 검출 상자로
/// **다가오는 차만** 골라 알린다. 플러그인에 의존하지 않는 순수 로직이라 단위
/// 테스트로 판정을 고정한다. 검출(ONNX)은 `vehicle_detector.dart`.
enum VehicleKind { car, motorcycle, bicycle }

/// COCO80 인덱스(`train/obstacle_t230/coco80.txt`, 0부터) → 종류. 쓰지 않는 클래스는 null.
/// car(2)·bus(5)·truck(7)=차, motorcycle(3), bicycle(1).
VehicleKind? vehicleKindOf(int cls) => switch (cls) {
      2 || 5 || 7 => VehicleKind.car,
      3 => VehicleKind.motorcycle,
      1 => VehicleKind.bicycle,
      _ => null,
    };

/// 검출 상자 하나. 좌표는 똑바로 선 화면 기준 0~1(가로 x, 세로 y).
class VehicleBox {
  const VehicleBox(this.cls, this.score, this.x0, this.y0, this.x1, this.y1);

  final int cls;
  final double score;
  final double x0, y0, x1, y1;

  double get w => math.max(0, x1 - x0);
  double get h => math.max(0, y1 - y0);
  double get area => w * h;
  double get cx => (x0 + x1) / 2;
  VehicleKind? get kind => vehicleKindOf(cls);

  @override
  String toString() => 'VehicleBox($cls, $score, $x0, $y0, $x1, $y1)';
}

double boxIoU(VehicleBox a, VehicleBox b) {
  final iw = math.min(a.x1, b.x1) - math.max(a.x0, b.x0);
  final ih = math.min(a.y1, b.y1) - math.max(a.y0, b.y0);
  if (iw <= 0 || ih <= 0) return 0;
  final inter = iw * ih;
  final union = a.area + b.area - inter;
  return union <= 0 ? 0 : inter / union;
}

/// 알림 한 건. [areaRatio]는 1초 안 넓이 배율, [heightGrow]는 1초 안 높이 배율(최소 대비).
class VehicleAlert {
  const VehicleAlert(this.kind, this.clock, this.side, this.areaRatio,
      this.heightRatio, this.heightGrow);

  final VehicleKind kind;
  final int clock;

  /// 쿨다운의 "같은 쪽": 12시 = front, 그 왼쪽 = left, 오른쪽 = right.
  final String side;
  final double areaRatio;
  final double heightRatio;
  final double heightGrow;
}

class _Sample {
  const _Sample(this.t, this.area, this.h);
  final DateTime t;
  final double area;
  final double h;
}

class _Track {
  _Track(this.box, DateTime t) : samples = [_Sample(t, box.area, box.h)];
  VehicleBox box;
  final List<_Sample> samples;

  /// 이 차(트랙)를 마지막으로 알린 때 — 같은 차는 쪽이 바뀌어도 [VehicleApproach.cooldown]에 한 번.
  DateTime? alertedAt;
  DateTime get lastSeen => samples.last.t;
}

class VehicleApproach {
  /// 직전 상자와 같은 차로 볼 IoU(탐욕 매칭). 추정값 — 실기기로 조정.
  static const matchIoU = 0.2;

  /// T247: 자동차 상자의 높이가 검출 한 번에 이 배율을 넘게 바뀌면 다른 차로 본다.
  /// 폰을 돌리면 옆에 선 작은 차 상자가 큰 차 상자로 이어져 서 있는 차에 "다가옵니다"가
  /// 나왔다(12/24 낮 7번 중 6번·밤 6번 중 5번 거짓, 추정). 녹화 재현(로컬 `train/vehicle_t247`, 저장소에 없음)에서
  /// 거짓은 한 번에 1.5~2.2배, 다가온 차는 1.06~1.34배였다. 오토바이·자전거에는 쓰지
  /// 않는다 — 진짜 다가온 스쿠터가 한 번에 1.5배 넘게 커졌다(12/14 17:07:43).
  static const maxCarStep = 1.5;

  /// 이만큼 안 보이면 트랙을 지운다. 추정값(검출 약 3~6회/초에서 몇 번 놓쳐도 이어지게).
  static const trackTtl = Duration(milliseconds: 1200);

  /// 커짐 규칙: 1초 안에 **높이**가 1.2배(= 넓이 1.44배) 이상(거리 약 17% 줄어듦, 추정값). T254(사용자
  /// 승인 2026-12-27): 종전 1.118은 12/26 경고 53건 중 서 있는 것이 19건. 1.2면 9건, 다가온
  /// 17건은 그대로(하루 판정표에 값만 대 봄). 1.25는 12/14 눈앞 오토바이를 놓쳐 쓰지 않음.
  /// T234(12/13 실기기): 넓이로 보면 옆으로 지나가거나 화면에 들어오는 차(가로만 늘어남)도
  /// 커짐이 돼 서 있을 때 29건이 울렸다(넓이 배율 11~16배까지). 다가오면 높이가 커진다.
  static const growWindow = Duration(seconds: 1);
  static const growRatio = 1.2;

  /// T234: 걷는 중에는 내가 다가가도 상자가 커진다(1.3 m/s로 10 m 앞 정지 차 1.15배,
  /// 4 m 앞 1.48배 — 핀홀 근사). 12/13 실기기에서 경고 72건 중 43건이 걷는 중(주차 스쿠터·
  /// 세운 자전거·주차 차). 걷는 중에는 두 규칙 모두 높이 1.5배 이상만. 추정값 — 실기기로 조정.
  static const walkGrowRatio = 1.5;

  /// T234: 상자가 화면 좌우 끝에 닿으면(잘린 상자) 커짐을 판정하지 않는다 — 화면에 들어오는
  /// 중인 차는 잘린 상자가 늘어나 보인다.
  static const edgeMargin = 0.01;

  /// 커짐 규칙의 최소 높이(화면 세로 비율) — 먼 차의 상자 흔들림을 거른다. 추정값.
  static const growMinHeight = 0.08;

  /// 가까움 규칙: 높이가 화면 35% 이상이고 1초 안 넓이가 [nearGrowRatio]배 이상 커짐
  /// (바로 앞을 지나는 버스). 사용자 결정 2026-12-11: 커지고 있을 때만 — 정지·주차한 큰
  /// 차가 4초마다 알리지 않게. 추정값.
  static const nearHeight = 0.35;

  /// 가까움 규칙의 최소 커짐: 높이 1.049배(= 넓이 1.10배, 거리 약 5% 줄어듦). 큰 상자는
  /// 흔들림이 작아 낮게 잡았다. 추정값.
  static const nearGrowRatio = 1.049;

  /// 같은 차(트랙)는 쪽이 바뀌어도, 다른 차라도 같은 종류·같은 쪽이면 이 간격에 한 번.
  static const cooldown = Duration(seconds: 4);

  /// 화면(세로) 가로 시야각(도). 추정값 — 초광각 0.6배 약 100°, 1배 약 65°.
  static const hfovUltraWide = 100.0;
  static const hfovNormal = 65.0;

  /// 차량 파악 모드를 켜는 횡단보도 상태(카메라 화면의 판정 라벨) — [VehicleMode].
  static const gateStates = {'approach', 'front', 'left', 'right', 'hold'};

  /// 상자 중심 x(0~1)를 시계 방향으로. 핀홀 카메라: 각 = atan((2x−1)·tan(시야/2)).
  static int clockFor(double cx, double hfovDeg) {
    final half = hfovDeg / 2 * math.pi / 180;
    final rel = math.atan((2 * cx - 1) * math.tan(half)) * 180 / math.pi;
    return clockOf(rel);
  }

  static String sideOf(int clock) =>
      clock == 12 ? 'front' : (clock >= 6 ? 'left' : 'right');

  final List<_Track> _tracks = [];
  final Map<String, DateTime> _lastAlert = {};

  void reset() {
    _tracks.clear();
    _lastAlert.clear();
  }

  /// 검출 한 번의 상자들로 트랙을 갱신하고, [gate]가 열려 있으면 알릴 것 하나를 돌려준다
  /// (차 > 오토바이 > 자전거, 같은 종류면 큰 것 먼저). 게이트가 닫혀도 추적은 계속한다.
  /// [walking]: 걷는 중(정지 아님)이면 [walkGrowRatio]를 쓴다.
  VehicleAlert? update(List<VehicleBox> boxes, DateTime now,
      {required bool gate, required double hfovDeg, bool walking = false}) {
    _tracks.removeWhere((t) => now.difference(t.lastSeen) > trackTtl);
    final used = <int>{};
    final pairs = <(double, _Track, int)>[];
    for (final t in _tracks) {
      for (var i = 0; i < boxes.length; i++) {
        final iou = boxIoU(t.box, boxes[i]);
        if (iou >= matchIoU && !_otherCar(t.box, boxes[i])) {
          pairs.add((iou, t, i));
        }
      }
    }
    pairs.sort((a, b) => b.$1.compareTo(a.$1));
    final matched = <_Track>{};
    final candidates = <(VehicleAlert, _Track)>[];
    for (final (_, t, i) in pairs) {
      if (matched.contains(t) || used.contains(i)) continue;
      matched.add(t);
      used.add(i);
      final a = _approach(t, boxes[i], now, hfovDeg, walking);
      if (a != null) candidates.add((a, t));
    }
    for (var i = 0; i < boxes.length; i++) {
      if (!used.contains(i)) _tracks.add(_Track(boxes[i], now));
    }
    if (!gate || candidates.isEmpty) return null;
    candidates.sort((a, b) => a.$1.kind.index != b.$1.kind.index
        ? a.$1.kind.index.compareTo(b.$1.kind.index)
        : b.$1.heightRatio.compareTo(a.$1.heightRatio));
    bool cooling(DateTime? last) =>
        last != null && now.difference(last) < cooldown;
    for (final (c, t) in candidates) {
      final key = '${c.kind.name}/${c.side}';
      if (cooling(t.alertedAt) || cooling(_lastAlert[key])) continue;
      t.alertedAt = now;
      _lastAlert[key] = now;
      return c;
    }
    return null;
  }

  /// T247: 자동차끼리 크기가 [maxCarStep]배 넘게 다르면 다른 차.
  static bool _otherCar(VehicleBox a, VehicleBox b) =>
      a.kind == VehicleKind.car &&
      b.kind == VehicleKind.car &&
      math.max(a.h, b.h) > maxCarStep * math.min(a.h, b.h);

  /// 트랙에 새 상자를 붙이고 다가옴 규칙을 본다.
  VehicleAlert? _approach(
      _Track t, VehicleBox box, DateTime now, double hfov, bool walking) {
    t.samples.removeWhere((s) => now.difference(s.t) > growWindow);
    final prev = t.samples.toList();
    t.box = box;
    t.samples.add(_Sample(now, box.area, box.h));
    final kind = box.kind;
    if (kind == null || prev.isEmpty) return null;
    if (box.x0 <= edgeMargin || box.x1 >= 1 - edgeMargin) return null;
    final minH = prev.map((s) => s.h).reduce(math.min);
    final minArea = prev.map((s) => s.area).reduce(math.min);
    if (minH <= 0 || minArea <= 0) return null;
    final g = box.h / minH;
    final grow = box.h >= growMinHeight && g >= (walking ? walkGrowRatio : growRatio);
    final near = box.h >= nearHeight && g >= (walking ? walkGrowRatio : nearGrowRatio);
    if (!grow && !near) return null;
    final clock = clockFor(box.cx, hfov);
    return VehicleAlert(
        kind, clock, sideOf(clock), box.area / minArea, box.h, g);
  }
}

/// T232(사용자 결정 2026-12-11 "횡단보도 인식 후 차량 진입 파악"): 차량 파악 모드.
/// 횡단보도 상태([VehicleApproach.gateStates])가 되면 켜고, 그 상태를 벗어난 뒤 [hold]
/// 동안 유지한 다음 끈다. 서 있기만 해서는 켜지 않는다. 검출기는 켜졌을 때만 돈다.
class VehicleMode {
  /// 대기 중 분류가 잠깐 none으로 흔들려도 끄지 않는 유지 시간. 추정값 — 실기기로 조정.
  static const hold = Duration(seconds: 10);

  /// T234: 걷는 중이면 이 시간 뒤 끈다 — 12/13 실기기에서 횡단보도를 건너 인도로 걸어가는
  /// 동안 10초 유지 때문에 주차 차에 울렸다. 추정값.
  static const walkHold = Duration(seconds: 3);

  bool _active = false;
  DateTime? _lastCrosswalkAt;

  bool get active => _active;

  /// 이번 프레임의 판정 상태로 모드를 갱신한다. 켜짐/꺼짐이 바뀌면 기록할 내용
  /// (`on`, `why`)을 돌려준다 — 켜짐 why = 켠 상태, 꺼짐 why = `timeout`.
  Map<String, Object?>? update(String state, DateTime now,
      {bool walking = false}) {
    if (VehicleApproach.gateStates.contains(state)) {
      _lastCrosswalkAt = now;
      if (_active) return null;
      _active = true;
      return {'on': true, 'why': state};
    }
    final last = _lastCrosswalkAt;
    if (!_active ||
        last == null ||
        now.difference(last) < (walking ? walkHold : hold)) {
      return null;
    }
    _active = false;
    return {'on': false, 'why': 'timeout', 'st': state};
  }

  /// 바로 끈다(설정 끔·설정 화면 재개). 켜져 있었으면 기록할 내용을 돌려준다.
  Map<String, Object?>? off(String why) {
    final was = _active;
    _active = false;
    _lastCrosswalkAt = null;
    return was ? {'on': false, 'why': why} : null;
  }
}

/// `veh` 기록용 1초 요약(검출마다 남기지 않는다). 좌표는 남기지 않는다.
class VehicleSummary {
  DateTime? _start;
  int _runs = 0;
  final Map<VehicleKind, int> _maxCount = {};
  double _maxH = 0;
  int _maxMs = 0;
  int _maxInf = 0;
  int _maxPre = 0;
  int _maxUi = 0;

  /// 검출 한 번을 더한다([ms] 전체, [infMs] 모델, [preMs] 전처리). 1초가 찼으면 기록할
  /// 내용을 돌려주고 비운다. `ui` = 전체 − 모델 = UI isolate를 막은 시간(전처리+출력 변환·디코드).
  Map<String, Object?>? add(
      List<VehicleBox> boxes, int ms, int infMs, int preMs, DateTime now) {
    _start ??= now;
    _runs++;
    final counts = <VehicleKind, int>{};
    for (final b in boxes) {
      final k = b.kind;
      if (k == null) continue;
      counts[k] = (counts[k] ?? 0) + 1;
      _maxH = math.max(_maxH, b.h);
    }
    counts.forEach((k, n) => _maxCount[k] = math.max(_maxCount[k] ?? 0, n));
    _maxMs = math.max(_maxMs, ms);
    _maxInf = math.max(_maxInf, infMs);
    _maxPre = math.max(_maxPre, preMs);
    _maxUi = math.max(_maxUi, ms - infMs);
    if (now.difference(_start!) < const Duration(seconds: 1)) return null;
    final out = <String, Object?>{
      'n': _runs,
      'car': _maxCount[VehicleKind.car] ?? 0,
      'moto': _maxCount[VehicleKind.motorcycle] ?? 0,
      'bike': _maxCount[VehicleKind.bicycle] ?? 0,
      'h': double.parse(_maxH.toStringAsFixed(3)),
      'ms': _maxMs,
      'inf': _maxInf,
      'pre': _maxPre,
      'ui': _maxUi,
    };
    _start = null;
    _runs = 0;
    _maxCount.clear();
    _maxH = 0;
    _maxMs = 0;
    _maxInf = 0;
    _maxPre = 0;
    _maxUi = 0;
    return out;
  }
}

/// 음성 문구. 차 "차가 다가옵니다, N시 방향" / "Car approaching, N o'clock".
String vehicleMessage(VehicleKind kind, int clock, AppLanguage lang) {
  final ko = lang == AppLanguage.ko;
  final name = switch (kind) {
    VehicleKind.car => ko ? '차량' : 'Car',
    VehicleKind.motorcycle => ko ? '오토바이' : 'Motorcycle',
    VehicleKind.bicycle => ko ? '자전거' : 'Bicycle',
  };
  final where = clockPhrase(clock, lang);
  return ko ? '$name $clock시 접근' : '$name approaching, $where';
}
