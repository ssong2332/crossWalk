import 'dart:math' as math;

import 'route_nav.dart';

/// T246: 카메라 노면 위에 그릴 길 — 발 앞에서 시작해 코너를 돌아 다음 길까지 끊기지
/// 않는 선 하나를 만든다. 플러그인·화면에 의존하지 않는 순수 계산이다.
///
/// 좌표 두 가지:
/// - 지도: [LocalFrame](x 동쪽, y 북쪽, m). 방위는 진북 0 · 시계방향 +.
/// - 바닥: 내 몸 기준(x 오른쪽, y 앞, m). 원점은 발.
typedef Vec = math.Point<double>;

/// 길이 시작하는 앞 거리(m).
const double kPathNearM = 0.9;

/// 보여 주는 길이(m).
const double kPathFarM = 40;

/// 선의 점 간격(m).
const double kPathStepM = 0.25;

/// 나침반 퍼짐이 이보다 크면 그리지 않는다(도). T257 전에는 15로 더 엄격했다 — 이제 선은
/// 카메라가 본 바닥을 따르고 나침반은 갈래만 고르므로 미니맵과 같은 값을 쓴다.
const double kPathMaxSpreadDeg = kCompassMaxSpreadDeg;

/// 발 앞에서 경로로 합쳐지는 거리(m).
const double _joinM = 3.5;

/// 모서리를 둥글리는 창의 반폭(m).
const double _roundM = 1.25;

/// 이 안이면 그 길을 보고 있다고 친다(도).
const double _alignDeg = 35;

const double _rad = math.pi / 180;

/// 바닥 좌표 → 지도 방향(이동은 더하지 않는다).
Vec fromGround(Vec g, double heading) {
  final c = math.cos(heading * _rad), s = math.sin(heading * _rad);
  return Vec(c * g.x + s * g.y, -s * g.x + c * g.y);
}

/// 지도 방향 벡터 → 바닥 좌표.
Vec toGround(Vec v, double heading) {
  final c = math.cos(heading * _rad), s = math.sin(heading * _rad);
  return Vec(c * v.x - s * v.y, s * v.x + c * v.y);
}

Vec lerpVec(Vec a, Vec b, double t) =>
    Vec(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);

/// 길이 1로. 너무 짧으면 (0, 0).
Vec unitVec(Vec v) {
  final m = v.magnitude;
  return m < 1e-9 ? const Vec(0, 0) : Vec(v.x / m, v.y / m);
}

/// 가는 방향 [d]의 오른쪽.
Vec rightOf(Vec d) => Vec(d.y, -d.x);

double smoothstep(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

Vec closestOnSegment(Vec p, Vec a, Vec b) {
  final d = b - a;
  final l2 = d.x * d.x + d.y * d.y;
  if (l2 == 0) return a;
  return lerpVec(
      a, b, (((p.x - a.x) * d.x + (p.y - a.y) * d.y) / l2).clamp(0.0, 1.0));
}

double _bearing(Vec g) => math.atan2(g.x, g.y) / _rad;

/// 이번에 그릴 길.
class GroundPlan {
  const GroundPlan(this.line,
      {this.ghost = double.infinity,
      this.dest = false,
      this.alpha = 1,
      this.hideWhy});

  /// 그리지 않는다. 까닭은 기록에 남긴다.
  const GroundPlan.hide(String why) : this(const [], alpha: 0, hideWhy: why);

  /// 바닥 좌표, [kPathStepM] 간격.
  final List<Vec> line;

  /// 선을 따라 이 거리(m)부터는 다음 횡단보도 너머 — '아직 가지 말 길'로 흐리게 그린다.
  final double ghost;

  /// 선 끝이 목적지다.
  final bool dest;
  final double alpha;
  final String? hideWhy;

  bool get visible => hideWhy == null;
}

/// 경로 하나(안내 중에는 바뀌지 않는다)에서 미리 뽑아 둔 것.
class GroundRoute {
  GroundRoute(this.geo) {
    // 4m 앞뒤 방향이 35도 넘게 바뀌는 곳 가운데 가장 크게 꺾이는 자리.
    var bestS = 0.0, bestA = 0.0;
    for (var s = 4.0; s < geo.length - 4; s += 0.5) {
      final a = angleDiff(_dirDeg(s, s + 4), _dirDeg(s - 4, s)).abs();
      if (a > _alignDeg) {
        if (a > bestA) {
          bestS = s;
          bestA = a;
        }
      } else if (bestA != 0) {
        turns.add(bestS);
        bestA = 0;
      }
    }
    for (var s = 0.0; s <= geo.length; s += kPathStepM) {
      table.add(at(s));
    }
    for (var i = 0; i < table.length; i++) {
      dirs.add(unitVec(table[math.min(i + 2, table.length - 1)] -
          table[math.max(i - 2, 0)]));
    }
  }

  final RouteGeometry geo;

  /// 크게 꺾이는 곳의 진행 거리(m).
  final turns = <double>[];

  /// 경로를 [kPathStepM]마다 찍은 점과 그 자리의 길 방향(지도).
  final table = <Vec>[];
  final dirs = <Vec>[];

  /// 횡단보도 시작의 진행 거리. 티맵 안내점에는 끝이 없다.
  late final crossings = [
    for (final g in geo.guides)
      if (isCrosswalkType(g.turnType)) g.s
  ];

  double _dirDeg(double a, double b) => _bearing(at(b) - at(a));

  /// [RouteGeometry.pointAt]과 같은 값. 한 번에 수십 번 부르므로 이분 탐색으로 찾는다.
  Vec at(double s) {
    final pts = geo.pts, cum = geo.cum;
    if (pts.length < 2) return geo.pointAt(s);
    var lo = 0, hi = pts.length - 2;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (cum[mid] <= s) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final seg = cum[lo + 1] - cum[lo];
    return lerpVec(pts[lo], pts[lo + 1],
        seg <= 0 ? 0.0 : ((s - cum[lo]) / seg).clamp(0.0, 1.0));
  }

  /// [pos] 지도 위 내 자리, [heading] 몸 방위(도), [acc] 자리 오차(m, 68%),
  /// [spread] 방위 퍼짐(도). [aside] 0이면 발이 길 위라고 보고, 1이면 길이 옆에 있는
  /// 만큼 옆으로 그린다(카메라로 자리를 바로잡았을 때).
  GroundPlan plan(Vec pos, double heading, double acc, double spread,
      [double aside = 0]) {
    if (geo.pts.length < 2) return const GroundPlan.hide('route');
    final fix = geo.locate(pos);
    if (fix.d > kOffRouteM) return const GroundPlan.hide('off_route');
    if (acc > kOffRouteMaxAccuracyM) return const GroundPlan.hide('gps');
    if (spread > kPathMaxSpreadDeg) return const GroundPlan.hide('compass');
    final alpha = (1 - 0.3 * math.max((acc - 8) / 17, (spread - 8) / 17))
        .clamp(0.7, 1.0);
    var s = fix.s;
    // 코너가 자리 오차 안이면 몸이 보는 쪽으로 코너 앞인지 뒤인지 정한다.
    double? turn;
    for (final t in turns) {
      if ((t - s).abs() < acc &&
          (turn == null || (t - s).abs() < (turn - s).abs())) {
        turn = t;
      }
    }
    if (turn != null) {
      final before = angleDiff(_dirDeg(turn - 6, turn - 1), heading).abs();
      final after = angleDiff(_dirDeg(turn + 1, turn + 6), heading).abs();
      if (after < _alignDeg && before > _alignDeg) {
        s = math.max(s, turn + 1.5);
      } else if (before < _alignDeg && after > _alignDeg) {
        s = math.min(s, turn - 1.5);
      }
    }
    // 발 앞에서 경로로 이어 붙인다. 길이 옆이면 화면에 들어오게 조금 앞으로 민다.
    var off = pos - at(fix.s);
    if (off.magnitude > 3) off = unitVec(off) * 3.0;
    final o = at(s) + off * aside;
    final rel = _bearing(toGround(at(s + 4) - o, heading));
    final raw = <Vec>[const Vec(0, kPathNearM)];
    if (rel.abs() > 125) {
      // 뒤로 돌기: 앞에서 돌아 내려오는 고리.
      final sg = rel < 0 ? -1.0 : 1.0;
      raw
        ..add(const Vec(0, 2.6))
        ..add(Vec(1.3 * sg, 2.6))
        ..add(Vec(1.3 * sg, 0.3));
      return GroundPlan(smoothLine(raw), alpha: alpha);
    }
    final push = Vec(0, 2.1 * (1 - math.cos(rel * _rad)));
    final join = toGround(at(s + _joinM) - o, heading) + push;
    raw.add(Vec(0, join.y.clamp(2.0, 2.6)));
    final end = math.min(s + kPathFarM, geo.length);
    for (var q = s + _joinM; q < end; q += 0.5) {
      raw.add(toGround(at(q) - o, heading) + push);
    }
    raw.add(toGround(at(end) - o, heading) + push);
    return GroundPlan(smoothLine(raw),
        ghost: math.max(_ghostAfter(s, acc) - kPathNearM, 0.6),
        dest: s + kPathFarM >= geo.length,
        alpha: alpha);
  }

  /// [s]에서 다음 횡단보도까지(오차만큼 일찍). 시작이 오차 안에서 뒤에 있으면 아직
  /// 안 건넌 것으로 본다 — 건넜다고 잘못 보는 쪽이 위험하다.
  double _ghostAfter(double s, double acc) {
    for (final c in crossings) {
      if (c > s - acc) return math.max(c - s - acc, 0);
    }
    return double.infinity;
  }
}

/// 고른 간격([kPathStepM])으로 다시 찍고 창 평균으로 모서리를 둥글린다.
List<Vec> smoothLine(List<Vec> raw) {
  var even = <Vec>[raw.first];
  var left = kPathStepM;
  for (var i = 1; i < raw.length; i++) {
    final d = raw[i].distanceTo(raw[i - 1]);
    var x = left;
    while (x <= d) {
      even.add(lerpVec(raw[i - 1], raw[i], x / d));
      x += kPathStepM;
    }
    left = x - d;
  }
  final w = (_roundM / kPathStepM).floor();
  for (var pass = 0; pass < 2; pass++) {
    // 두 번 하면 꺾인 자국 없이 둥글어진다. 양 끝은 창을 좁혀 제자리에 둔다.
    even = [
      for (var i = 0; i < even.length; i++)
        _mean(even, i, math.min(w, math.min(i, even.length - 1 - i)))
    ];
  }
  return even;
}

Vec _mean(List<Vec> v, int i, int k) {
  var x = 0.0, y = 0.0;
  for (var q = i - k; q <= i + k; q++) {
    x += v[q].x;
    y += v[q].y;
  }
  return Vec(x / (2 * k + 1), y / (2 * k + 1));
}
