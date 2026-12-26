import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/ground_hud.dart';
import '../services/ground_path.dart';

/// 똑바로 선 화면의 0~1 자리 [p]를 [view] 위의 자리로. 미리보기
/// (`_buildFullBleedPreview`)와 같이 [frameAspect] 화면을 가운데 맞춰 꽉 채운다.
Offset coverPoint(FramePoint p, double frameAspect, Size view) {
  final wide = frameAspect >= view.width / view.height;
  final w = wide ? view.height * frameAspect : view.width;
  final h = wide ? view.height : view.width / frameAspect;
  return Offset(
      view.width / 2 + (p.x - 0.5) * w, view.height / 2 + (p.y - 0.5) * h);
}

/// T246: 카메라 노면 위에 가야 할 길을 띠로 그린다(실험, 설정에서 켬 — 기본 꺼짐).
/// 같은 안내가 음성으로 나가므로 화면 읽기에서 뺀다.
class GroundPathOverlay extends StatefulWidget {
  const GroundPathOverlay(
      {super.key,
      required this.nextFrame,
      required this.frameAspect,
      this.reducedMotion = false});

  /// 지금 그릴 것. 없으면 null.
  final GroundFrame? Function(DateTime now, double frameAspect) nextFrame;
  final double frameAspect;

  /// 켜면 앞으로 흐르는 무늬가 멈춰 있다.
  final bool reducedMotion;

  @override
  State<GroundPathOverlay> createState() => _GroundPathOverlayState();
}

class _GroundPathOverlayState extends State<GroundPathOverlay>
    with SingleTickerProviderStateMixin {
  /// 초당 약 30번까지만 그린다(배터리).
  static const _minGap = Duration(milliseconds: 30);

  late final Ticker _ticker;
  Duration _last = Duration.zero;
  final _frame = ValueNotifier<(GroundFrame?, double)>((null, 0));

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick)..start();
  }

  void _tick(Duration t) {
    if (t - _last < _minGap) return;
    _last = t;
    final f = widget.nextFrame(DateTime.now(), widget.frameAspect);
    if (f == null && _frame.value.$1 == null) return;
    _frame.value = (f, widget.reducedMotion ? 0 : t.inMilliseconds / 1000);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ExcludeSemantics(
          child: RepaintBoundary(
            child: CustomPaint(
                painter: GroundPathPainter(_frame), size: Size.infinite),
          ),
        ),
      );
}

class GroundPathPainter extends CustomPainter {
  GroundPathPainter(this.source) : super(repaint: source);

  /// 그릴 것과 흐르는 무늬의 시각(초).
  final ValueNotifier<(GroundFrame?, double)> source;

  /// 띠 반폭(m).
  static const halfWidth = 0.42;

  /// 띠를 가로로 나눈 자리(-1 왼쪽 가장자리 ~ 1 오른쪽). 몸통을 잘게 나눠야 가림이
  /// 사람 모양을 따라간다.
  static const _us = [
    -1.16, -1.0, -0.84, -0.63, -0.42, -0.21, 0.0, //
    0.21, 0.42, 0.63, 0.84, 1.0, 1.16,
  ];
  static const _shade = Color(0x8C00000D);
  static const _edge = Color(0xF2FFFFFF);
  static const _near = Color(0x9E005CFF);
  static const _far = Color(0xD900B8FF);
  static const _ghost = Color(0x6EC8E0FF);

  /// 갈매기 간격(m)과 흐르는 빠르기(m/s).
  static const _gap = 1.9;
  static const _flow = 1.6;

  @override
  void paint(Canvas canvas, Size size) {
    final (f, t) = source.value;
    if (f == null || size.isEmpty) return;
    final mesh = _Mesh(f, size);
    _ribbon(mesh, f);
    _chevrons(mesh, f, t);
    if (f.dest) _pin(canvas, size, f);
    mesh.draw(canvas);
  }

  void _ribbon(_Mesh mesh, GroundFrame f) {
    final n = f.line.length;
    final rows = <List<int>>[];
    // 가장자리와 몸통은 색이 달라 경계의 점을 두 번 넣는다.
    final late = <bool>[];
    for (var i = 0; i < n; i++) {
      final ghost = i >= f.ghostIndex;
      late.add(ghost);
      final fade = _fade(i, n, f.dest);
      final body = ghost ? _ghost : Color.lerp(_near, _far, i / (n - 1))!;
      final k = ghost ? 0.7 : 1.0;
      rows.add([
        for (var j = 0; j < _us.length; j++) ...[
          mesh.add(i.toDouble(), _us[j], _bandColor(j - 1, body, k), fade),
          mesh.add(i.toDouble(), _us[j], _bandColor(j, body, k), fade),
        ]
      ]);
    }
    for (var i = n - 2; i >= 0; i--) {
      for (var j = 0; j < _us.length - 1; j++) {
        final a = j * 2 + 1, b = j * 2 + 2;
        mesh.quad(rows[i][a], rows[i][b], rows[i + 1][b], rows[i + 1][a]);
      }
    }
  }

  static Color _bandColor(int band, Color body, double k) {
    final c = band <= 0 || band >= _us.length - 2
        ? _shade
        : band == 1 || band == _us.length - 3
            ? _edge
            : body;
    return identical(c, body) ? c : c.withValues(alpha: c.a * k);
  }

  /// 발 앞과 먼 끝은 서서히 사라진다(목적지가 끝이면 안 사라진다).
  static double _fade(int i, int n, bool dest) =>
      smoothstep(0, 4, i.toDouble()) *
      (dest ? 1 : smoothstep(0, 10, (n - 1 - i).toDouble()));

  /// 앞으로 흐르는 갈매기. 코너에서는 띠를 따라 휜다. 다음 횡단보도 너머에는 없다.
  void _chevrons(_Mesh mesh, GroundFrame f, double t) {
    final total = (f.line.length - 1) * kPathStepM;
    final end = math.min(f.ghostIndex * kPathStepM - 0.7, total - 0.8);
    for (var x = 0.3 + (t * _flow) % _gap; x < end; x += _gap) {
      final fade = (1.25 - x / 45).clamp(0.5, 1.0);
      int at(double u, double ahead) =>
          mesh.add((x - u.abs() * 0.62 + ahead) / kPathStepM, u, Colors.white, fade);
      for (final side in const [-1.0, 1.0]) {
        for (var m = 0; m < 3; m++) {
          final a = side * 0.22 * m, b = side * 0.22 * (m + 1);
          mesh.quad(at(a, 0), at(b, 0), at(b, 0.34), at(a, 0.34));
        }
      }
    }
  }

  void _pin(Canvas canvas, Size size, GroundFrame f) {
    final g = f.line.last;
    final seen = f.visibility(g, lifted: true) * f.alpha;
    final foot = f.pose.project(g), head = f.pose.project(g, 1.5);
    if (foot == null || head == null || seen == 0) return;
    final a = coverPoint(foot, f.pose.frameAspect, size);
    final b = coverPoint(head, f.pose.frameAspect, size);
    final white = Paint()
      ..color = Colors.white.withValues(alpha: seen)
      ..strokeWidth = 4;
    canvas.drawLine(a, b, white);
    canvas.drawCircle(b, 13, white);
    canvas.drawCircle(
        b, 10, Paint()..color = const Color(0xFFFF4D33).withValues(alpha: seen));
  }

  @override
  bool shouldRepaint(GroundPathPainter old) => old.source != source;
}

/// 띠 위의 점을 화면 삼각형으로 모은다. 가려진 점은 투명하게.
class _Mesh {
  _Mesh(this.f, this.size);

  final GroundFrame f;
  final Size size;
  final _pos = <double>[];
  final _color = <int>[];
  final _bad = <bool>[];
  final _index = <int>[];
  final _spots = <(double, double), (Offset?, double)>{};

  /// 띠를 따라 [row]번째 점, 가로 [u] 자리의 점을 더하고 번호를 돌려준다.
  int add(double row, double u, Color c, double fade) {
    final (o, seen) = _spots[(row, u)] ??= _spot(row, u);
    _bad.add(o == null);
    _pos
      ..add(o?.dx ?? 0)
      ..add(o?.dy ?? 0);
    _color.add(c.withValues(alpha: c.a * fade * seen * f.alpha).toARGB32());
    return _bad.length - 1;
  }

  /// 바닥에 납작한 띠는 옆으로 뻗으면 원근 때문에 실선처럼 얇아진다. 옆으로 뻗을수록
  /// 먼 쪽 가장자리를 들어 올려 나를 향해 기울인다. 가까운 가장자리는 늘 바닥이다.
  (Offset?, double) _spot(double row, double u) {
    final line = f.line;
    final i = row.floor().clamp(0, line.length - 2);
    final c = lerpVec(line[i], line[i + 1], row - i);
    final n = rightOf(unitVec(
        line[math.min(i + 2, line.length - 1)] - line[math.max(i - 1, 0)]));
    final d = math.max(c.magnitude, 0.01);
    final side = (n.x * c.x + n.y * c.y) / d; // 1이면 오른쪽 가장자리가 가장 멀다
    final up = side.abs() * math.min(0.065 * d, 1.5) * smoothstep(2.5, 7, d);
    final sign = side.sign;
    final g = c + n * (u * GroundPathPainter.halfWidth);
    final p = f.pose.project(g, up * math.max(u * sign + 1, 0) * 0.5);
    if (p == null || (p.x - 0.5).abs() > 6 || (p.y - 0.5).abs() > 6) {
      return (null, 0);
    }
    // 세운 부분은 뒤의 건물이 아니라 딛고 있는 바닥 자리로 가림을 정한다.
    final lifted = up > 0.12;
    final foot = lifted ? c + n * (-sign * GroundPathPainter.halfWidth) : g;
    return (
      coverPoint(p, f.pose.frameAspect, size),
      f.visibility(foot, lifted: lifted)
    );
  }

  void quad(int a, int b, int c, int d) {
    if (_bad[a] || _bad[b] || _bad[c] || _bad[d]) return;
    _index.addAll([a, b, c, a, c, d]);
  }

  void draw(Canvas canvas) {
    if (_index.isEmpty) return;
    final v = ui.Vertices.raw(
        ui.VertexMode.triangles, Float32List.fromList(_pos),
        colors: Int32List.fromList(_color),
        indices: Uint16List.fromList(_index));
    canvas.drawVertices(v, BlendMode.dst, Paint());
    v.dispose();
  }
}
