import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/obstacle_alert.dart';

/// T233(사용자 추가 요청 2026-12-12): 시험할 때 장애물 모델이 무엇을 잡는지 눈으로 보는
/// 개발용 상자. 카메라 화면(`_buildFullBleedPreview`)은 [frameAspect](가로/세로) 화면을
/// 가운데 맞춰 박스를 **꽉 채우게(cover)** 키운다 — 상자도 같은 변환으로 옮긴다.
/// [b]의 좌표는 똑바로 선 화면 0~1.
Rect coverRect(ObstacleBox b, double frameAspect, Size view) {
  final viewAspect = view.width / view.height;
  final cw = frameAspect >= viewAspect ? view.height * frameAspect : view.width;
  final ch = frameAspect >= viewAspect ? view.height : view.width / frameAspect;
  final ox = (view.width - cw) / 2, oy = (view.height - ch) / 2;
  return Rect.fromLTRB(
      ox + b.x0 * cw, oy + b.y0 * ch, ox + b.x1 * cw, oy + b.y1 * ch);
}

/// 상자 + "종류 점수" 글자. 화면 읽기에 읽히지 않게(개발용) 감싸서 쓴다.
class ObstacleOverlay extends StatelessWidget {
  const ObstacleOverlay(
      {super.key, required this.boxes, required this.frameAspect});

  final List<ObstacleBox> boxes;
  final double frameAspect;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ExcludeSemantics(
          child: CustomPaint(
              painter: _ObstaclePainter(boxes, frameAspect),
              size: Size.infinite),
        ),
      );
}

class _ObstaclePainter extends CustomPainter {
  _ObstaclePainter(this.boxes, this.frameAspect);

  final List<ObstacleBox> boxes;
  final double frameAspect;

  static const _colors = {
    obsKickboard: Colors.purpleAccent,
    obsBollard: Colors.orangeAccent,
    obsCar: Colors.lightBlueAccent,
    obsPerson: Colors.greenAccent,
    obsCone: Colors.redAccent,
    obsBicycle: Colors.yellowAccent,
    obsMotorcycle: Colors.pinkAccent,
  };

  @override
  void paint(Canvas canvas, Size size) {
    for (final b in boxes) {
      final color = _colors[b.cls] ?? Colors.white;
      final r = coverRect(b, frameAspect, size);
      canvas.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = color);
      final tp = TextPainter(
        text: TextSpan(
          text: '${b.name} ${b.score.toStringAsFixed(2)}',
          style: TextStyle(
              color: Colors.black,
              backgroundColor: color,
              fontSize: 14,
              fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(r.left, math.max(0, r.top - tp.height)));
    }
  }

  @override
  bool shouldRepaint(covariant _ObstaclePainter old) =>
      old.boxes != boxes || old.frameAspect != frameAspect;
}
