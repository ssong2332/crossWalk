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

/// T246: 카메라가 본 바닥(인도·차도·막힘)으로 자리와 방향을 바로잡고([correct]) 길을
/// 인도 위로 옮긴다([refine]). 순수 계산이다.
///
/// 순서: [move](움직일 때마다) → [remember] → [survey] → [correct] → [pick] → [refine].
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
    final d = Float64List(nx * ny)..fillRange(0, nx * ny, 9);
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

  /// 옆 후보: -8~8칸.
  static const _off = 8;

  /// 옆으로 옮기는 정도가 바뀌는 것을 싫어하는 값(클수록 곧다).
  static const _bendCost = 1.5;

  /// 꼭 필요하지 않으면 안 옮긴다.
  static const _shiftCost = 0.1;

  /// 길의 앞 [reach]m를 인도 위로 옮긴다. 자리마다 옆으로 0~2m만 밀되 가장자리에서
  /// 떨어지고 곧게. 둘레에 인도가 안 보이면(골목) 그대로 둔다.
  List<Vec> refine(List<Vec> line, [double reach = 12]) {
    // 두 점(0.5m)마다 한 자리.
    final n = math.min((reach / kPathStepM).floor(), line.length - 1) ~/ 2;
    if (n < 5) {
      _last = [];
      return line;
    }
    const w = _off * 2 + 1;
    final right = <Vec>[];
    final cost = <Float64List>[];
    var seen = 0, walk = 0;
    for (var i = 0; i <= n; i++) {
      final j = i * 2;
      final m = rightOf(unitVec(line[math.min(j + 2, line.length - 1)] -
          line[math.max(j - 2, 0)]));
      right.add(m);
      final row = Float64List(w);
      for (var o = 0; o < w; o++) {
        final k = cellOf(line[j] + m * ((o - _off) * cell));
        if (k >= 0) {
          if (_loc[k] != GroundKind.none) seen++;
          if (_loc[k] == GroundKind.walk) walk++;
        }
        row[o] = (k < 0 ? _kindCost[0] : _cost[k]) +
            (o - _off).abs() * _shiftCost;
      }
      cost.add(row);
    }
    if (walk < seen * 0.25 || seen < 30) {
      _last = [];
      return line;
    }
    final shift = _shifts(cost, n);
    var out = <Vec>[];
    for (var i = 0; i < line.length; i++) {
      final f = i * 0.5;
      final j = math.min(f.floor(), n);
      // 본 곳 너머는 20m에 걸쳐 원래 길로 돌아간다.
      final v = f < n
          ? shift[j] + (shift[j + 1] - shift[j]) * (f - j)
          : shift[n] * (1 - ((f - n) / 40).clamp(0.0, 1.0));
      final m = f >= n && i < line.length - 1
          ? rightOf(unitVec(line[i + 1] - line[i - 1]))
          : lerpVec(right[j], right[math.min(j + 1, n)],
              (f - j).clamp(0.0, 1.0));
      out.add(line[i] + m * v);
    }
    if (_last.length > 8) {
      out = [for (var i = 0; i < out.length; i++) _steady(out[i], i)];
    }
    _last = [for (final g in out) toBoard(g)];
    return out;
  }

  /// 자리마다 옆으로 밀 거리(m). 앞에서부터 값이 가장 싼 길을 찾고(동적 계획) 고르게 편다.
  List<double> _shifts(List<Float64List> cost, int n) {
    const w = _off * 2 + 1;
    var acc = Float64List(w)..fillRange(0, w, 1000);
    acc[_off] = 0; // 발 앞에서 시작
    final from = <Int32List>[];
    for (var i = 1; i <= n; i++) {
      final next = Float64List(w);
      final fr = Int32List(w);
      for (var o = 0; o < w; o++) {
        var bv = double.infinity;
        for (var z = math.max(o - 2, 0); z < math.min(o + 3, w); z++) {
          final v = acc[z] + _bendCost * (z - o) * (z - o);
          if (v < bv) {
            bv = v;
            fr[o] = z;
          }
        }
        next[o] = bv + cost[i][o];
      }
      acc = next;
      from.add(fr);
    }
    var o = 0;
    for (var z = 0; z < w; z++) {
      if (acc[z] < acc[o]) o = z;
    }
    var sh = List<double>.filled(n + 1, 0);
    for (var i = n; i > 0; i--) {
      sh[i] = (o - _off) * cell;
      o = from[i - 1][o];
    }
    for (var k = 0; k < 10; k++) {
      final s2 = [...sh];
      for (var i = 1; i < n; i++) {
        s2[i] = (sh[i - 1] + sh[i] * 2 + sh[i + 1]) * 0.25;
      }
      // 끝은 앞 방향 그대로 뻗게.
      s2[n] = 0.5 * sh[n] + 0.5 * (2 * s2[n - 1] - s2[n - 2]);
      sh = s2;
    }
    return sh;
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
