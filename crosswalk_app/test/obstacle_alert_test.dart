// T233: 가까움 판정, 쿨다운, YOLOX 상자 옮기기, 개발용 상자 좌표 변환(cover). ONNX 세션 없이.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/obstacle_alert.dart';
import 'package:crosswalk_app/services/vehicle_approach.dart';
import 'package:crosswalk_app/services/vehicle_detector.dart';
import 'package:crosswalk_app/widgets/obstacle_overlay.dart';

ObstacleBox box(int cls, double score, double x0, double y0, double x1,
        double y1) =>
    ObstacleBox(cls, score, x0, y0, x1, y1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('obstacleBoxesOf (YOLOX COCO80 → 장애물 종류)', () {
    VehicleBox v(int cls, double score) =>
        VehicleBox(cls, score, 0.1, 0.2, 0.3, 0.9);

    test('사람·차(승용·버스·트럭)·오토바이·자전거를 옮기고 좌표·점수는 그대로', () {
      final b = obstacleBoxesOf(
          [v(2, 0.9), v(5, 0.8), v(7, 0.7), v(3, 0.6), v(1, 0.55)],
          [v(VehicleDetector.personCls, 0.95)], [v(0, 0.5)]);
      expect([for (final x in b) x.cls],
          [obsPerson, obsLow, obsCar, obsCar, obsCar, obsMotorcycle, obsBicycle]);
      expect(b.first.score, 0.95);
      expect([b.first.x0, b.first.y0, b.first.x1, b.first.y1],
          [0.1, 0.2, 0.3, 0.9]);
    });

    test('기준(0.5) 미만은 버린다', () {
      expect(
          obstacleBoxesOf([v(2, 0.45)], [v(0, 0.49)], [v(0, 0.49)]), isEmpty);
    });

    test('가까운 사람은 진동 대상, 가까운 차만 있으면 아님', () {
      final now = DateTime(2026, 12, 24);
      expect(ObstacleAlerter().pick(obstacleBoxesOf([], [v(0, 0.9)], []), now)!.cls,
          obsPerson);
      expect(
          ObstacleAlerter().pick(obstacleBoxesOf([v(2, 0.9)], [], []), now), isNull);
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

    test('사람 0.5·낮은 장애물 0.75(T251) 이상만 — 차는 가까워도 알리지 않음', () {
      final a = ObstacleAlerter();
      expect(a.pick([box(obsCar, 0.9, 0.3, 0.5, 0.7, 0.95)], t0), isNull);
      expect(a.pick([box(obsPerson, 0.49, 0.3, 0.5, 0.7, 0.95)], t0), isNull);
      expect(a.pick([box(obsLow, 0.74, 0.0, 0.6, 0.2, 0.95)], t0), isNull);
      final got = a.pick([box(obsLow, 0.75, 0.0, 0.6, 0.2, 0.95)], t0)!;
      expect(got.cls, obsLow);
      expect(got.side, 'left');
    });

    test('T248 내 그림자(위 끝이 낮고 화면 맨 아래에 닿는 사람)는 알리지 않음', () {
      final a = ObstacleAlerter();
      // 12/24 18:10:40 바닥 그림자(높이 0.421).
      final shadow = box(obsPerson, 0.65, 0.5, 0.579, 0.9, 1.0);
      expect(a.pick([shadow], t0), isNull);
      // 그림자가 있어도 옆의 진짜 사람은 알린다.
      expect(a.pick([shadow, box(obsPerson, 0.9, 0, 0.6, 0.2, 0.9)], t0)!.side,
          'left');
      // 맨 아래에 닿아도 위 끝이 높으면(서 있는 사람) 알린다.
      expect(a.pick([box(obsPerson, 0.9, 0.4, 0.47, 0.6, 1.0)], t0), isNotNull);
      // 키가 작아도 발이 화면 안에 보이면(어린이·앉은 사람) 알린다.
      expect(a.pick([box(obsPerson, 0.9, 0.4, 0.6, 0.6, 0.96)], t0), isNotNull);
      // 볼라드는 원래 낮고 맨 아래에 닿을 수 있다 — 그대로 알린다.
      expect(a.pick([box(obsLow, 0.9, 0.4, 0.6, 0.6, 1.0)], t0), isNotNull);
    });

    // 폰을 [deg]도 숙이고 똑바로 든 자세.
    PhoneUp tilt(double deg) {
      final a = deg * math.pi / 180;
      return (x: 0, y: math.cos(a), z: math.sin(a));
    }

    test('T252 옆 거리: 가운데는 0, 좌우 대칭, 옆으로 갈수록 커짐', () {
      final up = tilt(20);
      expect(sideOffsetM(box(obsLow, 1, 0.45, 0.6, 0.55, 0.9), up), 0);
      final r = sideOffsetM(box(obsLow, 1, 0.85, 0.6, 0.95, 0.9), up)!;
      final l = sideOffsetM(box(obsLow, 1, 0.05, 0.6, 0.15, 0.9), up)!;
      expect(r, greaterThan(0));
      expect(l, closeTo(-r, 1e-9));
      // 분석 스크립트(train/path_t252/rule.py)와 같은 값.
      expect(r, closeTo(0.470, 0.001));
      // 폰이 옆으로 기울어도 바닥의 같은 쪽을 가리킨다(부호가 뒤집히지 않음).
      const roll = 0.1;
      expect(
          sideOffsetM(box(obsLow, 1, 0.85, 0.6, 0.95, 0.9),
              (x: roll, y: math.sqrt(1 - roll * roll - 0.1), z: math.sqrt(0.1)))!,
          greaterThan(0));
      // 눕혔으면 모름.
      expect(sideOffsetM(box(obsLow, 1, 0.85, 0.6, 0.95, 0.9), tilt(80)),
          isNull);
    });

    test('T252 앞길에 있는 것만 알리고 옆으로 지나칠 것은 passed에 남긴다', () {
      final a = ObstacleAlerter();
      final side = box(obsLow, 0.9, 0.85, 0.5, 0.95, 0.9);
      final ahead = box(obsLow, 0.9, 0.45, 0.6, 0.55, 0.9);
      expect(a.pick([side], t0, up: tilt(20)), isNull);
      expect(a.passed!.alert.side, 'right');
      // 옆 것이 더 커도 앞의 것을 알린다.
      expect(a.pick([side, ahead], t0, up: tilt(20))!.side, 'front');
      expect(a.passed, isNull, reason: '같은 쪽은 4초에 한 번만 기록');
      // 자세를 모르면 종전대로 알린다.
      expect(a.pick([side], t0), isNotNull);
    });

    test('여럿이면 가장 큰 것, 쪽은 가로 3등분', () {
      final a = ObstacleAlerter();
      final got = a.pick([
        box(obsLow, 0.9, 0.0, 0.7, 0.2, 0.98),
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
      expect(a.pick([box(obsLow, 0.9, 0.4, 0.5, 0.6, 0.95)], t1)!.cls,
          obsLow);
      expect(a.pick([p], t0.add(ObstacleAlerter.cooldown)), isNotNull);
    });

    test('T234 서 있는 동안은 같은 종류·같은 쪽을 한 번만, 다시 걸으면 4초 쿨다운', () {
      final a = ObstacleAlerter();
      final b = box(obsLow, 0.9, 0.4, 0.5, 0.6, 0.95); // front
      a.commit(a.pick([b], t0, still: true)!, t0);
      for (var s = 4; s <= 60; s += 4) {
        expect(a.pick([b], t0.add(Duration(seconds: s)), still: true), isNull);
      }
      // 다른 쪽은 서 있어도 알린다.
      expect(
          a.pick([box(obsLow, 0.9, 0.0, 0.5, 0.2, 0.95)],
              t0.add(const Duration(seconds: 61)), still: true),
          isNotNull);
      expect(a.pick([b], t0.add(const Duration(seconds: 62))), isNotNull);
    });

    test('T234 걷다가 알린 직후 서면 그것도 이미 알린 것으로 본다', () {
      final a = ObstacleAlerter();
      final b = box(obsLow, 0.9, 0.4, 0.5, 0.6, 0.95);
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
