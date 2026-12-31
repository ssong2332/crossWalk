import 'dart:typed_data';

/// T256: 바닥 신호등 색 판정(실험, 기본 꺼짐). 새 모델 없이 화면 격자의 색만 본다.
///
/// 한 장 판정([judgeFloorSignal])은 재생 측정에 쓴 Python 규칙(rule_v2·judge_v2)을 그대로
/// 옮긴 정수 비교다 — 문턱을 바꾸면 측정 수치가 무효다. 시간·상태 규칙은 [FloorSignal].

/// 똑바로 세운 화면의 180(세로)x120(가로) YCbCr 격자, 행 우선.
class FloorGrid {
  FloorGrid(this.y, this.cb, this.cr);
  static const rows = 180, cols = 120;
  final Uint8List y, cb, cr;

  /// 측정에 쓴 크기·방향(3:2, 센서 90도)이 아니거나 버퍼가 짧으면 null.
  static FloorGrid? fromYuv({
    required int width,
    required int height,
    required Uint8List y,
    required Uint8List u,
    required Uint8List v,
    required int yStride,
    required int uvStride,
    required int uvPixelStride,
    required int rotation,
  }) {
    if (rotation != 90 || width * 2 != height * 3 || height < cols) return null;
    int sx(int r) => (2 * r + 1) * width ~/ (2 * rows);
    int sy(int c) => (2 * (cols - 1 - c) + 1) * height ~/ (2 * cols);
    final uvMax = (sy(0) ~/ 2) * uvStride + (sx(rows - 1) ~/ 2) * uvPixelStride;
    if (sy(0) * yStride + sx(rows - 1) >= y.length ||
        uvMax >= u.length ||
        uvMax >= v.length) {
      return null;
    }
    final oy = Uint8List(rows * cols),
        ob = Uint8List(rows * cols),
        or = Uint8List(rows * cols);
    for (var c = 0; c < cols; c++) {
      final py = sy(c);
      for (var r = 0; r < rows; r++) {
        final px = sx(r);
        final yy = y[py * yStride + px];
        final uv = (py ~/ 2) * uvStride + (px ~/ 2) * uvPixelStride;
        final du = u[uv] - 128, dv = v[uv] - 128;
        // 측정 사진은 `encodeYuvJpeg`가 RGB로 바꾸며 0~255로 자른 값이다. 진한 색은 잘리며
        // Cr·Cb가 낮아지므로 같은 길(RGB로 자르고 되돌림)을 거쳐야 문턱이 맞는다.
        final rr = (yy + 1.402 * dv).clamp(0, 255).toInt();
        final gg = (yy - 0.344136 * du - 0.714136 * dv).clamp(0, 255).toInt();
        final bb = (yy + 1.772 * du).clamp(0, 255).toInt();
        final i = r * cols + c;
        oy[i] = (0.299 * rr + 0.587 * gg + 0.114 * bb).round();
        ob[i] = (128 - 0.168736 * rr - 0.331264 * gg + 0.5 * bb)
            .round()
            .clamp(0, 255);
        or[i] = (128 + 0.5 * rr - 0.418688 * gg - 0.081312 * bb)
            .round()
            .clamp(0, 255);
      }
    }
    return FloorGrid(oy, ob, or);
  }
}

/// 가장 긴 줄 하나의 특징. [n] 줄 위 칸 수, [len] 길이, [axis] 0 가로·1 세로,
/// [total] 그 색 칸 전체, [near] 줄 둘레 칸, [lit] 둘레가 빛나는 자리 수, [mid] 줄 가운데의 행.
class FloorLine {
  const FloorLine(this.n, this.len, this.axis, this.k, this.row, this.start,
      this.total, this.near, this.lit, this.mid);

  /// 초록은 [lit]이 줄 둘레 초록 칸의 평균 밝기, [mid]가 줄 ±10칸 안의 초록 칸 수다.
  static const none = FloorLine(0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
  final int n, len, axis, k, row, start, total, near, lit, mid;
  List<int> get values => [n, len, axis, k, row, start, total, near, lit, mid];
}

/// 한 장 판정. [color]는 'R'·'G' 또는 ''(모름 — 빨강과 다르다).
class FloorSignalFrame {
  const FloorSignalFrame(this.red, this.green, this.mean);
  final FloorLine red, green;
  final int mean;

  String get color {
    final r = red, g = green;
    final isRed = r.n >= (r.axis == 1 ? 40 : 25) &&
        ((10 * r.n >= 7 * r.len && 2 * r.near >= r.total) ||
            (r.n >= 35 && 2 * r.n >= r.len && 10 * r.near >= 9 * r.total)) &&
        (r.n >= 90 ||
            (mean <= 110
                ? 100 * r.lit >= 60 * r.len
                : 22 * r.near <= r.mid * r.n));
    if (isRed) return 'R';
    final isGreen = g.n >= 30 &&
        g.axis == 0 &&
        // 뒤 조건: 길게 끊겨 보이는 띠. 둘레에 다른 초록이 거의 없을 때만(빨강과 같은 식).
        ((10 * g.n >= 6 * g.len && 2 * g.near >= g.total) ||
            (g.n >= 45 && 2 * g.n >= g.len && 10 * g.near >= 9 * g.total)) &&
        r.n < 15 &&
        // 칠한 초록 바닥은 어둡거나, 넓은데 빛나지 않는다(실제 넓은 초록불은 107 이상).
        g.lit >= 70 &&
        (g.mid <= 8 * g.len || g.lit >= 100);
    return isGreen ? 'G' : '';
  }

  /// 기록용 — [color]가 쓰는 값만.
  Map<String, Object?> get log => {
        'r': [red.n, red.len, red.axis, red.total, red.near, red.lit, red.mid],
        'g': [
          green.n,
          green.len,
          green.axis,
          green.total,
          green.near,
          green.lit,
          green.mid
        ],
        'm': mean,
      };
}

FloorSignalFrame judgeFloorSignal(FloorGrid g) {
  const h = FloorGrid.rows, w = FloorGrid.cols;
  final y = g.y, cb = g.cb, cr = g.cr;
  var sum = 0;
  for (final v in y) {
    sum += v;
  }
  final mean = sum ~/ y.length;
  final dark = mean <= 125;
  final red = Uint8List(h * w), green = Uint8List(h * w), lit = Uint8List(h * w);
  final wide = Uint8List(h * w); // 양옆과 비교하지 않은 초록
  for (var r = 0; r < h; r++) {
    for (var c = 0; c < w; c++) {
      final i = r * w + c;
      final vr = cr[i], vb = cb[i];
      if (5 * y[i] + 7 * (vr - 128) >= 1100) lit[i] = 1;
      if (vr <= 96 && vb >= 120 && 2 * (128 - vr) >= 3 * (vb - 128)) wide[i] = 1;
      if (r < 60) continue; // 위쪽은 간판·건너편 신호등
      if ((vr >= 160 &&
              (vr >= 180 || vr - 128 >= 2 * (128 - vb)) &&
              _peak(cr, r, c, 12, 1)) ||
          (dark && y[i] >= 225 && _peak(y, r, c, 60, 1) && _redHalo(cr, r, c))) {
        red[i] = 1;
      }
      if (r >= 72 && wide[i] == 1 && _peak(cr, r, c, 16, -1)) {
        green[i] = 1;
      }
    }
  }
  return FloorSignalFrame(
      _feature(red, lit), _paint(_feature(green, null), green, wide, y), mean);
}

/// 초록 줄의 [FloorLine.lit]·[FloorLine.mid]를 채운다(가로줄만 — 세로 초록은 쓰지 않는다).
FloorLine _paint(FloorLine g, Uint8List green, Uint8List wide, Uint8List y) {
  if (g.n == 0 || g.axis == 1) return g;
  const h = FloorGrid.rows, w = FloorGrid.cols;
  int lineAt(int x) => ((g.k * (x - w ~/ 2) + 4) >> 3) + g.row + 1;
  var sum = 0, near = 0, count = 0;
  for (var i = 0; i < green.length; i++) {
    if (green[i] == 0 || (i ~/ w - lineAt(i % w)).abs() > 8) continue;
    sum += y[i];
    near++;
  }
  for (var x = g.start; x < g.start + g.len; x++) {
    for (var r = lineAt(x) - 10; r <= lineAt(x) + 10; r++) {
      if (r >= 0 && r < h) count += wide[r * w + x];
    }
  }
  return FloorLine(g.n, g.len, g.axis, g.k, g.row, g.start, g.total, g.near,
      near == 0 ? 0 : sum ~/ near, count);
}

/// 위아래 또는 좌우 양쪽 5칸(또는 12칸) 떨어진 곳보다 모두 [k] 이상 큰가([sign] -1이면 작은가).
bool _peak(Uint8List v, int r, int c, int k, int sign) {
  const h = FloorGrid.rows, w = FloorGrid.cols;
  final i = r * w + c;
  final x = v[i];
  for (final d in const [5, 12]) {
    if (r >= d &&
        r < h - d &&
        sign * (x - v[i - d * w]) >= k &&
        sign * (x - v[i + d * w]) >= k) {
      return true;
    }
    if (c >= d &&
        c < w - d &&
        sign * (x - v[i - d]) >= k &&
        sign * (x - v[i + d]) >= k) {
      return true;
    }
  }
  return false;
}

/// 하얗게 날아간 심지의 상하좌우 4칸 안에 붉은 칸이 있고 초록 쪽 칸이 없는가.
bool _redHalo(Uint8List cr, int r, int c) {
  const h = FloorGrid.rows, w = FloorGrid.cols;
  final i = r * w + c;
  var hi = cr[i], lo = cr[i];
  void see(int j) {
    if (cr[j] > hi) hi = cr[j];
    if (cr[j] < lo) lo = cr[j];
  }

  for (var d = 1; d <= 4; d++) {
    if (r >= d) see(i - d * w);
    if (r < h - d) see(i + d * w);
    if (c >= d) see(i - d);
    if (c < w - d) see(i + d);
  }
  return hi >= 150 && lo >= 118;
}

/// 3칸 두께 직선(기울기 k/8) 위에 놓인 칸이 가장 많은 줄(빈틈 8칸까지 이음)과 그 둘레.
FloorLine _feature(Uint8List mask, Uint8List? lit) {
  const h0 = FloorGrid.rows, w0 = FloorGrid.cols;
  final ps = <int>[
    for (var i = 0; i < mask.length; i++)
      if (mask[i] != 0) i
  ];
  if (ps.length < 12) return FloorLine.none;
  var n = 0, len = 0, axis = 0, slope = 0, row = 0, start = 0;
  final count = Int32List(ps.length);
  for (var ax = 0; ax < 2; ax++) {
    final h = ax == 0 ? h0 : w0, w = ax == 0 ? w0 : h0;
    final mid = w ~/ 2, rows = h + 2 * w + 2;
    for (var k = -8; k <= 8; k++) {
      final on = Uint8List(rows * w);
      final sums = Int32List(rows);
      for (final i in ps) {
        final a = i ~/ w0, b = i % w0;
        final yy = ax == 0 ? a : b, xx = ax == 0 ? b : a;
        final base = yy - ((k * (xx - mid) + 4) >> 3) + w;
        for (var t = 0; t < 3; t++) {
          final j = (base + t) * w + xx;
          if (on[j] == 0) {
            on[j] = 1;
            sums[base + t]++;
          }
        }
      }
      final need = n + 1 > 12 ? n + 1 : 12;
      for (var r = 0; r < rows; r++) {
        if (sums[r] < need) continue;
        var q = 0;
        for (var x = 0; x < w; x++) {
          if (on[r * w + x] != 0) count[q++] = x;
        }
        var a = 0;
        for (var e = 0; e < q; e++) {
          if (e < q - 1 && count[e + 1] - count[e] <= 8) continue;
          if (e - a + 1 > n) {
            n = e - a + 1;
            len = count[e] - count[a] + 1;
            axis = ax;
            slope = k;
            row = r - w;
            start = count[a];
          }
          a = e + 1;
        }
      }
    }
  }
  if (n == 0) return FloorLine.none;
  final h = axis == 0 ? h0 : w0, mid = (axis == 0 ? w0 : h0) ~/ 2;
  int lineAt(int x) => ((slope * (x - mid) + 4) >> 3) + row + 1;
  var near = 0;
  for (final i in ps) {
    final a = i ~/ w0, b = i % w0;
    final d = axis == 0 ? a - lineAt(b) : b - lineAt(a);
    if (d >= -8 && d <= 8) near++;
  }
  var bright = 0;
  for (var x = start; x < start + len; x++) {
    final yy = lineAt(x);
    for (var t = -5; t <= 5; t++) {
      final a = yy + t;
      if (a < 0 || a >= h) continue;
      if (lit == null || lit[axis == 0 ? a * w0 + x : x * w0 + a] != 0) {
        bright++;
        break;
      }
    }
  }
  return FloorLine(n, len, axis, slope, row, start, ps.length, near, bright,
      axis == 0 ? lineAt(start + len ~/ 2) : start + len ~/ 2);
}

/// 새로 확정된 색. [changed]면 빨강을 확정해 두고 있다가 초록이 됐다.
class FloorSignalCue {
  const FloorSignalCue(this.color, {required this.changed, required this.at});
  final String color;
  final bool changed;
  final int at;
}

/// 시간·상태 규칙. '앞에 횡단보도'(approach)와, 거기서 none으로 떨어진 지 5초까지만 본다.
///
/// - 확정: 같은 색이 0.9초 이상, 3장 이상. 다른 색이 섞이면 처음부터.
/// - 빈 장: 빨강은 1.6초까지 이어 준다. **초록은 한 장이라도 비면 처음부터** — 깜빡이는
///   초록(곧 바뀜)을 새 "초록불"로 확정하지 않으려고(1초 1장 자료로는 못 잼, 실기기 확인).
/// - 확정한 색을 5초 못 보면 잊는다. 횡단이 시작되면 바로 잊는다.
class FloorSignal {
  FloorSignal({this.log});

  /// 기록 한 줄(`sig`·`sig.raw`).
  final void Function(String ev, Map<String, Object?> data)? log;

  static const intervalMs = 200;
  static const confirmMs = 900;
  static const confirmFrames = 3;
  static const gapMs = 1600;
  static const forgetMs = 5000;
  static const leaveMs = 5000;

  /// "초록불로 바뀜"이라고 말해도 되는 시간. 더 늦으면 "초록불"(추정값).
  static const changedMs = 3000;

  bool _enabled = false;
  bool get enabled => _enabled;
  set enabled(bool v) {
    if (_enabled && !v) reset('setting');
    _enabled = v;
  }

  /// 지금 색을 보는 상태인가.
  bool get isOpen => _open;
  bool _open = false;
  int? _leftAt;
  int? _judgedAt, _rawAt;
  String? _skip;
  String _run = ''; // 지금 이어지는 색
  int _runAt = 0, _runSeen = 0, _runN = 0;
  String? _said;
  int _saidSeen = 0;
  List<int> _seen = [0, 0, 0]; // 지난 기록 뒤 빨강·초록·빈 장 수

  /// 프레임마다 부른다. [read]는 판정할 때만 불린다(꺼짐·상태 밖이면 픽셀을 읽지 않음).
  /// 새로 확정된 색이 있으면 돌려준다. [blocked]는 판정하지 못하는 까닭(0.6배·가로 등).
  FloorSignalCue? update(String state, DateTime now, FloorGrid? Function() read,
      {String? blocked}) {
    if (!_enabled) return null;
    final t = now.millisecondsSinceEpoch;
    if (!_isOpen(state, t)) {
      if (_open) reset(state);
      return null;
    }
    _open = true;
    if (blocked != null) {
      _skipped(blocked);
      return null;
    }
    final last = _judgedAt;
    if (last != null && t - last < intervalMs && t >= last) return null;
    _judgedAt = t;
    final clock = Stopwatch()..start();
    final grid = read();
    if (grid == null) {
      _skipped('frame');
      return null;
    }
    _skip = null;
    final f = judgeFloorSignal(grid);
    return add(f, t, state: state, ms: clock.elapsedMilliseconds);
  }

  bool _isOpen(String state, int t) {
    if (state == 'approach') {
      _leftAt = null;
      return true;
    }
    if (!_open || state != 'none') return false;
    return t - (_leftAt ??= t) <= leaveMs;
  }

  void _skipped(String why) {
    _forget();
    if (_skip == why) return;
    _skip = why;
    log?.call('sig', {'act': 'skip', 'why': why});
  }

  /// 한 장의 판정을 시간 규칙에 넣는다([update]가 부른다. 시험에서는 직접).
  FloorSignalCue? add(FloorSignalFrame f, int t, {String? state, int? ms}) {
    final c = f.color;
    _seen[c == 'R' ? 0 : c == 'G' ? 1 : 2]++;
    final raw = _rawAt;
    if (raw == null || t - raw >= 1000 || t < raw) {
      _rawAt = t;
      log?.call('sig.raw', {'c': c, 'cnt': _seen, ...f.log, 'st': state, 'ms': ms});
      _seen = [0, 0, 0];
    }
    if (_said != null && t - _saidSeen > forgetMs) {
      log?.call('sig', {'act': 'lost', 'c': _said});
      _said = null;
    }
    if (c.isEmpty) {
      if (_run == 'G' || t - _runSeen > gapMs) _run = '';
      return null;
    }
    if (c != _run || t - _runSeen > gapMs) {
      _run = c;
      _runAt = t;
      _runN = 0;
    }
    _runSeen = t;
    _runN++;
    if (c == _said) {
      _saidSeen = t;
      return null;
    }
    if (t - _runAt < confirmMs || _runN < confirmFrames) return null;
    final from = _said;
    _said = c;
    _saidSeen = t;
    log?.call('sig', {
      'act': from == null ? 'on' : 'change',
      'c': c,
      if (from != null) 'from': from,
      ...f.log,
    });
    return FloorSignalCue(c, changed: c == 'G' && from == 'R', at: t);
  }

  /// 말하기 직전 확인: [cue]의 색이 지금도 확정 조건만큼 이어지는가. 다른 색이 한 장이라도
  /// 섞였으면 다시 0.9초·3장이 찰 때까지 아니다.
  bool isCurrent(FloorSignalCue cue, DateTime now) {
    final t = now.millisecondsSinceEpoch;
    return _said == cue.color &&
        _run == cue.color &&
        _runN >= confirmFrames &&
        _runSeen - _runAt >= confirmMs &&
        t - _runSeen <= gapMs;
  }

  /// 말하지 못하고 버린 색 — 다시 보이면 새로 확정해 말하게 한다.
  void unsaid(FloorSignalCue cue) {
    if (_said != cue.color) return;
    log?.call('sig', {'act': 'cancel', 'c': cue.color});
    _said = null;
  }

  void _forget() {
    _run = '';
    _said = null;
  }

  /// 전부 잊는다. [why]는 상태 이름 또는 setting·resume·camera.
  void reset(String why) {
    if (_said != null) log?.call('sig', {'act': 'clear', 'c': _said, 'why': why});
    _forget();
    _open = false;
    _leftAt = null;
  }
}
