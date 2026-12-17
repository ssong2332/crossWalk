// T233: 장애물 모델 디코드·NMS, letterbox 전처리(가운데 채움·RGB·/255), 가까움 판정,
// 쿨다운, 개발용 상자 좌표 변환(cover). ONNX 세션 없이.
import 'dart:async';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/obstacle_alert.dart';
import 'package:crosswalk_app/services/obstacle_detector.dart';
import 'package:crosswalk_app/widgets/obstacle_overlay.dart';

/// 가짜 출력 [14][n] — 전부 0에서 [setCol]한 열만 값이 있다.
List<List<double>> emptyOut(int n) =>
    List.generate(14, (_) => List<double>.filled(n, 0));

void setCol(List<List<double>> o, int i, double cx, double cy, double w,
    double h, int cls, double score) {
  o[0][i] = cx;
  o[1][i] = cy;
  o[2][i] = w;
  o[3][i] = h;
  o[4 + cls][i] = score;
}

/// YUV420 [CameraImage](센서 w x h). Y = [yAt](센서 x, y)가 있으면 그 값, 없으면 [y].
CameraImage yuv(int w, int h,
    {int y = 128, int u = 128, int v = 128, int Function(int x, int y)? yAt}) {
  final n = (w ~/ 2) * (h ~/ 2);
  final yb = Uint8List(w * h)..fillRange(0, w * h, y);
  if (yAt != null) {
    for (var yy = 0; yy < h; yy++) {
      for (var x = 0; x < w; x++) {
        yb[yy * w + x] = yAt(x, yy);
      }
    }
  }
  return CameraImage.fromPlatformInterface(CameraImageData(
    format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
    planes: [
      CameraImagePlane(bytes: yb, bytesPerRow: w, bytesPerPixel: 1),
      CameraImagePlane(
          bytes: Uint8List(n)..fillRange(0, n, u),
          bytesPerRow: w ~/ 2,
          bytesPerPixel: 1),
      CameraImagePlane(
          bytes: Uint8List(n)..fillRange(0, n, v),
          bytesPerRow: w ~/ 2,
          bytesPerPixel: 1),
    ],
    width: w,
    height: h,
  ));
}

ObstacleBox box(int cls, double score, double x0, double y0, double x1,
        double y1) =>
    ObstacleBox(cls, score, x0, y0, x1, y1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('decode', () {
    test('파이썬 자체 검증과 같은 경우: 같은 종류 겹침 → 하나, 다른 종류는 남음, 낮은 점수 버림',
        () {
      final o = emptyOut(4);
      setCol(o, 0, 100, 100, 50, 50, obsBollard, 0.9);
      setCol(o, 1, 102, 101, 50, 50, obsBollard, 0.8);
      setCol(o, 2, 102, 101, 50, 50, obsPerson, 0.7);
      setCol(o, 3, 300, 300, 20, 20, obsPerson, 0.1);
      final b = ObstacleDetector.decode(o, 1.0, 0, 0, 416, 416);
      expect([for (final x in b) x.cls], [obsBollard, obsPerson]);
      expect(b[0].score, closeTo(0.9, 1e-9));
      expect(b[1].score, closeTo(0.7, 1e-9));
    });

    test('여백을 빼고 비율로 나눠 똑바로 선 화면 0~1로', () {
      // 480x720 세로: r = 416/720, 축소 277x416, 왼쪽 여백 69.
      const r = 416 / 720;
      final o = emptyOut(1);
      setCol(o, 0, 69 + 138.5, 208, 100, 200, obsPerson, 0.6);
      final b = ObstacleDetector.decode(o, r, 69, 0, 480, 720).single;
      expect(b.x0, closeTo((138.5 - 50) / (r * 480), 1e-9));
      expect(b.x1, closeTo((138.5 + 50) / (r * 480), 1e-9));
      expect(b.y0, closeTo(108 / 416, 1e-9));
      expect(b.y1, closeTo(308 / 416, 1e-9));
    });

    test('종류는 10종 전체 최대 — 기둥이 더 높으면 볼라드로 세지 않음', () {
      final o = emptyOut(1);
      setCol(o, 0, 100, 100, 40, 40, obsBollard, 0.6);
      o[4 + 7][0] = 0.8; // pole
      expect(ObstacleDetector.decode(o, 1.0, 0, 0, 416, 416), isEmpty);
    });

    // T234: 콘은 이제 그린다(0.25) — 목록 밖 예시는 기둥(7).
    test('그리기 기준: 킥보드 0.25 이상 남음, 차 0.5 미만 버림, 기둥(목록 밖) 버림', () {
      final o = emptyOut(3);
      setCol(o, 0, 100, 100, 40, 40, obsKickboard, 0.3);
      setCol(o, 1, 300, 300, 40, 40, obsCar, 0.45);
      setCol(o, 2, 200, 200, 40, 40, 7, 0.95); // pole
      final b = ObstacleDetector.decode(o, 1.0, 0, 0, 416, 416);
      expect([for (final x in b) x.cls], [obsKickboard]);
    });

    test('화면 밖으로 나간 상자는 0~1로 자른다', () {
      final o = emptyOut(1);
      setCol(o, 0, 10, 400, 60, 60, obsPerson, 0.9);
      final b = ObstacleDetector.decode(o, 1.0, 0, 0, 416, 416).single;
      expect(b.x0, 0);
      expect(b.y1, 1);
    });
  });

  group('letterbox', () {
    test('센서 720x480·회전 90 → 세로 480x720, 가운데 여백 69/70, 채움 114/255', () {
      final lb = ObstacleDetector.letterbox(yuv(720, 480), 90)!;
      expect(lb.width, 480);
      expect(lb.height, 720);
      expect(lb.padX, 69);
      expect(lb.padY, 0);
      const s = 416;
      // 왼쪽 여백 0~68, 그림 69~345(277칸), 오른쪽 여백 346~415(70칸).
      expect(lb.input[100 * s + 68], closeTo(114 / 255, 1e-6));
      expect(lb.input[100 * s + 69], closeTo(128 / 255, 1e-6));
      expect(lb.input[100 * s + 345], closeTo(128 / 255, 1e-6));
      expect(lb.input[100 * s + 346], closeTo(114 / 255, 1e-6));
      // 세로는 416줄 전부 그림(버림이면 415줄이 된다).
      expect(lb.input[415 * s + 200], closeTo(128 / 255, 1e-6));
    });

    test('채널 순서 RGB: V가 크면(빨강) 채널 0이 가장 크다', () {
      final lb = ObstacleDetector.letterbox(yuv(720, 480, v: 200), 90)!;
      const plane = 416 * 416, idx = 200 * 416 + 200;
      // R = 128 + 1.402·72 ≈ 229, G ≈ 77, B = 128.
      expect(lb.input[idx], closeTo(229 / 255, 1e-6));
      expect(lb.input[plane + idx], closeTo(77 / 255, 1e-6));
      expect(lb.input[2 * plane + idx], closeTo(128 / 255, 1e-6));
    });

    test('회전 90: 센서 왼쪽 위 → 똑바로 선 화면 오른쪽 위 → 미리보기 오른쪽 위', () {
      // 센서 720x480의 왼쪽 위 72x48을 밝게. 시계 방향 90° 돌리면(display (dx, dy) ←
      // sensor (dy, 479 − dx)) 세로 480x720의 오른쪽 위 48x72가 된다.
      final img = yuv(720, 480, yAt: (x, y) => (x < 72 && y < 48) ? 255 : 0);
      final lb = ObstacleDetector.letterbox(img, 90)!;
      const s = 416;
      // 입력: x = 69 + dx·r(r = 416/720), 밝은 곳 dx 432~479 → x 약 318~345, y 0~41.
      expect(lb.input[10 * s + 340], closeTo(1.0, 1e-6)); // 오른쪽 위 밝음
      expect(lb.input[10 * s + 75], closeTo(0.0, 1e-6)); // 왼쪽 위 어두움(좌우 뒤집힘 아님)
      expect(lb.input[400 * s + 340], closeTo(0.0, 1e-6)); // 오른쪽 아래 어두움(위아래 뒤집힘 아님)
      // 그 자리 상자를 디코드 → 화면(같은 비율 480x720)으로 옮기면 오른쪽 위 48x72.
      const r = 416 / 720;
      final o = emptyOut(1);
      setCol(o, 0, 69 + 456 * r, 36 * r, 48 * r, 72 * r, obsPerson, 0.9);
      final b = ObstacleDetector.decode(o, lb.ratio, lb.padX, lb.padY,
              lb.width, lb.height)
          .single;
      final rect = coverRect(b, lb.width / lb.height, const Size(480, 720));
      expect(rect.left, closeTo(432, 1e-6));
      expect(rect.right, closeTo(480, 1e-6));
      expect(rect.top, closeTo(0, 1e-6));
      expect(rect.bottom, closeTo(72, 1e-6));
    });
  });

  group('가까움·쿨다운', () {
    final t0 = DateTime(2026, 12, 12, 12);

    test('높이 0.25 이상이고 아래 끝 0.8 아래여야 가까움', () {
      expect(ObstacleAlerter.isNear(box(obsPerson, 0.9, 0.4, 0.6, 0.6, 0.9)),
          isTrue);
      expect(ObstacleAlerter.isNear(box(obsPerson, 0.9, 0.4, 0.4, 0.6, 0.7)),
          isFalse); // 위쪽(멀다)
      expect(ObstacleAlerter.isNear(box(obsPerson, 0.9, 0.4, 0.8, 0.6, 0.95)),
          isFalse); // 작다
    });

    test('볼라드·사람만, 점수 0.5 이상만 — 차는 가까워도 알리지 않음', () {
      final a = ObstacleAlerter();
      expect(a.pick([box(obsCar, 0.9, 0.3, 0.5, 0.7, 0.95)], t0), isNull);
      expect(a.pick([box(obsPerson, 0.49, 0.3, 0.5, 0.7, 0.95)], t0), isNull);
      final got = a.pick([box(obsBollard, 0.6, 0.0, 0.6, 0.2, 0.95)], t0)!;
      expect(got.cls, obsBollard);
      expect(got.side, 'left');
    });

    test('여럿이면 가장 큰 것, 쪽은 가로 3등분', () {
      final a = ObstacleAlerter();
      final got = a.pick([
        box(obsBollard, 0.9, 0.0, 0.7, 0.2, 0.98),
        box(obsPerson, 0.9, 0.7, 0.3, 0.95, 0.98),
      ], t0)!;
      expect(got.cls, obsPerson);
      expect(got.side, 'right');
    });

    test('commit한 종류·쪽은 4초 쿨다운, 다른 쪽·다른 종류는 바로', () {
      final a = ObstacleAlerter();
      final p = box(obsPerson, 0.9, 0.4, 0.5, 0.6, 0.95); // front
      a.commit(a.pick([p], t0)!, t0);
      final t1 = t0.add(const Duration(seconds: 3));
      expect(a.pick([p], t1), isNull);
      expect(a.pick([box(obsPerson, 0.9, 0.0, 0.5, 0.2, 0.95)], t1)!.side,
          'left');
      expect(a.pick([box(obsBollard, 0.9, 0.4, 0.5, 0.6, 0.95)], t1)!.cls,
          obsBollard);
      expect(a.pick([p], t0.add(ObstacleAlerter.cooldown)), isNotNull);
    });

    test('T234 서 있는 동안은 같은 종류·같은 쪽을 한 번만, 다시 걸으면 4초 쿨다운', () {
      final a = ObstacleAlerter();
      final b = box(obsBollard, 0.9, 0.4, 0.5, 0.6, 0.95); // front
      a.commit(a.pick([b], t0, still: true)!, t0);
      for (var s = 4; s <= 60; s += 4) {
        expect(a.pick([b], t0.add(Duration(seconds: s)), still: true), isNull);
      }
      // 다른 쪽은 서 있어도 알린다.
      expect(
          a.pick([box(obsBollard, 0.9, 0.0, 0.5, 0.2, 0.95)],
              t0.add(const Duration(seconds: 61)), still: true),
          isNotNull);
      expect(a.pick([b], t0.add(const Duration(seconds: 62))), isNotNull);
    });

    test('T234 걷다가 알린 직후 서면 그것도 이미 알린 것으로 본다', () {
      final a = ObstacleAlerter();
      final b = box(obsBollard, 0.9, 0.4, 0.5, 0.6, 0.95);
      a.commit(a.pick([b], t0)!, t0);
      final t1 = t0.add(const Duration(seconds: 2));
      expect(a.pick([b], t1, still: true), isNull);
      expect(a.pick([b], t1.add(const Duration(seconds: 10)), still: true),
          isNull);
    });

    test('T234 화면에 그리는 종류: 자전거·오토바이 0.5, 콘 0.25', () {
      expect(obstacleDrawScore[obsBicycle], 0.5);
      expect(obstacleDrawScore[obsMotorcycle], 0.5);
      expect(obstacleDrawScore[obsCone], 0.25);
      expect(obstacleClassNames[obsCone], 'cone');
      expect(obstacleClassNames[obsBicycle], 'bicycle');
      expect(obstacleClassNames[obsMotorcycle], 'motorcycle');
    });

    test('commit하지 않으면(진동 못 냄) 쿨다운이 걸리지 않는다', () {
      final a = ObstacleAlerter();
      final p = box(obsPerson, 0.9, 0.4, 0.5, 0.6, 0.95);
      expect(a.pick([p], t0), isNotNull);
      expect(a.pick([p], t0.add(const Duration(milliseconds: 300))), isNotNull);
    });
  });

  test('obs.inf 요약은 5초마다 한 줄(최대 ms)', () {
    final s = ObstacleSummary();
    final t0 = DateTime(2026, 12, 12, 12);
    expect(s.add(80, 60, 15, t0), isNull);
    expect(s.add(120, 90, 20, t0.add(const Duration(seconds: 2))), isNull);
    final out = s.add(100, 70, 10, t0.add(const Duration(seconds: 5)))!;
    expect(out, {'n': 3, 'ms': 120, 'inf': 90, 'pre': 20});
    expect(s.add(50, 40, 5, t0.add(const Duration(seconds: 6))), isNull);
  });

  group('coverRect (미리보기 꽉 채움과 같은 변환)', () {
    test('화면이 더 길쭉함(세로 2:1) → 좌우가 잘림', () {
      // 프레임 480x720(0.667), 화면 400x800(0.5): 높이 800에 맞춰 폭 533.3, 좌우 66.7씩 잘림.
      final r = coverRect(box(obsPerson, 1, 0, 0, 1, 1), 480 / 720,
          const Size(400, 800));
      expect(r.left, closeTo(-66.667, 1e-3));
      expect(r.right, closeTo(466.667, 1e-3));
      expect(r.top, 0);
      expect(r.bottom, 800);
      final c = coverRect(box(obsPerson, 1, 0.5, 0.5, 0.5, 0.5), 480 / 720,
          const Size(400, 800));
      expect(c.left, closeTo(200, 1e-9));
      expect(c.top, closeTo(400, 1e-9));
    });

    test('화면이 덜 길쭉함(세로 4:5) → 위아래가 잘림', () {
      // 프레임 0.667, 화면 400x500(0.8): 폭 400에 맞춰 높이 600, 위아래 50씩 잘림.
      final r = coverRect(box(obsPerson, 1, 0.25, 0, 0.75, 1), 480 / 720,
          const Size(400, 500));
      expect(r.left, closeTo(100, 1e-9));
      expect(r.right, closeTo(300, 1e-9));
      expect(r.top, closeTo(-50, 1e-9));
      expect(r.bottom, closeTo(550, 1e-9));
    });
  });

  group('FeedbackService.obstacleAlert 순위', () {
    const ttsChannel = MethodChannel('flutter_tts');
    setUp(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ttsChannel, (call) async => 1));
    tearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ttsChannel, null));

    test('다른 진동이 나가는 중이면 내지 않고 false', () {
      final f = FeedbackService();
      f.activateVibrationIndicator(1000);
      expect(f.obstacleAlert(), isFalse);
      f.isVibrating.value = false;
    });

    test('이탈 방향 진동 반복 중이면 내지 않고 false', () {
      final f = FeedbackService();
      f.timerFactory = (d, cb) => _NoopTimer();
      final now = DateTime(2026, 12, 12);
      f.directionTimer.schedule('left', 0, now, now);
      expect(f.obstacleAlert(), isFalse);
      f.directionTimer.stop();
    });
  });
}

class _NoopTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => false;
  @override
  int get tick => 0;
}
