import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crosswalk_app/services/ground_path.dart';
import 'package:crosswalk_app/services/ground_see.dart';
import 'package:crosswalk_app/services/route_nav.dart';
import 'package:flutter_test/flutter_test.dart';

// T246: 노면 위 길 — 길 모양(ground_path)과 인도에 맞추기(ground_see).

/// (동쪽, 북쪽) m 점들을 지나는 경로. [crossings]는 횡단보도 안내점.
RouteGeometry routeOf(List<(double, double)> pts,
    {List<(double, double)> crossings = const []}) {
  const lat0 = 37.0, lon0 = 127.0;
  final kx = 111320 * math.cos(lat0 * math.pi / 180);
  List<double> ll((double, double) p) => [lon0 + p.$1 / kx, lat0 + p.$2 / 110540];
  return RouteGeometry.fromTmap({
    'features': [
      {
        'geometry': {
          'type': 'LineString',
          'coordinates': [for (final p in pts) ll(p)]
        },
        'properties': {},
      },
      for (final c in crossings)
        {
          'geometry': {'type': 'Point', 'coordinates': ll(c)},
          'properties': {'turnType': 211},
        },
    ]
  });
}

void main() {
  // 북쪽 60m 뒤 오른쪽(동쪽) 60m.
  final route = GroundRoute(routeOf([(0, 0), (0, 60), (60, 60)]));

  group('좌표', () {
    test('동쪽을 보면 동쪽이 앞, 남쪽이 오른쪽', () {
      final g = toGround(const Vec(10, 0), 90);
      expect(g.x, closeTo(0, 1e-9));
      expect(g.y, closeTo(10, 1e-9));
      expect(toGround(const Vec(0, -5), 90).x, closeTo(5, 1e-9));
    });

    test('바닥 → 지도 → 바닥이 제자리', () {
      final g = toGround(fromGround(const Vec(1.5, -2), 217), 217);
      expect(g.x, closeTo(1.5, 1e-9));
      expect(g.y, closeTo(-2, 1e-9));
    });

    test('at은 RouteGeometry.pointAt과 같다', () {
      for (final s in [-3.0, 0.0, 12.3, 60.0, 77.7, 120.0, 200.0]) {
        expect(route.at(s).distanceTo(route.geo.pointAt(s)), lessThan(1e-6),
            reason: 's=$s');
      }
    });
  });

  group('길 모양', () {
    test('코너 앞: 발 앞에서 시작해 끊기지 않고 오른쪽으로 돈다', () {
      final p = route.plan(const Vec(0, 45), 0, 5, 3);
      expect(p.visible, isTrue);
      expect(p.line.first.x, 0);
      expect(p.line.first.y, kPathNearM);
      for (var i = 1; i < p.line.length; i++) {
        expect(p.line[i].distanceTo(p.line[i - 1]), lessThan(0.4));
      }
      expect(p.line.last.x, closeTo(25, 1.5));
      expect(p.line.last.y, closeTo(15, 0.5));
      expect(p.dest, isFalse);
    });

    test('코너에서 이미 돌았으면 돈 뒤의 길을 앞에 그린다', () {
      final p = route.plan(const Vec(0, 57), 90, 8, 3);
      expect(p.line[40].x.abs(), lessThan(1));
      expect(p.line[40].y, greaterThan(9));
    });

    test('반대로 서 있으면 앞에서 돌아 내려오는 고리', () {
      final p = route.plan(const Vec(0, 30), 180, 5, 3);
      expect(p.line.map((g) => g.y).reduce(math.max), lessThan(3));
      expect(p.line.last.y, lessThan(0.6));
      expect(p.line.last.x.abs(), closeTo(1.3, 0.1));
    });

    test('목적지가 40m 안이면 그 자리에서 끝난다', () {
      final p = route.plan(const Vec(40, 60), 90, 5, 3);
      expect(p.dest, isTrue);
      expect(p.line.last.y, closeTo(20, 0.4));
    });

    test('못 믿을 때는 숨긴다', () {
      const at = Vec(0, 30);
      expect(route.plan(at, 0, 26, 3).hideWhy, 'gps');
      expect(route.plan(at, 0, 5, 16).hideWhy, 'compass');
      expect(route.plan(const Vec(40, 20), 0, 5, 3).hideWhy, 'off_route');
      expect(GroundRoute(routeOf([(0, 0)])).plan(at, 0, 5, 3).hideWhy, 'route');
    });

    test('횡단보도 너머는 아직 가지 말 길 — 자리 오차만큼 일찍', () {
      final r = GroundRoute(
          routeOf([(0, 0), (0, 100)], crossings: [(0, 40)]));
      expect(r.crossings.single, closeTo(40, 0.01));
      expect(r.plan(const Vec(0, 20), 0, 5, 3).ghost,
          closeTo(20 - 5 - kPathNearM, 0.01));
      // 오차 안에서 막 지난 것으로 나와도 아직 안 건넌 것으로 본다.
      expect(r.plan(const Vec(0, 43), 0, 5, 3).ghost, closeTo(0.6, 0.01));
      expect(r.plan(const Vec(0, 50), 0, 5, 3).ghost, double.infinity);
    });
  });

  group('인도에 맞추기', () {
    /// 몸 앞 칸을 [kind]로 채운다. 카메라처럼 앞 1.5m부터, 좌우 26도 안만.
    Uint8List view(int Function(Vec g) kind) {
      final out = Uint8List(GroundSee.nx * GroundSee.ny);
      for (var y = 0; y < GroundSee.ny; y++) {
        for (var x = 0; x < GroundSee.nx; x++) {
          final g = Vec((x + .5 - GroundSee.nx / 2) * GroundSee.cell,
              (y + .5) * GroundSee.cell);
          if (g.y > 1.5 && g.x.abs() < g.y * 0.49) {
            out[y * GroundSee.nx + x] = kind(g);
          }
        }
      }
      return out;
    }

    test('왼쪽이 인도, 오른쪽이 차도면 길을 왼쪽 인도로 옮긴다', () {
      final see = GroundSee()..reset(const Vec(0, 0), 5, 5);
      for (var i = 0; i < 4; i++) {
        see.remember(view((g) => g.x < 0 ? GroundKind.walk : GroundKind.road));
      }
      see.survey();
      final line = [for (var i = 0; i < 160; i++) Vec(0.3, 0.9 + i * 0.25)];
      final out = see.refine(line);
      expect(out.first.distanceTo(line.first), lessThan(0.3));
      for (var i = 16; i < 44; i++) {
        expect(out[i].x, lessThan(-0.4), reason: '점 $i');
      }
      // 본 곳 너머는 원래 길로 돌아간다.
      expect(out.last.x, closeTo(0.3, 0.3));
    });

    test('인도가 안 보이면(골목) 그대로 둔다', () {
      final see = GroundSee()..reset(const Vec(0, 0), 5, 5);
      see.remember(view((_) => GroundKind.road));
      see.survey();
      final line = [for (var i = 0; i < 160; i++) Vec(0, 0.9 + i * 0.25)];
      expect(see.refine(line), same(line));
    });

    test('기억판은 몸을 돌리고 걸어도 지도 자리를 지킨다', () {
      final see = GroundSee();
      final b = see.toBoard(const Vec(0, 5));
      see.move(0, 2, 0);
      expect(see.fromBoard(b).y, closeTo(3, 1e-9));
      see.move(0, 0, 90);
      expect(see.fromBoard(b).x, closeTo(-3, 1e-9));
    });

    test('자리가 5m 옆으로 틀려도 인도를 보며 걸으면 가까워진다', () {
      // 북쪽 길, 인도는 x -1.5~1.5, 그 밖은 막힘(왼쪽)과 차도(오른쪽).
      final r = GroundRoute(routeOf([(0, 0), (0, 200)]));
      final see = GroundSee()..reset(const Vec(5, 10), 8, 8);
      var y = 10.0;
      for (var i = 0; i < 100; i++) {
        y += 0.36;
        see
          ..move(0, 0.36, 0)
          ..remember(view((g) => g.x < -1.5
              ? GroundKind.block
              : g.x < 1.5
                  ? GroundKind.walk
                  : GroundKind.road))
          ..survey()
          ..correct(r, Vec(5, y), 0, 8, 8, 0, 0.36, 0.3);
      }
      expect(see.pos.x.abs(), lessThan(2.5));
      final p = see.pick(r, Vec(5, y), 0, 8, 5);
      for (final g in see.refine(p.line).skip(8).take(36)) {
        expect(g.x.abs(), lessThan(1.5));
      }
    });

    test('같은 곳을 다르게 보면 clash가 커진다', () {
      final see = GroundSee()..reset(const Vec(0, 0), 5, 5);
      for (var i = 0; i < 20; i++) {
        see.remember(view((_) => GroundKind.walk));
      }
      expect(see.clash, 0);
      for (var i = 0; i < 10; i++) {
        see.remember(
            view((_) => i.isEven ? GroundKind.road : GroundKind.walk));
      }
      expect(see.clash, greaterThan(0.3));
    });
  });
}
