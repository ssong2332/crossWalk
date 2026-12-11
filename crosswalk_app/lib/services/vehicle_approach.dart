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

/// 알림 한 건. [areaRatio]는 커짐 규칙으로 잡혔을 때 1초 안 넓이 배율(가까움 규칙이면 null).
class VehicleAlert {
  const VehicleAlert(
      this.kind, this.clock, this.side, this.areaRatio, this.heightRatio);

  final VehicleKind kind;
  final int clock;

  /// 쿨다운의 "같은 쪽": 12시 = front, 그 왼쪽 = left, 오른쪽 = right.
  final String side;
  final double? areaRatio;
  final double heightRatio;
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
  DateTime get lastSeen => samples.last.t;
}

class VehicleApproach {
  /// 직전 상자와 같은 차로 볼 IoU(탐욕 매칭). 추정값 — 실기기로 조정.
  static const matchIoU = 0.2;

  /// 이만큼 안 보이면 트랙을 지운다. 추정값(검출 약 3~6회/초에서 몇 번 놓쳐도 이어지게).
  static const trackTtl = Duration(milliseconds: 1200);

  /// 커짐 규칙: 1초 안에 넓이가 1.25배 이상(거리 약 11% 줄어듦에 해당, 추정값).
  static const growWindow = Duration(seconds: 1);
  static const growRatio = 1.25;

  /// 커짐 규칙의 최소 높이(화면 세로 비율) — 먼 차의 상자 흔들림을 거른다. 추정값.
  static const growMinHeight = 0.08;

  /// 가까움 규칙: 높이가 화면 35% 이상이고 직전보다 작아지지 않음(바로 앞을 지나는 버스). 추정값.
  static const nearHeight = 0.35;

  /// 같은 종류·같은 쪽은 이 간격에 한 번.
  static const cooldown = Duration(seconds: 4);

  /// 화면(세로) 가로 시야각(도). 추정값 — 초광각 0.6배 약 100°, 1배 약 65°.
  static const hfovUltraWide = 100.0;
  static const hfovNormal = 65.0;

  /// 알림을 내는 횡단보도 상태(카메라 화면의 판정 라벨). 그냥 걷는 중엔 말하지 않는다
  /// (주차 차 소음 방지) — 이 상태이거나 서 있을 때만.
  static const gateStates = {'approach', 'front', 'left', 'right', 'hold'};

  static bool gateOpen(String state, bool still) =>
      still || gateStates.contains(state);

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
  VehicleAlert? update(List<VehicleBox> boxes, DateTime now,
      {required bool gate, required double hfovDeg}) {
    _tracks.removeWhere((t) => now.difference(t.lastSeen) > trackTtl);
    final used = <int>{};
    final pairs = <(double, _Track, int)>[];
    for (final t in _tracks) {
      for (var i = 0; i < boxes.length; i++) {
        final iou = boxIoU(t.box, boxes[i]);
        if (iou >= matchIoU) pairs.add((iou, t, i));
      }
    }
    pairs.sort((a, b) => b.$1.compareTo(a.$1));
    final matched = <_Track>{};
    final candidates = <VehicleAlert>[];
    for (final (_, t, i) in pairs) {
      if (matched.contains(t) || used.contains(i)) continue;
      matched.add(t);
      used.add(i);
      final a = _approach(t, boxes[i], now, hfovDeg);
      if (a != null) candidates.add(a);
    }
    for (var i = 0; i < boxes.length; i++) {
      if (!used.contains(i)) _tracks.add(_Track(boxes[i], now));
    }
    if (!gate || candidates.isEmpty) return null;
    candidates.sort((a, b) => a.kind.index != b.kind.index
        ? a.kind.index.compareTo(b.kind.index)
        : b.heightRatio.compareTo(a.heightRatio));
    for (final c in candidates) {
      final key = '${c.kind.name}/${c.side}';
      final last = _lastAlert[key];
      if (last != null && now.difference(last) < cooldown) continue;
      _lastAlert[key] = now;
      return c;
    }
    return null;
  }

  /// 트랙에 새 상자를 붙이고 다가옴 규칙을 본다.
  VehicleAlert? _approach(_Track t, VehicleBox box, DateTime now, double hfov) {
    final prev = t.samples.last;
    t.samples.removeWhere((s) => now.difference(s.t) > growWindow);
    final minArea =
        t.samples.isEmpty ? null : t.samples.map((s) => s.area).reduce(math.min);
    t.box = box;
    t.samples.add(_Sample(now, box.area, box.h));
    final kind = box.kind;
    if (kind == null) return null;
    double? ratio;
    if (box.h >= growMinHeight && minArea != null && minArea > 0) {
      final r = box.area / minArea;
      if (r >= growRatio) ratio = r;
    }
    final near = box.h >= nearHeight && box.h >= prev.h;
    if (ratio == null && !near) return null;
    final clock = clockFor(box.cx, hfov);
    return VehicleAlert(kind, clock, sideOf(clock), ratio, box.h);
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
    VehicleKind.car => ko ? '차' : 'Car',
    VehicleKind.motorcycle => ko ? '오토바이' : 'Motorcycle',
    VehicleKind.bicycle => ko ? '자전거' : 'Bicycle',
  };
  final where = clockPhrase(clock, lang);
  return ko ? '$name가 다가옵니다, $where' : '$name approaching, $where';
}
