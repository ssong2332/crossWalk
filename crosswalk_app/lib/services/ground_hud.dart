import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'ground_path.dart';
import 'ground_projection.dart';
import 'ground_see.dart';
import 'route_nav.dart';
import 'surface_guide.dart';
import 'vehicle_approach.dart';

/// 화면 위 점. [x]·[y]는 똑바로 선 카메라 화면 0~1(왼쪽 위 원점).
typedef FramePoint = ({double x, double y});

/// 어느 순간의 폰 자세와 기억판([GroundSee]) 안의 자리.
///
/// [up]은 폰 좌표(오른쪽 x, 위 y, 화면 쪽 z)로 본 하늘 방향이다. 후면 카메라는 -z를
/// 보므로 이것만으로 숙임과 옆 기울기를 모두 안다.
@immutable
class GroundPose {
  GroundPose(this.up, this.at, this.heading, this.frameAspect) {
    // 카메라가 보는 쪽(-z)에서 위 성분을 빼면 몸 앞, 앞 x 위 = 오른쪽.
    final (x: ux, y: uy, z: uz) = up;
    final fx = uz * ux, fy = uz * uy, fz = uz * uz - 1;
    final m = math.max(math.sqrt(fx * fx + fy * fy + fz * fz), 1e-6);
    _f = (x: fx / m, y: fy / m, z: fz / m);
    _r = (
      x: _f.y * uz - _f.z * uy,
      y: _f.z * ux - _f.x * uz,
      z: _f.x * uy - _f.y * ux
    );
  }

  final ({double x, double y, double z}) up;
  final Vec at;
  final double heading;

  /// 똑바로 선 화면의 가로/세로.
  final double frameAspect;
  late final ({double x, double y, double z}) _f, _r;

  static const _lens = GroundProjection();

  /// 화면 긴 변의 반 화각 탄젠트. `camera` 패키지는 화각을 알려주지 않아
  /// [GroundProjection]의 가정(4:3의 짧은 변 51도)을 쓴다. 16:9·3:2는 짧은 변이
  /// 잘린 것으로 본다(추정).
  static final _tanLong =
      math.tan(_lens.fovWidthDegrees * math.pi / 360) * 4 / 3;

  /// 똑바로 들고 앞을 비추고 있나. 바닥만 보거나 하늘을 보거나 눕혔으면 false.
  bool get upright => up.z < 0.85 && up.z > -0.3 && up.x.abs() < 0.5 && up.y > 0;

  /// 바닥 좌표 [g]에서 [height]m 위의 점. 카메라 뒤면 null.
  FramePoint? project(Vec g, [double height = 0]) {
    final h = height - _lens.cameraHeightMeters;
    final z = _r.z * g.x + _f.z * g.y + up.z * h;
    if (z > -0.15) return null;
    final k = 0.5 / (-z * _tanLong);
    return (
      x: 0.5 + (_r.x * g.x + _f.x * g.y + up.x * h) * k / frameAspect,
      y: 0.5 - (_r.y * g.x + _f.y * g.y + up.y * h) * k
    );
  }

  /// 기억판의 점 → 이 순간의 바닥 좌표.
  Vec toBody(Vec board) => toGround(board - at, heading);
}

/// 노면 모델 결과 한 장: 칸마다 종류와 바닥일 확률(배경이 아닐 확률).
class GroundMask {
  GroundMask(this.kinds, this.ground, this.pose);

  static const size = 112;
  final Uint8List kinds;
  final Float32List ground;
  final GroundPose pose;

  /// 모델 출력 로짓 `[클래스][세로][가로]`에서 [size]x[size]로 솎아 읽는다.
  static GroundMask fromLogits(List logits, GroundPose pose) {
    final h = (logits[0] as List).length;
    final w = ((logits[0] as List)[0] as List).length;
    final kinds = Uint8List(size * size), ground = Float32List(size * size);
    for (var y = 0; y < size; y++) {
      final rows = [for (final c in logits) (c as List)[y * h ~/ size] as List];
      for (var x = 0; x < size; x++) {
        final px = x * w ~/ size;
        final bg = (rows[0][px] as num).toDouble();
        var best = 0;
        var bestV = bg;
        var others = 0.0;
        for (var c = 1; c < rows.length; c++) {
          final v = (rows[c][px] as num).toDouble();
          others += math.exp(v - bg);
          if (v > bestV) {
            bestV = v;
            best = c;
          }
        }
        kinds[y * size + x] = kindOf(best);
        ground[y * size + x] = others.isFinite ? others / (1 + others) : 1;
      }
    }
    return GroundMask(kinds, ground, pose);
  }

  /// 모델 클래스 → 걸을 수 있나.
  static int kindOf(int cls) => switch (cls) {
        SurfaceClass.sidewalk ||
        SurfaceClass.linear ||
        SurfaceClass.dot ||
        SurfaceClass.manholeGrating =>
          GroundKind.walk,
        SurfaceClass.road || SurfaceClass.crosswalk => GroundKind.road,
        _ => GroundKind.block,
      };

  static int _px(double v) => (v * size).floor();
  static bool _inside(FramePoint p) =>
      p.x >= 0 && p.x < 1 && p.y >= 0 && p.y < 1;

  /// 몸 앞 바닥 칸([GroundSee])의 종류. 화면 밖 칸은 모름.
  Uint8List cells() {
    final out = Uint8List(GroundSee.nx * GroundSee.ny);
    for (var iy = 0; iy < GroundSee.ny; iy++) {
      for (var ix = 0; ix < GroundSee.nx; ix++) {
        final p = pose.project(Vec((ix + 0.5 - GroundSee.nx / 2) * GroundSee.cell,
            (iy + 0.5) * GroundSee.cell));
        if (p == null || !_inside(p)) continue;
        out[iy * GroundSee.nx + ix] = kinds[_px(p.y) * size + _px(p.x)];
      }
    }
    return out;
  }

  /// 화면 자리 [p]가 바닥일 확률(네 칸을 섞은 값). 화면 밖이면 null.
  double? groundAt(FramePoint p) {
    if (!_inside(p)) return null;
    final x = (p.x * size - 0.5).clamp(0.0, size - 1.0);
    final y = (p.y * size - 0.5).clamp(0.0, size - 1.0);
    final x0 = x.floor(), y0 = y.floor();
    final x1 = math.min(x0 + 1, size - 1), y1 = math.min(y0 + 1, size - 1);
    double row(int r) =>
        ground[r * size + x0] +
        (ground[r * size + x1] - ground[r * size + x0]) * (x - x0);
    return row(y0) + (row(y1) - row(y0)) * (y - y0);
  }
}

/// 한 화면에 그릴 것.
class GroundFrame {
  const GroundFrame(this.pose, this.line, this.ghostIndex, this.dest,
      this.alpha, this._hud);

  final GroundPose pose;

  /// 지금 몸 기준 길(바닥 좌표, [kPathStepM] 간격).
  final List<Vec> line;

  /// 이 번호부터는 다음 횡단보도 너머.
  final double ghostIndex;
  final bool dest;
  final double alpha;
  final GroundHud _hud;

  /// 바닥 점 [g]가 사람·차·건물에 가려지지 않은 정도(0~1).
  /// [lifted]: 바닥이 아니라 세워 그린 부분 — 상자 안이면 지운다.
  double visibility(Vec g, {bool lifted = false}) =>
      _hud._visibility(pose, g, lifted);
}

/// T246: 센서·위치·노면 모델 결과를 모아 화면에 그릴 길을 낸다. 플러그인을 직접 쓰지
/// 않는다 — 카메라 화면이 값을 넣어 준다.
///
/// 노면 모델 결과가 올 때(초당 약 3번)만 길을 다시 정하고, 그 사이에는 자이로와 걷는
/// 속도로 움직인다.
class GroundHud {
  GroundHud({GroundSee? see}) : _see = see ?? GroundSee();

  GroundSee _see;

  /// 나침반의 치우친 오차(도). 표본 퍼짐에는 안 잡힌다(추정).
  static const _headingSd = 10.0;

  /// 인식이 기억과 이만큼 어긋나면 숨기고, 이만큼 돌아오면 다시 그린다. 시뮬레이터
  /// 거리에서 틀린 칸 14%면 약 0.19, 29%면 0.31, 49%면 0.36이었고 길이 지도만 쓸
  /// 때보다 나빠진 것은 49%다. 늘 같은 곳을 똑같이 틀리는 인식은 잡지 못한다.
  static const _clashHide = 0.33;
  static const _clashShow = 0.28;

  /// 노면 결과가 이보다 늦으면 숨긴다.
  static const _maskTtl = Duration(milliseconds: 1500);
  static const _boxTtl = Duration(milliseconds: 1000);

  /// T257: 나침반·노면 인식이 잠깐 흔들리면 바로 끄지 않고, 마지막으로 믿은 길을 자이로로
  /// 이만큼만 이어 그린다(점점 흐리게). 12/26에는 켜진 뒤 중앙 0.6초 만에 꺼졌고 나침반으로
  /// 꺼진 시간의 중앙이 1.05초였다. 그 기록에 대 보면 1초로는 켜짐 중앙 2.2초,
  /// 1.5초로는 3.5초다. 길수록 틀린 방향을 오래 그릴 수 있어 더 늘리지 않는다.
  static const holdFor = Duration(milliseconds: 1500);
  /// 카메라와 지도가 어긋난 것(`apart`·`branch`)과 앞에 걸을 바닥이 없는 것(`floor`)은 바로 지운다.
  static const _holdable = {'compass', 'surface', 'surface_old'};

  /// 빨간 바닥 신호등이 보인 뒤 이만큼은 그리지 않는다. 카메라가 횡단보도를 못 알아본
  /// 빨간불 앞에서 길이 횡단보도 위로 이어지지 않게 한다(12/26 틀린 그림 10장 중 6장).
  static const _redFor = Duration(seconds: 3);

  /// 걷는데 위치가 이만큼 안 오면 숨긴다.
  static const _fixTtl = Duration(seconds: 10);

  ({double x, double y, double z})? _up;
  DateTime? _gyroAt, _accAt, _movedAt, _stepAt, _drawnAt;
  final _compass = <double>[];
  GroundRoute? _route;
  Vec? _est;
  double _acc = 99, _speed = 0;
  DateTime? _fixAt;
  double _fwd = 0, _alpha = 0;
  bool _started = false, _shaky = false;
  List<Vec> _shown = const [];
  double _ghost = double.infinity, _planAlpha = 1;
  bool _dest = false;
  GroundMask? _mask;
  DateTime? _maskAt;
  GroundPose? _boxPose;
  DateTime? _boxAt;
  List<VehicleBox> _boxes = const [];

  /// 지금 숨긴 까닭(기록용). 그리고 있으면 null.
  String? hideWhy = 'start';

  /// T257: 숨길 까닭이 생겼지만 [holdFor] 동안 이어 그리는 중이면 그 까닭(기록용).
  String? holdWhy;
  DateTime? _goodAt, _redAt;

  /// T257: 나침반 표본의 퍼짐(도, 기록용).
  double? get compassSpread => circularStats(_compass)?.spread;

  double get clash => _see.clash;

  /// T257(기록용): 지도 길·카메라 길이 향한 쪽(도), 카메라로 바로잡은 방위(도)와
  /// 자리(m, GPS에서 옮긴 거리)·그 퍼짐(m). 좌표는 없다.
  Map<String, Object?> get debugAim => {
        if (_see.mapDeg case final m?) 'map': m.round(),
        if (_see.camDeg case final c?) 'cam': c.round(),
        if (_started && _est != null) ...{
          'hfix': _see.headingFix.round(),
          'pfix': _see.pos.distanceTo(_est!).round(),
          'psd': _see.spread.round(),
        },
      };

  /// 가속도(m/s², 폰 좌표).
  void addAccel(double x, double y, double z, DateTime now) {
    final m = math.sqrt(x * x + y * y + z * z);
    if (m < 7 || m > 12.5) return; // 발 디딤·흔들림
    final u = _up;
    final last = _accAt;
    _accAt = now;
    if (u == null || last == null) {
      _up = (x: x / m, y: y / m, z: z / m);
      return;
    }
    // 자이로가 빠른 움직임을 맡고 가속도는 1초쯤에 걸쳐 흐름만 잡는다.
    final k = 1 - math.exp(-_seconds(last, now));
    _up = _unit(u.x + (x / m - u.x) * k, u.y + (y / m - u.y) * k,
        u.z + (z / m - u.z) * k);
  }

  /// 도는 속도(rad/s, 폰 좌표).
  void addGyro(double x, double y, double z, DateTime now) {
    final u = _up;
    final last = _gyroAt;
    _gyroAt = now;
    if (u == null || last == null) return;
    final dt = math.min(_seconds(last, now), 0.1);
    _see.move(0, 0, -(x * u.x + y * u.y + z * u.z) * dt * 180 / math.pi);
    // 하늘 방향은 그대로인데 폰이 돌았다: du/dt = u x ω.
    _up = _unit(u.x + (u.y * z - u.z * y) * dt, u.y + (u.z * x - u.x * z) * dt,
        u.z + (u.x * y - u.y * x) * dt);
  }

  /// 나침반 방위(도). 자이로로 잰 방향과의 차이만 모은다 — 몸을 돌리는 동안에도
  /// 퍼짐이 커지지 않는다.
  void addCompass(double heading) {
    _compass.add(normDeg(heading - _see.odoHeading));
    if (_compass.length > 15) _compass.removeAt(0);
  }

  /// 위치. 같은 값을 여러 번 넣어도 된다([at]이 새로울 때만 쓴다).
  void setFix(
      RouteGeometry geo, Vec me, double acc, double speed, DateTime at) {
    if (!identical(_route?.geo, geo)) {
      _route = GroundRoute(geo);
      _halt('route'); // 옛 경로의 길을 이어 그리지 않는다.
    }
    if (_fixAt == at) return;
    _fixAt = at;
    _est = me;
    _acc = acc;
    _speed = speed.clamp(0, 2.5);
  }

  /// 길 안내가 끝났거나 켜고 껐을 때.
  void clear() {
    _route = null;
    _est = null;
    _fixAt = null;
    _mask = null;
    _boxes = const [];
    _compass.clear();
    hideWhy = 'start';
    holdWhy = null;
    _started = false;
    _alpha = 0;
  }

  /// 지금 자세. 센서 값이 아직 없으면 null.
  GroundPose? poseNow(double frameAspect) {
    final u = _up;
    return u == null
        ? null
        : GroundPose(u, _see.odo, _see.odoHeading, frameAspect);
  }

  /// 빨간 바닥 신호등이 보였다 — 바로 지운다.
  void seeRed(DateTime now) {
    _redAt = now;
    _alpha = 0;
    _halt('red', keep: true);
  }

  /// 사람·차 상자. [pose]는 그 화면을 찍은 순간.
  void setBoxes(List<VehicleBox> boxes, GroundPose? pose, DateTime now) {
    _boxes = boxes;
    _boxPose = pose;
    _boxAt = now;
  }

  /// 노면 모델 결과가 왔다 — 길을 다시 정한다.
  void onMask(GroundMask mask, DateTime now, {required bool still}) {
    _advance(now, still);
    _mask = mask;
    _maskAt = now;
    final route = _route;
    final est = _est;
    final comp = circularStats(_compass);
    if (route == null || est == null) return _halt('route');
    if (comp == null || _compass.length < 5) return _halt('compass');
    if (!still && _seconds(_fixAt!, now) > _fixTtl.inSeconds) {
      return _halt('gps_old');
    }
    if (!mask.pose.upright) return _halt('pose');
    final heading = normDeg(_see.odoHeading + comp.mean);
    final last = _stepAt;
    if (!_started || last == null || _seconds(last, now) > 3) {
      _see.reset(est, _acc, _headingSd);
      _started = true;
    }
    final dt = last == null ? 0.3 : math.min(_seconds(last, now), 3.0);
    _stepAt = now;
    _see
      ..remember(mask.cells())
      ..survey()
      ..correct(route, est, heading, _acc, math.max(comp.spread, _headingSd), 0,
          _fwd, dt);
    _fwd = 0;
    _shaky = _see.clash > (_shaky ? _clashShow : _clashHide);
    final red = _redAt;
    if (red != null && now.difference(red) < _redFor) {
      return _halt('red', keep: true);
    }
    final p = _see.pick(route, est, heading, _acc, comp.spread);
    if (!p.visible) return _halt(p.hideWhy!, keep: true);
    if (_shaky) return _halt('surface', keep: true);
    // T257: 선의 바탕은 카메라가 본 바닥이고, 지도 길은 갈래만 고른다.
    final seen = _see.follow(p.line);
    if (seen.line == null) return _halt(seen.why!, keep: true);
    _shown = [for (final g in seen.line!) _see.toBoard(g)];
    _ghost = p.ghost / kPathStepM;
    _dest = p.dest;
    _planAlpha = p.alpha;
    _goodAt = now;
    holdWhy = null;
    hideWhy = null;
  }

  /// 그리지 않는다. [keep]이면 모아 둔 자리는 버리지 않는다. T257: 그리던 중에 잠깐
  /// 흔들린 것이면 [holdFor]까지는 이어 그린다([frame]이 끝낸다).
  void _halt(String why, {bool keep = false}) {
    if (hideWhy == null && _holdable.contains(why) && !_heldTooLong(_maskAt!)) {
      holdWhy = why;
      return;
    }
    hideWhy = why;
    holdWhy = null;
    if (!keep) _started = false;
  }

  bool _heldTooLong(DateTime now) => now.difference(_goodAt!) >= holdFor;

  /// 지난번 뒤로 걸은 만큼 옮긴다. 걸음 센서 대신 GPS 속도와 '서 있음' 판단을 쓴다.
  void _advance(DateTime now, bool still) {
    final last = _movedAt;
    _movedAt = now;
    final fix = _fixAt;
    if (last == null || fix == null || still) return;
    if (_seconds(fix, now) > _fixTtl.inSeconds) return;
    final d = _speed * math.min(_seconds(last, now), 0.5);
    if (d <= 0) return;
    _see.move(0, d, 0);
    _fwd += d;
    final comp = circularStats(_compass);
    if (comp == null) return;
    final step = Vec(0, d);
    final h = _see.odoHeading + comp.mean;
    _est = _est! + fromGround(step, h);
    _see.pos += fromGround(step, h + _see.headingFix);
  }

  /// 화면을 그릴 때마다. 그릴 것이 없으면 null.
  GroundFrame? frame(DateTime now, double frameAspect,
      {required bool still, required bool allowed}) {
    _advance(now, still);
    final pose = poseNow(frameAspect);
    final maskAt = _maskAt;
    final fresh = maskAt != null && now.difference(maskAt) < _maskTtl;
    if (hideWhy == null) {
      if (!fresh) holdWhy = 'surface_old';
      if (holdWhy != null && _heldTooLong(now)) {
        hideWhy = holdWhy;
        holdWhy = null;
      }
    }
    final held = holdWhy == null
        ? 0.0
        : _seconds(_goodAt!, now) * 1000 / holdFor.inMilliseconds;
    final on = allowed && hideWhy == null && pose != null && pose.upright;
    final last = _drawnAt;
    _drawnAt = now;
    final dt = last == null ? 0.0 : math.min(_seconds(last, now), 0.1);
    // 횡단보도 안내가 시작되면 바로 비킨다. 나머지는 서서히 나타나고 사라진다.
    _alpha = allowed ? (_alpha + (on ? dt : -dt) / 0.3).clamp(0.0, 1.0) : 0;
    if (_alpha == 0 || pose == null || _shown.length < 3) return null;
    final line = <Vec>[];
    var dropped = 0;
    for (final b in _shown) {
      final g = pose.toBody(b);
      // 지나온 부분은 버린다.
      if (line.isEmpty && g.y < kPathNearM) {
        dropped++;
        continue;
      }
      line.add(g);
    }
    if (line.length < 3) return null;
    return GroundFrame(
        pose, line, _ghost - dropped, _dest,
        _alpha * _planAlpha * (1 - 0.5 * held), this);
  }

  double _visibility(GroundPose pose, Vec g, bool lifted) {
    final mask = _mask;
    if (mask == null) return 0;
    final board = pose.at + fromGround(g, pose.heading);
    // 인식한 순간의 화면에서 그 바닥 자리를 찾는다. 그때 화면 밖이었으면 모르므로 그린다.
    final p = mask.pose.project(mask.pose.toBody(board));
    final ground = p == null ? null : mask.groundAt(p);
    if (ground == null) return 1;
    if (_boxed(board)) {
      return lifted ? 0 : ((ground - 0.85) / 0.1).clamp(0.0, 1.0);
    }
    return ((ground - 0.35) / 0.3).clamp(0.0, 1.0);
  }

  bool _boxed(Vec board) {
    final at = _boxAt, pose = _boxPose, now = _drawnAt;
    if (at == null || pose == null || now == null || _boxes.isEmpty) return false;
    if (now.difference(at) > _boxTtl) return false;
    final p = pose.project(pose.toBody(board));
    return p != null &&
        _boxes.any(
            (b) => p.x >= b.x0 && p.x <= b.x1 && p.y >= b.y0 && p.y <= b.y1);
  }

  static double _seconds(DateTime a, DateTime b) =>
      b.difference(a).inMicroseconds / 1e6;

  static ({double x, double y, double z}) _unit(double x, double y, double z) {
    final m = math.max(math.sqrt(x * x + y * y + z * z), 1e-6);
    return (x: x / m, y: y / m, z: z / m);
  }
}
