import 'dart:math' as math;
import 'dart:typed_data';

import 'ground_path.dart';
import 'route_nav.dart';

/// 바닥 칸의 종류. 순서가 비용표의 번호다.
abstract final class GroundKind {
  static const none = 0;
  static const walk = 1;
  static const road = 2;
  static const block = 3;
}

/// T246: 카메라가 본 바닥(인도·차도·막힘)으로 자리와 방향을 바로잡고([correct]), T257부터는
/// 카메라가 본 바닥을 따라 길을 잇는다([follow]). 순수 계산이다.
///
/// 순서: [move](움직일 때마다) → [remember] → [survey] → [correct] → [pick] → [follow].
/// 숫자는 시뮬레이터 거리와 실제 거리 사진 28장으로 정했다. 폰에서는 재지 않았다.
class GroundSee {
  GroundSee([int seed = 7]) : _rng = math.Random(seed);

  /// 몸 앞 바닥 칸: 한 변(m), 옆 -6~6m, 앞 0~14m.
  static const cell = 0.25;
  static const nx = 48;
  static const ny = 56;

  /// 기억판 한 변의 칸 수(32m, 2의 거듭제곱). 벗어나면 돌아가며 다시 쓴다.
  static const _n = 128;

  /// 자리 후보 수.
  static const _pn = 180;

  final math.Random _rng;
  final _mem = Float64List(_n * _n * 3);
  final _ownX = Int32List(_n * _n);
  final _ownY = Int32List(_n * _n);
  final _own = Uint8List(_n * _n);

  /// 기억판 안의 내 자리(m)와 방위(도).
  Vec odo = const Vec(0, 0);
  double odoHeading = 0;

  /// 바로잡은 자리(지도)와 방위 보정(도), 후보들이 흩어진 정도(m).
  Vec pos = const Vec(0, 0);
  double headingFix = 0;
  double spread = 99;

  /// 새로 본 칸이 기억과 다른 비율(0~1, 천천히 평균). 인식이 흔들리면 커진다.
  double clash = 0;

  List<Vec> _ps = [];
  List<double> _ph = [];
  final _pw = Float64List(_pn);
  final _loc = Uint8List(nx * ny);
  final _cost = Float64List(nx * ny);

  /// 칸마다 가장 가까운 차도·막힘까지 거리(m). [survey]가 채운다.
  final _dist = Float64List(nx * ny);

  /// T257(기록용): 마지막 [follow]에서 지도 길과 카메라 길이 5m 앞에서 향한 쪽(도).
  double? mapDeg, camDeg;
  List<Vec> _last = [];
  int _choice = 0;
  final _slow = Float64List(4);

  /// 자리를 새로 잡는다. [acc]는 GPS 정확도(68% 반경 m), [headingSd]는 방위 오차(도).
  void reset(Vec est, double acc, double headingSd) {
    _own.fillRange(0, _own.length, 0);
    _ps = [
      for (var i = 0; i < _pn; i++)
        est + Vec(_gauss(), _gauss()) * (acc / 1.515)
    ];
    _ph = [for (var i = 0; i < _pn; i++) _gauss() * headingSd];
    _pw.fillRange(0, _pn, 1 / _pn);
    pos = est;
    headingFix = 0;
    spread = acc;
    clash = 0;
    _last = [];
    _choice = 0;
    _slow.fillRange(0, 4, 0);
  }

  double _gauss() =>
      math.sqrt(-2 * math.log(1 - _rng.nextDouble())) *
      math.cos(2 * math.pi * _rng.nextDouble());

  /// [right]·[fwd] 움직인 거리(m), [turn] 돈 각도(도, 시계방향 +).
  void move(double right, double fwd, double turn) {
    odo += fromGround(Vec(right, fwd), odoHeading + turn * 0.5);
    odoHeading = angleDiff(odoHeading + turn, 0);
  }

  Vec toBoard(Vec g) => odo + fromGround(g, odoHeading);
  Vec fromBoard(Vec b) => toGround(b - odo, odoHeading);

  static int _slot(int cx, int cy) => (cx & (_n - 1)) + (cy & (_n - 1)) * _n;

  /// [kinds]: 몸 앞 [nx]x[ny]칸의 종류. 새로 본 것을 기억판에 더한다.
  void remember(Uint8List kinds) {
    var known = 0, differ = 0;
    for (var iy = 0; iy < ny; iy++) {
      for (var ix = 0; ix < nx; ix++) {
        final k = kinds[iy * nx + ix];
        if (k == GroundKind.none) continue;
        final q = toBoard(_center(ix, iy));
        final before = _look(q);
        if (before != GroundKind.none) {
          known++;
          if (before != k) differ++;
        }
        final cx = (q.x / cell).floor(), cy = (q.y / cell).floor();
        final i = _slot(cx, cy);
        if (_own[i] == 0 || _ownX[i] != cx || _ownY[i] != cy) {
          _own[i] = 1;
          _ownX[i] = cx;
          _ownY[i] = cy;
          _mem.fillRange(i * 3, i * 3 + 3, 0);
        }
        // 앞서 바닥으로 본 곳이 막혀 보이면 사람·차가 잠깐 가린 것 → 약하게.
        final wasGround = 0.86 * (_mem[i * 3] + _mem[i * 3 + 1]) > 1;
        for (var m = 0; m < 3; m++) {
          _mem[i * 3 + m] *= 0.86;
        }
        _mem[i * 3 + k - 1] += k == GroundKind.block && wasGround ? 0.35 : 1;
      }
    }
    if (known > 50) clash += (differ / known - clash) * 0.2;
  }

  static Vec _center(int ix, int iy) =>
      Vec((ix + 0.5 - nx / 2) * cell, (iy + 0.5) * cell);

  /// 기억판 자리 [q]의 종류.
  int _look(Vec q) {
    final cx = (q.x / cell).floor(), cy = (q.y / cell).floor();
    final i = _slot(cx, cy);
    if (_own[i] == 0 || _ownX[i] != cx || _ownY[i] != cy) {
      return GroundKind.none;
    }
    final a = _mem[i * 3], b = _mem[i * 3 + 1], c = _mem[i * 3 + 2];
    if (a + b + c < 0.8) return GroundKind.none;
    if (a >= b && a >= c) return GroundKind.walk;
    return b >= c ? GroundKind.road : GroundKind.block;
  }

  /// 자리 후보마다 "내가 여기라면 앞길이 걸을 수 있는 바닥에 놓이나"를 따져 추린다
  /// (입자 필터). [est]·[heading]은 GPS·나침반 값, [right]·[fwd]·[dt]는 지난번 뒤로
  /// 움직인 거리(m)와 시간(초).
  void correct(GroundRoute route, Vec est, double heading, double acc,
      double headingSd, double right, double fwd, double dt) {
    final sg = math.max(acc / 1.515, 0.8), sh = math.max(headingSd, 1.0);
    // GPS·나침반 오차는 천천히 떠다니므로 한 번에 조금씩만 믿는다.
    final pull = dt / 12;
    final tab = route.table, dirs = route.dirs;
    final last = tab.length - 1;
    final mid = (route.geo.locate(pos).s / kPathStepM).floor();
    final lo = math.max(mid - 100, 0), hi = math.min(mid + 100, tab.length);
    final lw = Float64List(_pn);
    var best = double.negativeInfinity;
    for (var i = 0; i < _pn; i++) {
      _ph[i] += _gauss() * 0.6;
      final h = heading + _ph[i];
      _ps[i] = _ps[i] +
          fromGround(Vec(right, fwd), h) * (1 + _gauss() * 0.08) +
          Vec(_gauss(), _gauss()) * 0.08;
      final q = _ps[i];
      // 1m 간격으로 찾고 그 둘레만 자세히.
      var n0 = math.min(lo, last);
      var bd = double.infinity;
      for (var j = lo; j < hi; j += 4) {
        final d = q.squaredDistanceTo(tab[j]);
        if (d < bd) {
          bd = d;
          n0 = j;
        }
      }
      for (var j = math.max(n0 - 3, 0), e = math.min(n0 + 4, last + 1);
          j < e;
          j++) {
        final d = q.squaredDistanceTo(tab[j]);
        if (d < bd) {
          bd = d;
          n0 = j;
        }
      }
      var w = -0.5 * q.squaredDistanceTo(est) / (sg * sg) * pull -
          0.5 * _ph[i] * _ph[i] / (sh * sh) * pull -
          0.5 * math.min(bd / 4, 9) * pull * 3; // 길을 따라 걷는 중
      if (fwd > 0.02) {
        // 걷는 쪽 = 그 자리의 길 방향.
        final t = toGround(dirs[math.min(n0 + 4, last)], h);
        final rel = math.atan2(t.x, t.y) * 180 / math.pi;
        w -= 0.5 * math.min(rel * rel / 625, 4) * pull * 3;
      }
      // 앞길 1~13m를 기억판에서 찾아본다.
      var sc = 0.0;
      for (var k = 4; k < 53 && n0 + k <= last; k += 4) {
        final d = dirs[n0 + k];
        final turned = d.x * dirs[n0].x + d.y * dirs[n0].y < 0.7;
        final side = rightOf(d) * 0.45;
        final c = tab[n0 + k] - q;
        final near = k < 32 ? 1.0 : 0.6;
        for (final p in [c + side, c - side]) {
          switch (_look(toBoard(toGround(p, h)))) {
            case GroundKind.walk:
              sc += (turned ? 0.7 : 1.0) * near;
            case GroundKind.road:
              sc += (turned ? 0.5 : -0.5) * near;
            case GroundKind.block:
              sc -= k < 32 ? 1.3 : 0.8;
          }
        }
      }
      w += sc * 0.15;
      lw[i] = w;
      best = math.max(best, w);
    }
    var sum = 0.0;
    for (var i = 0; i < _pn; i++) {
      _pw[i] *= math.exp(lw[i] - best);
      sum += _pw[i];
    }
    if (!(sum > 0)) {
      reset(est, acc, headingSd);
      return;
    }
    var mx = 0.0, my = 0.0, mh = 0.0, n2 = 0.0;
    for (var i = 0; i < _pn; i++) {
      final w = _pw[i] /= sum;
      mx += _ps[i].x * w;
      my += _ps[i].y * w;
      mh += _ph[i] * w;
      n2 += w * w;
    }
    pos = Vec(mx, my);
    headingFix = mh;
    var va = 0.0;
    for (var i = 0; i < _pn; i++) {
      va += _ps[i].squaredDistanceTo(pos) * _pw[i];
    }
    spread = math.sqrt(va);
    if (1 / n2 < _pn * 0.5) _resample();
  }

  void _resample() {
    final ps = <Vec>[], ph = <double>[];
    var u = _rng.nextDouble() / _pn;
    var cu = _pw[0];
    var j = 0;
    for (var i = 0; i < _pn; i++) {
      while (u > cu && j < _pn - 1) {
        cu += _pw[++j];
      }
      ps.add(_ps[j]);
      ph.add(_ph[j]);
      u += 1 / _pn;
    }
    _ps = ps;
    _ph = ph;
    _pw.fillRange(0, _pn, 1 / _pn);
  }

  /// 모름·인도·차도·막힘. 모름이 싸면 길이 화면 밖으로 달아난다.
  static const _kindCost = [1.6, 0.0, 0.6, 1.6];

  /// 차도·막힌 곳에서 [_clearM]은 떨어지고 싶고, 붙으면 [_edgeCost]까지 문다.
  static const _clearM = 1.0;
  static const _edgeCost = 1.6;

  /// 기억판에서 몸 앞을 떼어 칸 비용을 만든다. [remember] 뒤에 한 번.
  void survey() {
    for (var iy = 0; iy < ny; iy++) {
      for (var ix = 0; ix < nx; ix++) {
        _loc[iy * nx + ix] = _look(toBoard(_center(ix, iy)));
      }
    }
    final d = _dist..fillRange(0, nx * ny, 9);
    for (var iy = 0; iy < ny; iy++) {
      for (var ix = 0; ix < nx; ix++) {
        if (_loc[iy * nx + ix] < GroundKind.road) continue;
        var n = 0; // 홀로 튄 칸은 무시한다(둘레 9칸 중 4칸 이상).
        for (var y = math.max(iy - 1, 0); y < math.min(iy + 2, ny); y++) {
          for (var x = math.max(ix - 1, 0); x < math.min(ix + 2, nx); x++) {
            if (_loc[y * nx + x] >= GroundKind.road) n++;
          }
        }
        if (n >= 4) d[iy * nx + ix] = 0;
      }
    }
    // 가장 가까운 차도·막힘까지 거리(두 번 훑기).
    void pass(int i, int row) {
      final side = math.min(d[i + (row < 0 ? -1 : 1)], d[i + row]) + cell;
      final diag = math.min(d[i + row - 1], d[i + row + 1]) + cell * 1.414;
      d[i] = math.min(d[i], math.min(side, diag));
    }

    for (var iy = 1; iy < ny; iy++) {
      for (var ix = 1; ix < nx - 1; ix++) {
        pass(iy * nx + ix, -nx);
      }
    }
    for (var iy = ny - 2; iy >= 0; iy--) {
      for (var ix = nx - 2; ix > 0; ix--) {
        pass(iy * nx + ix, nx);
      }
    }
    for (var i = 0; i < nx * ny; i++) {
      final e = math.max(1 - d[i] / _clearM, 0.0);
      _cost[i] = _kindCost[_loc[i]] + _edgeCost * e * e;
    }
  }

  /// 바닥 좌표의 칸 번호. 칸 밖이면 -1.
  static int cellOf(Vec g) {
    final x = (g.x / cell + nx / 2).floor(), y = (g.y / cell).floor();
    return x >= 0 && x < nx && y >= 0 && y < ny ? y * nx + x : -1;
  }

  /// 길이 본 바닥에 얼마나 안 맞나(0 좋음), 앞 1~10m. 여기서는 모름을 싸게 둔다 —
  /// 코너 너머는 아직 안 보이는 것이 당연해서, 비싸게 하면 꺾는 길을 고르지 않는다.
  double _misfit(List<Vec> line) {
    const cost = [0.35, 0.0, 0.5, 1.6];
    var c = 0.0;
    var n = 0;
    for (var i = 4; i < math.min(line.length - 1, 40); i += 2) {
      final m = rightOf(unitVec(line[i + 1] - line[i - 1])) * 0.35;
      for (final p in [line[i] + m, line[i] - m]) {
        final k = cellOf(p);
        c += cost[k < 0 ? GroundKind.none : _loc[k]];
        n++;
      }
    }
    return c / math.max(n, 1);
  }

  /// 후보 길(바로잡은 자리에서 옆으로 옮긴 정도 0·절반·전부, GPS 그대로) 가운데 본
  /// 바닥에 가장 잘 맞는 것. 바로잡은 자리가 틀렸을 때를 막는다.
  GroundPlan pick(GroundRoute route, Vec est, double heading, double acc,
      double headingSpread) {
    final gps = route.plan(est, heading, acc, headingSpread);
    if (!gps.visible) return gps;
    const handicap = [0.02, 0.0, 0.03, 0.12];
    final all = [
      for (final a in const [0.0, 0.5, 1.0])
        route.plan(pos, heading + headingFix, spread.clamp(1.0, acc + 1), 0, a),
      gps
    ];
    var b = 0;
    for (var i = 0; i < 4; i++) {
      final v = all[i].visible ? _misfit(all[i].line) + handicap[i] : 9.0;
      _slow[i] += (v - _slow[i]) * 0.25; // 1초쯤 지켜보고 바꾼다
      if (_slow[i] < _slow[b]) b = i;
    }
    if (!all[_choice].visible || _slow[b] < _slow[_choice] - 0.06) _choice = b;
    final p = all[_choice].visible ? all[_choice] : gps;
    return GroundPlan(p.line,
        ghost: math.min(p.ghost, gps.ghost), dest: p.dest, alpha: gps.alpha);
  }

  /// T257: 카메라가 본 바닥을 따라가는 앞 거리(줄 번호, 1~7m).
  static const _r0 = 4, _r1 = 28;

  /// 몸 앞 좌우 1.5m 안에서 걸을 수 있는 곳이 이보다 적으면 따라가지 않는다. 더 넓게 보면
  /// 기억판에 쌓인 옆 차도 때문에 좁은 인도에서 늘 못 그린다.
  static const _minWalk = 0.35;

  /// T257: 카메라가 본 걸을 수 있는 바닥을 따라 앞으로 잇는다([survey] 뒤에). [map]은
  /// 나침반으로 돌린 지도 길(지금 몸 기준)로, **어느 갈래인지 고르는 데만** 쓴다 — 걷는
  /// 중 나침반은 중앙 8도, 횡단보도 앞에서는 60도까지 틀려 선을 당기면 옆으로 샜다(12/26).
  ///
  /// | 카메라 길과 지도 길의 각도 차 | 결과 |
  /// |---|---|
  /// | 35도 이하 | 카메라 길 |
  /// | 35~60도 | 지도 쪽으로도 바닥이 이어지면(20도 안) 그 갈래, 아니면 `branch` |
  /// | 60도 초과 | `apart` |
  /// | 걸을 바닥이 적거나 앞이 막힘 | `floor` |
  ///
  /// 7m 너머는 지도 길을 카메라 길에 맞춰 돌려 잇는다. 못 정하면 까닭([why])만 준다.
  ({List<Vec>? line, String? why}) follow(List<Vec> map) {
    final want = aheadDeg(map);
    mapDeg = want;
    camDeg = null;
    if (want == null) return (line: map, why: null); // 목적지가 5m 안.
    var seen = 0, walk = 0;
    for (var iy = _r0; iy < _r1; iy++) {
      for (var ix = nx ~/ 2 - 6; ix < nx ~/ 2 + 6; ix++) {
        final k = _loc[iy * nx + ix];
        if (k != GroundKind.none) seen++;
        if (k == GroundKind.walk) walk++;
      }
    }
    if (seen < 60 || walk < seen * _minWalk) return (line: null, why: 'floor');
    var cam = _trace(null);
    if (cam == null) return (line: null, why: 'floor');
    camDeg = aheadDeg(cam);
    var off = angleDiff(want, camDeg!);
    if (off.abs() > 60) return (line: null, why: 'apart');
    if (off.abs() > 35) {
      cam = _trace(want);
      if (cam == null) return (line: null, why: 'branch');
      off = angleDiff(want, aheadDeg(cam)!);
      if (off.abs() > 20) return (line: null, why: 'branch');
    }
    final far = [for (final g in map) toGround(g, off)];
    final from = far.indexWhere((g) => g.magnitude >= cam!.last.magnitude);
    if (from >= 0) {
      final shift = cam.last - far[from];
      cam.addAll([for (final g in far.skip(from + 1)) g + shift]);
    }
    var out = smoothLine(cam);
    if (_last.length > 8) {
      out = [for (var i = 0; i < out.length; i++) _steady(out[i], i)];
    }
    _last = [for (final g in out) toBoard(g)];
    return (line: out, why: null);
  }

  /// 5m 앞 길이 보이는 쪽(도). 길이 거기까지 없으면 null.
  static double? aheadDeg(List<Vec> line) {
    for (final g in line) {
      if (g.y > 0 && g.magnitude >= 5) {
        return math.atan2(g.x, g.y) * 180 / math.pi;
      }
    }
    return null;
  }

  /// 발 앞에서 [_r1]줄까지 비용이 가장 싼 길. [want]가 있으면 그쪽(도)으로 당긴다.
  /// 지나는 칸의 30% 넘게 차도·막힘·못 본 곳이면 null.
  List<Vec>? _trace(double? want) {
    final tan = want == null ? 0.0 : math.tan(want * math.pi / 180);
    double x(int ix) => (ix + 0.5 - nx / 2) * cell;
    var acc = Float64List(nx)..fillRange(0, nx, 1000);
    for (var ix = 0; ix < nx; ix++) {
      if (x(ix).abs() < 0.3) acc[ix] = 0;
    }
    final from = <Int32List>[];
    for (var iy = _r0; iy < _r1; iy++) {
      final next = Float64List(nx);
      final fr = Int32List(nx);
      final aim = (iy + 0.5) * cell * tan;
      for (var ix = 0; ix < nx; ix++) {
        var bv = double.infinity;
        for (var z = math.max(ix - 2, 0); z < math.min(ix + 3, nx); z++) {
          final v = acc[z] + 0.12 * (z - ix) * (z - ix);
          if (v < bv) {
            bv = v;
            fr[ix] = z;
          }
        }
        final i = iy * nx + ix;
        final edge = math.max(1 - _dist[i] / 0.9, 0.0);
        next[ix] = bv +
            (_loc[i] >= GroundKind.road
                ? 3.0
                : _loc[i] == GroundKind.none
                    ? 0.5
                    : 0.0) +
            1.5 * edge * edge +
            (want == null ? 0 : 0.12 * math.min((x(ix) - aim).abs(), 2.5));
      }
      acc = next;
      from.add(fr);
    }
    var ix = 0;
    for (var z = 0; z < nx; z++) {
      if (acc[z] < acc[ix]) ix = z;
    }
    final xs = List<double>.filled(_r1 - _r0, 0);
    var bad = 0;
    for (var iy = _r1 - 1; iy >= _r0; iy--) {
      xs[iy - _r0] = x(ix);
      final k = _loc[iy * nx + ix];
      // 2m 앞까지는 화면 아래로 잘려 원래 안 보인다. 그 너머의 못 본 곳은 길이 아니다.
      if (k >= GroundKind.road || (k == GroundKind.none && iy >= 8)) bad++;
      ix = from[iy - _r0][ix];
    }
    if (bad > xs.length * 0.3) return null;
    return [
      const Vec(0, kPathNearM),
      for (var i = 1; i < xs.length; i++)
        Vec(xs[i], (i + _r0 + 0.5) * cell),
    ];
  }

  /// 떨림 줄이기: 직전에 그린 길과 섞는다. 멀리 옮겨졌을수록 덜 섞는다(문턱을 두면
  /// 길이 중간에서 접힌다).
  Vec _steady(Vec g, int i) {
    final q = toBoard(g);
    var near = _last.first;
    var bd = double.infinity;
    for (var j = math.max(1, i - 6); j < math.min(_last.length, i + 9); j++) {
      final c = closestOnSegment(q, _last[j - 1], _last[j]);
      final d = c.squaredDistanceTo(q);
      if (d < bd) {
        bd = d;
        near = c;
      }
    }
    final k = (1 - math.sqrt(bd) / 1.6).clamp(0.0, 1.0);
    return fromBoard(lerpVec(q, near, 0.7 * k * smoothstep(0, 6, i * 1.0)));
  }
}
