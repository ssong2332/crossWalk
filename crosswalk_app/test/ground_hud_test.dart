import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crosswalk_app/services/ground_hud.dart';
import 'package:crosswalk_app/services/ground_path.dart';
import 'package:crosswalk_app/services/ground_projection.dart';
import 'package:crosswalk_app/services/ground_see.dart';
import 'package:crosswalk_app/services/obstacle_alert.dart';
import 'package:crosswalk_app/services/route_nav.dart';
import 'package:crosswalk_app/services/surface_guide.dart';
import 'package:crosswalk_app/services/vehicle_approach.dart';
import 'package:crosswalk_app/widgets/ground_path_overlay.dart';
import 'package:crosswalk_app/widgets/obstacle_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ground_path_test.dart' show routeOf;

// T246: 투영·가림·센서(ground_hud)와 그리기(ground_path_overlay).

const aspect = 2 / 3;

/// 앞으로 [pitch]도 숙인 폰의 하늘 방향.
({double x, double y, double z}) tilted(double pitch) => (
      x: 0.0,
      y: math.cos(pitch * math.pi / 180),
      z: math.sin(pitch * math.pi / 180)
    );

GroundPose poseOf(double pitch, {double frameAspect = aspect}) =>
    GroundPose(tilted(pitch), const Vec(0, 0), 0, frameAspect);

/// 모든 화면 자리가 [kind]·[ground]인 결과.
GroundMask maskOf(GroundPose pose, int kind, double ground) => GroundMask(
    Uint8List(GroundMask.size * GroundMask.size)
      ..fillRange(0, GroundMask.size * GroundMask.size, kind),
    Float32List(GroundMask.size * GroundMask.size)
      ..fillRange(0, GroundMask.size * GroundMask.size, ground),
    pose);

/// 북쪽 길에서 북쪽을 보고 서 있는 상황을 만든다.
class Walk {
  Walk({this.heading = 0, List<(double, double)>? pts})
      : geo = routeOf(pts ?? [(0, 0), (0, 200)]) {
    final u = tilted(12);
    hud.addAccel(0, u.y * 9.8, u.z * 9.8, now);
    for (var i = 0; i < 8; i++) {
      hud.addCompass(heading);
    }
    fix(const Vec(0, 20));
  }

  final double heading;
  final hud = GroundHud();
  final RouteGeometry geo;
  DateTime now = DateTime(2026, 12, 24, 12);

  void fix(Vec me, {double acc = 5, double speed = 0}) =>
      hud.setFix(geo, me, acc, speed, now);

  void see({int kind = GroundKind.walk, double ground = 1, bool still = true}) {
    now = now.add(const Duration(milliseconds: 300));
    hud.onMask(maskOf(hud.poseNow(aspect)!, kind, ground), now, still: still);
  }

  GroundFrame? draw({bool allowed = true, bool still = true, int ms = 33}) {
    now = now.add(Duration(milliseconds: ms));
    return hud.frame(now, aspect, still: still, allowed: allowed);
  }

  /// 다 나타날 때까지 그린 마지막 화면.
  GroundFrame? settle() {
    GroundFrame? f;
    for (var i = 0; i < 15; i++) {
      f = draw();
    }
    return f;
  }
}

void main() {
  group('투영', () {
    test('같은 가정이면 GroundProjection과 같은 자리(4:3)', () {
      const size = Size(300, 400);
      final pose = poseOf(12, frameAspect: 3 / 4);
      const old = GroundProjection();
      for (final (x, z) in [(0.0, 3.0), (1.0, 5.0), (-2.0, 12.0)]) {
        final a = old.project(x, z, size)!;
        final b = pose.project(Vec(x, z))!;
        expect(b.x * 300, closeTo(a.dx, 0.01));
        expect(b.y * 400, closeTo(a.dy, 0.01));
      }
    });

    test('뒤는 그리지 않고, 들어 올린 점은 위에 있다', () {
      final pose = poseOf(12);
      expect(pose.project(const Vec(0, -3)), isNull);
      expect(pose.project(const Vec(0, 5), 1)!.y,
          lessThan(pose.project(const Vec(0, 5))!.y));
    });

    test('옆으로 기울이면 바닥도 화면에서 기운다', () {
      final t = 10 * math.pi / 180;
      // 폰을 시계방향으로 돌리면 하늘은 폰의 왼쪽 위.
      final pose = GroundPose(
          (x: -math.sin(t), y: math.cos(t), z: 0.0), const Vec(0, 0), 0, 1);
      final l = pose.project(const Vec(-2, 6))!, r = pose.project(const Vec(2, 6))!;
      expect(r.y, lessThan(l.y));
      expect(math.atan2(l.y - r.y, r.x - l.x), closeTo(t, 1e-6));
    });

    test('바닥만 비추거나 눕히면 upright가 아니다', () {
      expect(poseOf(12).upright, isTrue);
      expect(poseOf(75).upright, isFalse);
      expect(poseOf(-30).upright, isFalse);
      expect(
          GroundPose((x: 1.0, y: 0.0, z: 0.0), const Vec(0, 0), 0, 1).upright,
          isFalse);
    });

    test('coverPoint는 장애물 상자(coverRect)와 같은 변환', () {
      for (final view in const [Size(360, 800), Size(800, 360)]) {
        final r = coverRect(
            const ObstacleBox(obsPerson, 1, 0.2, 0.3, 0.7, 0.9), aspect, view);
        final a = coverPoint((x: 0.2, y: 0.3), aspect, view);
        final b = coverPoint((x: 0.7, y: 0.9), aspect, view);
        expect((a - r.topLeft).distance, lessThan(1e-6));
        expect((b - r.bottomRight).distance, lessThan(1e-6));
      }
    });
  });

  group('노면 결과', () {
    test('로짓에서 종류와 바닥 확률', () {
      // 왼쪽 절반 인도(확률 약 0.88), 오른쪽 절반 배경.
      List plane(double Function(int x) v) =>
          List.generate(224, (_) => List.generate(224, (x) => v(x)));
      final logits = [
        for (var c = 0; c < SurfaceClass.count; c++)
          plane((x) => c == SurfaceClass.sidewalk && x < 112
              ? 2.0
              : c == 0
                  ? (x < 112 ? 0.0 : 9.0)
                  : -50.0)
      ];
      final m = GroundMask.fromLogits(logits, poseOf(12));
      expect(m.kinds[0], GroundKind.walk);
      expect(m.kinds[GroundMask.size - 1], GroundKind.block);
      expect(m.groundAt((x: 0.1, y: 0.5)), closeTo(0.881, 0.002));
      expect(m.groundAt((x: 0.9, y: 0.5)), closeTo(0, 0.001));
      expect(m.groundAt((x: 1.2, y: 0.5)), isNull);
    });

    test('모든 클래스가 어느 쪽인지 정해져 있다', () {
      expect([for (var c = 0; c < SurfaceClass.count; c++) GroundMask.kindOf(c)],
          [3, 1, 2, 2, 1, 1, 3, 1, 3]);
    });

    test('화면 안 바닥 칸만 채운다', () {
      final c = maskOf(poseOf(12), GroundKind.walk, 1).cells();
      expect(c[GroundSee.cellOf(const Vec(0.1, 5))], GroundKind.walk);
      expect(c[GroundSee.cellOf(const Vec(0.1, 0.3))], GroundKind.none);
      expect(c[GroundSee.cellOf(const Vec(5.5, 3))], GroundKind.none);
    });
  });

  group('보이고 숨기기', () {
    test('노면 결과가 와야 나타나고, 끊기면 사라진다', () {
      final w = Walk();
      expect(w.settle(), isNull);
      w.see();
      expect(w.hud.hideWhy, isNull);
      expect(w.settle()!.alpha, closeTo(1, 0.01));
      w.draw(ms: 1600);
      expect(w.settle(), isNull);
      expect(w.hud.hideWhy, 'surface_old');
    });

    test('횡단보도 안내가 시작되면 바로 비킨다', () {
      final w = Walk()..see();
      expect(w.settle(), isNotNull);
      expect(w.draw(allowed: false), isNull);
    });

    test('빨간 바닥 신호등이 보이면 바로 지우고, 3초 안 보이면 다시 그린다', () {
      final w = Walk()..see();
      expect(w.settle(), isNotNull);
      w.hud.seeRed(w.now);
      expect(w.hud.hideWhy, 'red');
      expect(w.draw(), isNull, reason: '서서히가 아니라 바로');
      w.see();
      expect(w.hud.hideWhy, 'red', reason: '노면 결과가 와도 그대로');
      expect(w.settle(), isNull);
      w.now = w.now.add(const Duration(seconds: 3));
      w.see();
      expect(w.hud.hideWhy, isNull);
      expect(w.settle(), isNotNull);
    });

    test('나침반이 흔들리면 숨긴다', () {
      final w = Walk();
      for (var i = 0; i < 15; i++) {
        w.hud.addCompass(i.isEven ? 25 : -25);
      }
      w.see();
      expect(w.hud.hideWhy, 'compass');
    });

    test('T257: 그리던 중 나침반이 잠깐 흔들리면 흐리게 이어 그리고, 길어지면 끈다', () {
      final w = Walk()..see();
      expect(w.settle()!.alpha, closeTo(1, 0.01));
      for (var i = 0; i < 15; i++) {
        w.hud.addCompass(i.isEven ? 25 : -25);
      }
      w.see();
      expect(w.hud.hideWhy, isNull);
      expect(w.hud.holdWhy, 'compass');
      expect(w.draw()!.alpha, inInclusiveRange(0.5, 0.85));
      for (var i = 0; i < 4; i++) {
        w.see();
      }
      expect(w.hud.hideWhy, 'compass', reason: '마지막으로 믿은 뒤 1.5초');
      expect(w.settle(), isNull);
      // 다시 믿을 수 있으면 바로 나타난다.
      for (var i = 0; i < 15; i++) {
        w.hud.addCompass(0);
      }
      w.see();
      expect(w.hud.holdWhy, isNull);
      expect(w.settle()!.alpha, closeTo(1, 0.01));
    });

    test('T257: 새 경로를 받으면 옛 길을 이어 그리지 않는다', () {
      final w = Walk()..see();
      expect(w.settle(), isNotNull);
      w.hud.setFix(routeOf([(0, 0), (200, 0)]), const Vec(20, 0), 5, 0, w.now);
      expect(w.hud.hideWhy, 'route');
      expect(w.settle(), isNull);
    });

    test('T257: 나침반이 24도 틀려도 길은 본 바닥을 따르고, 60도 넘게 어긋나면 바로 지운다', () {
      for (final (turn, why) in [
        (-24.0, isNull),
        (-80.0, anyOf('apart', 'branch')),
      ]) {
        final w = Walk()..see();
        w.settle();
        for (var i = 0; i < 15; i++) {
          w.hud.addCompass(turn);
        }
        for (var i = 0; i < 4; i++) {
          w.see();
          expect(w.hud.hideWhy, why);
        }
        if (turn < -45) continue;
        final aim = GroundSee.aheadDeg(w.draw()!.line)!;
        expect(aim.abs(), lessThan(8), reason: '전에는 24도쯤 돌아갔다');
      }
    });

    test('몸을 돌리는 것은 나침반 흔들림이 아니다', () {
      final w = Walk();
      final u = tilted(12);
      // 1.5초에 90도 오른쪽(위에서 보아 시계방향 = 하늘 축으로 음수).
      const rate = -math.pi / 3;
      for (var i = 1; i <= 75; i++) {
        w.now = w.now.add(const Duration(milliseconds: 20));
        w.hud.addGyro(0, rate * u.y, rate * u.z, w.now);
        if (i % 5 == 0) w.hud.addCompass(i * 1.2);
      }
      final p = w.hud.poseNow(aspect)!;
      expect(p.heading, closeTo(90, 2));
      expect(p.up.z, closeTo(u.z, 0.01));
      w.see();
      // 경로와 90도 어긋난 쪽을 보고 있으니 그리지 않지만, 나침반 탓은 아니다.
      expect(w.hud.hideWhy, 'apart');
    });

    test('위치가 나쁘거나, 걷는데 위치가 안 오면 숨긴다', () {
      final w = Walk()..see();
      w.now = w.now.add(const Duration(milliseconds: 1));
      w.fix(const Vec(0, 20), acc: 40);
      w.see();
      expect(w.hud.hideWhy, 'gps');
      final old = Walk()..see();
      old.now = old.now.add(const Duration(seconds: 11));
      old.see(still: false);
      expect(old.hud.hideWhy, 'gps_old');
      old.see(still: true);
      expect(old.hud.hideWhy, isNull);
    });

    test('인식이 오락가락하면 숨기고, 안정되면 다시 그린다', () {
      final w = Walk();
      for (var i = 0; i < 20; i++) {
        w.see(kind: i.isEven ? GroundKind.walk : GroundKind.road);
      }
      expect(w.hud.hideWhy, 'surface');
      for (var i = 0; i < 20; i++) {
        w.see();
      }
      expect(w.hud.hideWhy, isNull);
    });

    test('경로가 끝나면 비운다', () {
      final w = Walk()..see();
      w.hud.clear();
      expect(w.settle(), isNull);
      expect(w.hud.hideWhy, 'start');
    });
  });

  test('결과 사이에도 걸은 만큼 길이 다가온다', () {
    final w = Walk();
    w.fix(const Vec(0, 20), speed: 1.3);
    w.now = w.now.add(const Duration(milliseconds: 1));
    w.fix(const Vec(0, 20), speed: 1.3);
    w.see();
    final a = w.settle()!;
    var b = a;
    for (var i = 0; i < 30; i++) {
      b = w.draw(still: false)!;
    }
    expect(b.pose.at.distanceTo(a.pose.at), closeTo(1.3 * 0.99, 0.1));
    expect(b.line.first.y, inInclusiveRange(kPathNearM, kPathNearM + 0.3));
    expect(b.line.length, lessThan(a.line.length));
  });

  group('가림', () {
    const spot = Vec(0, 5);

    test('배경은 지우고 바닥은 둔다', () {
      final w = Walk()..see(ground: 0.2);
      expect(w.settle()!.visibility(spot), 0);
      w.see(ground: 0.95);
      expect(w.settle()!.visibility(spot), 1);
    });

    test('사람 상자 안은 확실한 바닥만 남기고, 세워 그린 부분은 지운다', () {
      final w = Walk()..see(ground: 0.8);
      void box() => w.hud.setBoxes(
          const [VehicleBox(0, 0.9, 0.3, 0.2, 0.7, 0.95)],
          w.hud.poseNow(aspect),
          w.now);
      w.settle();
      box();
      final f = w.draw()!;
      expect(f.visibility(spot), 0);
      expect(f.visibility(const Vec(1.9, 5)), 1, reason: '상자 밖');
      w.see(ground: 1);
      box();
      final g = w.draw()!;
      expect(g.visibility(spot), 1, reason: '다리 옆 바닥');
      expect(g.visibility(spot, lifted: true), 0);
      // 오래된 상자는 쓰지 않는다.
      w.now = w.now.add(const Duration(milliseconds: 1050));
      expect(w.draw()!.visibility(spot, lifted: true), 1);
    });
  });

  group('그리기', () {
    Future<ByteData> pixels(GroundFrame f, Size size) async {
      final rec = ui.PictureRecorder();
      GroundPathPainter(ValueNotifier((f, 0.0))).paint(Canvas(rec), size);
      final img = await rec
          .endRecording()
          .toImage(size.width.toInt(), size.height.toInt());
      return (await img.toByteData())!;
    }

    int alphaAt(ByteData d, Size s, Offset o) => d.getUint8(
        (o.dy.toInt() * s.width.toInt() + o.dx.toInt()) * 4 + 3);

    test('띠가 발 앞 바닥에 그려지고, 가려진 곳은 비어 있다', () async {
      const size = Size(360, 780);
      final w = Walk()..see();
      final f = w.settle()!;
      final at = coverPoint(f.pose.project(const Vec(0.2, 4))!, aspect, size);
      final beside = coverPoint(f.pose.project(const Vec(1.2, 4))!, aspect, size);
      final d = await pixels(f, size);
      expect(alphaAt(d, size, at), greaterThan(100));
      expect(alphaAt(d, size, beside), 0);
      expect(alphaAt(d, size, const Offset(180, 100)), 0, reason: '하늘');
      w.see(ground: 0);
      expect(alphaAt(await pixels(w.settle()!, size), size, at), 0);
    });

    testWidgets('화면 읽기·터치에 걸리지 않고, 그릴 것이 없으면 비어 있다', (t) async {
      var asked = 0;
      await t.pumpWidget(MaterialApp(
          home: GroundPathOverlay(
              nextFrame: (_, __) {
                asked++;
                return null;
              },
              frameAspect: aspect)));
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      expect(asked, greaterThan(0));
      expect(
          find.descendant(
              of: find.byType(GroundPathOverlay),
              matching: find.byType(ExcludeSemantics)),
          findsOneWidget);
      await t.pumpWidget(const SizedBox());
      expect(t.takeException(), isNull);
    });
  });
}
