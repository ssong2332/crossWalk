import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/localization/app_strings.dart';
import 'package:crosswalk_app/services/route_nav.dart';

// T198 턴 안내: 판정표·이탈 판정.
void main() {
  const ko = AppLanguage.ko;
  // 가상 경로: (37,127)에서 북쪽 100m, 왼쪽(서쪽)으로 꺾어 50m.
  const lat0 = 37.0, lon0 = 127.0;
  final dLat100 = 100 / 110540;
  final dLon50 = 50 / (111320 * math.cos(lat0 * math.pi / 180));
  Map<String, dynamic> pt(double lat, double lon, int t) => {
        'type': 'Feature',
        'geometry': {'type': 'Point', 'coordinates': [lon, lat]},
        'properties': {'turnType': t},
      };
  Map<String, dynamic> line(List<List<double>> c) => {
        'type': 'Feature',
        'geometry': {'type': 'LineString', 'coordinates': c},
        'properties': {'facilityType': '11'},
      };
  final geo = {
    'features': [
      pt(lat0, lon0, 200),
      line([
        [lon0, lat0],
        [lon0, lat0 + dLat100],
      ]),
      pt(lat0 + dLat100, lon0, 12),
      line([
        [lon0, lat0 + dLat100],
        [lon0 - dLon50, lat0 + dLat100],
      ]),
      pt(lat0 + dLat100, lon0 - dLon50, 201),
    ]
  };

  group('경로 기하', () {
    test('길이·안내점 진행 거리', () {
      final g = RouteGeometry.fromTmap(geo);
      expect(g.length, closeTo(150, 0.5));
      expect(g.guides.map((e) => e.turnType), [200, 12, 201]);
      expect(g.guides[1].s, closeTo(100, 0.5));
    });

    test('옆으로 20m 떨어진 점 -> 진행 50m, 옆 거리 20m', () {
      final g = RouteGeometry.fromTmap(geo);
      final f = g.locate(const math.Point(20, 50));
      expect(f.s, closeTo(50, 0.5));
      expect(f.d, closeTo(20, 0.5));
    });

    test('T257: 두 갈래가 정확도 안에서 똑같이 가까우면 다른 갈래를 함께 준다', () {
      // 북쪽 100m, 왼쪽 50m. (-25, 74)는 두 길에서 25m·26m.
      final g = RouteGeometry.fromTmap(geo);
      const p = math.Point(-25.0, 74.0);
      final f = g.locate(p);
      expect(f.s, closeTo(74, 1));
      final r = g.rival(p, f, 5)!;
      expect(r.s, closeTo(125, 2));
      expect(r.d, closeTo(26, 0.5));
      const near = math.Point(3.0, 50.0);
      expect(g.rival(near, g.locate(near), 5), isNull);
    });
  });

  test('turnType 판정표', () {
    final expected = {
      12: '왼쪽', 13: '오른쪽', 14: '뒤로 돌기', 16: '8시 방향', 17: '10시 방향',
      18: '2시 방향', 19: '4시 방향', 125: '육교', 126: '지하보도', 127: '계단',
      128: '경사로', 129: '계단과 경사로', 218: '엘리베이터', 211: '횡단보도',
      212: '왼쪽 횡단보도', 213: '오른쪽 횡단보도', 214: '8시 방향 횡단보도',
      215: '10시 방향 횡단보도', 216: '2시 방향 횡단보도', 217: '4시 방향 횡단보도',
    };
    expected.forEach((t, p) => expect(turnPhrase(t, ko), p, reason: '$t'));
    for (final t in [1, 7, 11, 184, 189, 200, 201, 233]) {
      expect(turnPhrase(t, ko), isNull, reason: '$t');
    }
    expect([for (var t = 11; t <= 20; t++) if (isTurnType(t)) t],
        [12, 13, 14, 16, 17, 18, 19]);
    expect(turnAtMessage(12, ko), '경로는 왼쪽');
    expect(turnAtMessage(14, ko), '경로는 뒤쪽');
    expect(turnPreMessage(35, 17, ko), '40미터 앞 10시 방향');
  });

  group('NavGuide', () {
    test('예고 40m·지점 12m 한 번씩, 목적지 20m', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.message(0, ko), isNull); // 100m 남음
      expect(n.message(65, ko), '40미터 앞 왼쪽');
      expect(n.message(70, ko), isNull);
      expect(n.message(90, ko), '경로는 왼쪽');
      expect(n.message(92, ko), isNull);
      expect(n.message(110, ko), isNull);
      expect(n.message(132, ko), '목적지 근처');
      expect(n.arrived, isTrue);
      expect(n.message(140, ko), isNull);
    });

    // T266: 게임 12/30 voice3_A2·B2·B3의 마지막 길 — 끝 9.8m 앞에서 꺾는다. 꺾는 말(12m)이
    // 나올 틈이 21.8~20m뿐이라, 3m씩 오는 위치가 건너뛰어 도착 말이 안내를 끝내 버렸다.
    Map<String, dynamic> tail(double turnAt, int type) => {
          'features': [
            line([
              [lon0, lat0],
              [lon0, lat0 + 411 / 110540],
            ]),
            pt(lat0 + turnAt / 110540, lon0, type),
          ]
        };

    test('T266: 목적지 앞에 남은 꺾는 곳을 먼저 말하고, 지난 뒤에 도착을 말한다', () {
      final n = NavGuide(RouteGeometry.fromTmap(tail(401.2, 13)));
      expect(n.message(366, ko), '40미터 앞 오른쪽');
      expect(n.message(389, ko), isNull); // 22m 남음, 꺾는 곳 12.2m 앞
      expect(n.message(392.5, ko), '경로는 오른쪽'); // 전에는 '목적지 근처'
      n.finishAt(n.asking!);
      expect(n.message(397, ko), isNull, reason: '아직 안 꺾었다');
      expect(n.message(402, ko), '목적지 근처');
    });

    test('T272: 길 옆으로 벗어나 목적지가 직선 20m보다 멀면 도착을 말하지 않는다', () {
      final n = NavGuide(RouteGeometry.fromTmap(tail(300, 13)));
      expect(n.message(395, ko, toEnd: 33), isNull); // 남은 길 16m, 옆 29m
      expect(n.arrived, isFalse);
      expect(n.message(409, ko, toEnd: 25), isNull); // 남은 길 2m
      expect(n.message(395, ko, toEnd: 18), '목적지 근처'); // 돌아오면 말한다
    });

    test('T266: 꺾는 곳을 질러가도 목적지 가까이면 도착을 말한다', () {
      NavGuide nav() => NavGuide(RouteGeometry.fromTmap(tail(401.2, 13)));
      expect(nav().message(398, ko, toEnd: 9), '목적지 근처');
      expect(nav().message(398, ko, toEnd: 13), '경로는 오른쪽');
      // 꺾는 곳이 끝에 붙어 있으면 5m 안에서 도착.
      final n = NavGuide(RouteGeometry.fromTmap(tail(409, 13)));
      expect(n.message(398, ko), '경로는 오른쪽');
      n.finishAt(n.asking!);
      expect(n.message(406.5, ko), '목적지 근처');
    });

    test('T266: 목적지 앞 횡단보도를 건너기 전에는 도착이라고 하지 않는다', () {
      final n = NavGuide(RouteGeometry.fromTmap(tail(395, 211)));
      expect(n.message(392, ko), '경로상 횡단보도 근처');
      expect(n.message(396, ko), isNull, reason: '연석');
      expect(n.message(396, ko, afterCrossing: true, crossed: true), '목적지 근처');
    });

    test('T266: 길에서 멀어졌다 돌아오면 꺾는 곳만 다시 말한다', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.message(90, ko, heading: 0), '경로는 9시 방향');
      n.finishAt(n.asking!);
      n.noteBack(99, 2); // 멀어진 적 없음
      expect(n.message(99, ko, heading: 0), isNull);
      n.noteLeft();
      n.noteBack(99, 6);
      expect(n.message(99, ko, heading: 180), isNull, reason: '아직 길에서 멀다');
      n.noteBack(99, 4);
      expect(n.message(99, ko, heading: 180), '경로는 3시 방향');
      n.finishAt(n.asking!);
      n.noteBack(99, 2);
      expect(n.message(99, ko, heading: 180), isNull, reason: '한 번 돌아올 때 한 번');
      final c = NavGuide(RouteGeometry.fromTmap(tail(300, 211)));
      expect(c.message(290, ko), '10미터 앞 횡단보도');
      c.noteLeft();
      c.noteBack(290, 1);
      expect(c.message(290, ko), isNull, reason: '옆에서 건너지 않게');
    });

    test('횡단 중에는 보류 — 건넌 뒤 남은 거리로 다시', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.message(65, ko, onCrosswalk: true), isNull);
      expect(n.message(80, ko), '20미터 앞 왼쪽');
    });

    test('T257: 횡단이 끝나면 이미 예고한 다음 길도 한 번 더, 말하기 직전 거리로', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.message(65, ko), '40미터 앞 왼쪽');
      expect(n.message(74, ko, afterCrossing: true), '30미터 앞 왼쪽');
      expect(n.preNow(n.lastPre!, 80, ko), '20미터 앞 왼쪽');
      expect(n.preNow(n.lastPre!, 101, ko), isNull, reason: '이미 지났다');
      expect(n.message(75, ko), isNull);
      expect(n.message(75, ko, afterCrossing: true), isNull, reason: '한 번만 더');
      n.redoPre(n.lastPre!);
      expect(n.message(76, ko), '20미터 앞 왼쪽', reason: '말하지 못한 예고는 다시');
      expect(n.message(40, ko, afterCrossing: true), isNull, reason: '40m 밖');
    });

    test('T257: 방금 건넌 횡단보도가 GPS로는 아직 앞이어도 다음 꺾는 곳을 말한다', () {
      final g = RouteGeometry.fromTmap({
        'features': [
          ...geo['features']!,
          pt(lat0 + dLat100 * 0.7, lon0, 211), // s 70
        ]
      });
      final n = NavGuide(g);
      expect(n.message(62, ko, atKerb: true), '경로상 횡단보도 근처');
      // 안내하지 않은 횡단보도는 지난 것으로 치지 않는다(이어지는 두 번째 횡단일 수 있다).
      expect(NavGuide(g).message(68, ko, afterCrossing: true, crossed: true),
          '경로상 횡단보도 근처'); // 2m 앞
      n.finishAt(n.asking!);
      expect(n.message(68, ko), isNull);
      // 연석에서 잘못 시작한 횡단이 말없이 풀린 것이면 아직 안 건넜다 — 꺾기를 말하지 않는다.
      expect(n.message(68, ko, afterCrossing: true), isNull);
      expect(n.message(68, ko, afterCrossing: true, crossed: true), '30미터 앞 왼쪽');
      expect(n.message(69, ko), isNull);
      expect(n.message(90, ko), '경로는 왼쪽');
    });

    test('T241: 말하지 못한 지점 안내는 다시 정하고, 말한 뒤에는 되풀이하지 않는다', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.message(90, ko), '경로는 왼쪽');
      expect(n.turnPending(90), isTrue);
      expect(n.message(91, ko), isNull, reason: '요청 중에는 겹쳐 요청하지 않는다');
      n.finishAt(n.asking!, again: true);
      expect(n.message(92, ko), '경로는 왼쪽');
      n.finishAt(n.asking!);
      expect(n.message(93, ko), isNull);
      expect(n.turnPending(93), isFalse);
    });

    test('T241: 말하기 직전 다시 정함 — 방향이 바뀌면 새 방향, 돌았거나 지났으면 null', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      final asked = n.message(90, ko, heading: 0)!;
      final i = n.asking!;
      expect(asked, '경로는 9시 방향');
      expect(n.atNow(i, 92, ko, heading: 0, asked: asked), asked);
      expect(n.atNow(i, 92, ko, heading: 330, asked: asked), '경로는 10시 방향');
      expect(n.atNow(i, 92, ko, heading: 270, asked: asked), isNull);
      expect(n.atNow(i, 106, ko, heading: 0, asked: asked), isNull);
    });

    test('바로 지점 안에서 시작하면 예고 없이 지점 안내', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      // T241: 도착도 횡단 중에는 말하지 않고, 다 건넌 뒤 다시 정한다.
      expect(n.message(132, ko, onCrosswalk: true), isNull);
      expect(n.arrived, isFalse);
      expect(n.message(95, ko), '경로는 왼쪽');
      expect(n.message(96, ko), isNull);
    });

    test('nextTurn: 지나간 회전(5m 넘게 뒤)은 없음', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.nextTurn(50)!.turnType, 12);
      expect(n.nextTurn(103)!.turnType, 12);
      expect(n.nextTurn(110), isNull);
    });
  });

  test('경로 이탈: 30m 밖 3번 연속 + 10초, 정확도 나쁜 위치는 무시', () {
    final d = OffRouteDetector();
    final t0 = DateTime(2026, 11, 24, 12);
    expect(d.update(40, 10, t0), isFalse);
    expect(d.update(40, 50, t0.add(const Duration(seconds: 3))), isFalse);
    expect(d.update(40, 10, t0.add(const Duration(seconds: 5))), isFalse);
    expect(d.update(40, 10, t0.add(const Duration(seconds: 11))), isTrue);
    d.reset();
    expect(d.update(40, 10, t0), isFalse);
    expect(d.update(10, 10, t0.add(const Duration(seconds: 2))), isFalse);
    expect(d.update(40, 10, t0.add(const Duration(seconds: 4))), isFalse);
    expect(d.update(40, 10, t0.add(const Duration(seconds: 6))), isFalse);
  });

  group('T254 이탈: 다른 쪽을 향한 채 멀어지면 30m 전에도', () {
    final t0 = DateTime(2026, 12, 26, 17, 37, 7);
    // (초, 옆 거리 m)를 차례로 넣어 처음 참이 된 초. 없으면 null.
    int? fired(List<(int, double)> xs, {bool off = true, double acc = 10}) {
      final d = OffRouteDetector();
      for (final (sec, m) in xs) {
        if (d.update(m, acc, t0.add(Duration(seconds: sec)), headingOff: off)) {
          return sec;
        }
      }
      return null;
    }

    // 12/26 17:37:07~35 기록(11·24·41·55m, 오차 9~10m), 사이 값은 가운데로 채움.
    const real = [(0, 11.0), (5, 17.0), (10, 24.0), (14, 32.0), (19, 41.0), (24, 48.0), (28, 55.0)];

    test('12/26 기록: 10초에 이탈(방향이 맞으면 종전 규칙대로 24초)', () {
      expect(fired(real), 10);
      expect(fired(real, off: false), 24);
    });

    test('오차 안에서 흔들리거나 20m 안이면 이탈 아님', () {
      expect(fired([(0, 14), (5, 18), (10, 22), (15, 24)]), isNull);
      expect(fired([(0, 2), (5, 9), (10, 16), (15, 19)]), isNull);
    });

    test('도중에 가까워지거나 방향이 맞으면 처음부터 다시 센다', () {
      expect(fired([(0, 5), (5, 18), (10, 17), (15, 24)]), isNull);
      final d = OffRouteDetector();
      bool at(int s, double m, bool off) =>
          d.update(m, 8, t0.add(Duration(seconds: s)), headingOff: off);
      expect(at(0, 5, true), isFalse);
      expect(at(5, 12, false), isFalse);
      expect(at(10, 20, true), isFalse);
      expect(at(15, 25, true), isFalse);
    });

    test('8초 전이거나 3번이 안 되면 이탈 아님', () {
      expect(fired([(0, 5), (3, 15), (6, 28)]), isNull);
      expect(fired([(0, 5), (12, 28)]), isNull);
    });
  });

  group('T265 길에서 옆으로 멀어짐', () {
    final t0 = DateTime(2026, 12, 29);
    int? fired(List<(double, double, double)> xs, {double? back = 172, double acc = 5}) {
      final d = LeavingDetector();
      for (final (t, s, m) in xs) {
        if (d.update(RouteFix(s, m), acc,
            t0.add(Duration(milliseconds: (t * 1000).round())),
            back: back, hold: false)) {
          return t.round();
        }
      }
      return null;
    }

    // 게임 12/29 r1t_1: 4번째 연석을 지나쳐 옆으로 감. leave_dir.py 재생에서도 218초.
    const game = [(200.03, 125.7, 2.9), (206.54, 126.5, 4.4), (211.17, 126.5, 6.8), (213.76, 127.5, 9.5), (218.29, 127.5, 12.3), (220.87, 127.5, 15.3)];

    test('지나쳐 가면 말하고, 길 쪽을 보거나 나침반·GPS를 못 믿으면 말하지 않는다', () {
      expect(fired(game), 218);
      expect(fired(game, back: -80), isNull);
      expect(fired(game, back: null), isNull);
      expect(fired(game, acc: 30), isNull);
    });

    test('길을 따라 걸으며 옆 거리만 튀면 말하지 않는다', () {
      expect(fired([(0, 0, 3), (5, 7, 8), (10, 14, 13), (15, 21, 18)]), isNull);
    });

    test('15초 안에는 다시 말하지 않는다', () {
      final d = LeavingDetector();
      final said = [
        for (var i = 0; i <= 25; i += 5)
          if (d.update(RouteFix(50, i.toDouble()), 5, t0.add(Duration(seconds: i)),
              back: 180, hold: false))
            i
      ];
      expect(said, [10, 25]);
    });

    test('방향을 말한 뒤에는 그 뒤에 멀어진 것만 센다', () {
      final d = LeavingDetector();
      bool at(int s, double m) => d.update(
          RouteFix(24, m), 5, t0.add(Duration(seconds: s)),
          back: 180, hold: false);
      expect(at(0, 4), isFalse);
      expect(at(3, 8), isFalse);
      d.noteDirection();
      expect(at(5, 11), isFalse);
      expect(at(10, 12), isFalse);
      expect(at(12, 15), isTrue);
    });

    test('돌아갈 방위: 북쪽 길의 동쪽 12m에서는 서쪽', () {
      final g = RouteGeometry.fromTmap(geo);
      final back = g.bearingBack(const math.Point(12, 40));
      expect(back, closeTo(270, 1));
      expect(leavingMessage(clockOf(angleDiff(back, 90)), AppLanguage.ko),
          '길에서 멀어짐. 돌아갈 방향은 6시');
      expect(clockOf(angleDiff(back, 0)), 9);
    });
  });

  test('재탐색 제한: 30초 간격, 20번', () {
    final l = RerouteLimiter();
    final t0 = DateTime(2026, 11, 24, 12);
    expect(l.tryAcquire(t0), isTrue);
    expect(l.tryAcquire(t0.add(const Duration(seconds: 10))), isFalse);
    expect(l.tryAcquire(t0.add(const Duration(seconds: 31))), isTrue);
    var t = t0.add(const Duration(seconds: 31));
    for (var i = 0; i < 30; i++) {
      t = t.add(const Duration(seconds: 31));
      l.tryAcquire(t);
    }
    expect(l.count, 20);
  });

  group('T230 안내 하나씩·횡단보도 도착·시계 방향', () {
    // 북쪽 직선 150m에 횡단보도(40m)·왼쪽(50m)·오른쪽(60m)이 붙어 있는 길.
    Map<String, dynamic> straight(List<(double, int)> guides) => {
          'features': [
            line([
              [lon0, lat0],
              [lon0, lat0 + 150 / 110540],
            ]),
            for (final g in guides) pt(lat0 + g.$1 / 110540, lon0, g.$2),
          ]
        };

    test('다음 안내점 하나만 — 지나기 전엔 뒤 점을 말하지 않는다', () {
      final n = NavGuide(RouteGeometry.fromTmap(
          straight([(40, 211), (50, 12), (60, 13)])));
      expect(n.message(8, ko), '30미터 앞 횡단보도'); // 32m 앞
      expect(n.message(9, ko), isNull); // 종전엔 '40미터 앞 왼쪽'까지 이어서 말함
      expect(n.message(30, ko), '10미터 앞 횡단보도');
      expect(n.message(35, ko), isNull);
      expect(n.message(38, ko, atKerb: true), '경로상 횡단보도 근처'); // T236: 건너라고 하지 않음
      expect(n.message(40, ko), isNull); // 횡단보도를 지나기 전
      expect(n.message(46, ko), '경로는 왼쪽');
      expect(n.message(52, ko), isNull);
      expect(n.message(56, ko), '경로는 오른쪽');
    });

    test('나침반이 있으면 지점 안내를 지금 몸 기준 시계 방향으로', () {
      // 북쪽 100m 뒤 서쪽으로 꺾는 길(geo).
      expect(NavGuide(RouteGeometry.fromTmap(geo)).message(90, ko, heading: 0),
          '경로는 9시 방향');
      expect(NavGuide(RouteGeometry.fromTmap(geo)).message(90, ko, heading: 270),
          '경로는 12시 방향');
      expect(
          NavGuide(RouteGeometry.fromTmap(straight([(40, 212)])))
              .message(35, ko, heading: 0, atKerb: true),
          '건너는 방향은 12시');
      expect(
          NavGuide(RouteGeometry.fromTmap(straight([(40, 212)])))
              .message(35, ko, atKerb: true),
          '왼쪽에 횡단보도');
      expect(turnAtMessage(214, ko), '8시 방향에 횡단보도');
    });

    test('T261: 다가갈 때는 거리만, 연석에 닿으면 건너는 방향', () {
      NavGuide nav() => NavGuide(RouteGeometry.fromTmap(straight([(40, 212), (60, 12)])));
      final n = nav();
      expect(n.message(29, ko, heading: 90), '10미터 앞 횡단보도');
      expect(n.message(33, ko, heading: 90), isNull);
      expect(n.turnPending(33), isTrue, reason: '연석 전에는 "경로는 N시"도 쉰다');
      expect(n.message(37, ko, heading: 90, atKerb: true), '건너는 방향은 9시');
      n.finishAt(n.asking!);
      expect(n.message(38, ko, heading: 90, atKerb: true), isNull);
      // T263: 위치만 닿으면 방향을 말하지 않는다.
      final gps = nav();
      expect(gps.message(37, ko, heading: 90), '경로상 횡단보도 근처');
      expect(gps.message(39, ko, heading: 90), isNull);
      expect(gps.message(40, ko, heading: 90), isNull);
      expect(gps.message(42, ko, heading: 90, atKerb: true), '건너는 방향은 9시');
      // 방향을 말하지 못한 채 다 건넜으면 그 횡단보도를 다시 말하지 않는다.
      final c = nav();
      expect(c.message(30, ko), '10미터 앞 횡단보도');
      expect(c.message(38, ko, afterCrossing: true, crossed: true), '20미터 앞 왼쪽');
    });

    test('T267: 길을 따라가면 12m 안에서도 횡단보도의 왼쪽·오른쪽을 말한다', () {
      NavGuide nav(int t) => NavGuide(RouteGeometry.fromTmap(straight([(40, t)])));
      expect(nav(212).message(30, ko, heading: 20), '10미터 앞 왼쪽 횡단보도');
      expect(nav(213).message(30, ko, heading: 340), '10미터 앞 오른쪽 횡단보도');
      expect(nav(211).message(30, ko, heading: 0), '10미터 앞 횡단보도');
      expect(nav(212).message(30, ko, heading: 180), '10미터 앞 횡단보도',
          reason: '반대로 걷는 사람에게는 왼쪽이 아니다');
      expect(nav(212).message(30, ko), '10미터 앞 횡단보도');
      expect(nav(212).message(37, ko, heading: 0), '경로상 횡단보도 근처');
      // T279: 말하기 직전에 다시 정할 때도 쪽을 지킨다.
      expect(nav(212).preNow(0, 30, ko, heading: 20), '10미터 앞 왼쪽 횡단보도');
      expect(nav(212).preNow(0, 30, ko, heading: 180), '10미터 앞 횡단보도');
    });

    test('T267: 도착 말에 목적지 쪽', () {
      expect(arrivedMessage(ko), '목적지 근처');
      expect(arrivedMessage(ko, clock: 10), '목적지 근처, 10시 방향');
    });

    test('clockOf: 0°=12시, 오른쪽 +', () {
      expect([0, 14, 46, 60, 90, 180, -60, -90].map((a) => clockOf(a.toDouble())),
          [12, 12, 2, 2, 3, 6, 10, 9]);
    });

    test('targetBearing·turnPending', () {
      final n = NavGuide(RouteGeometry.fromTmap(geo));
      expect(n.targetBearing(10), closeTo(0, 1)); // 북쪽
      expect(n.turnPending(85), isTrue); // 15m 앞 회전, 아직 안 말함
      n.message(90, ko);
      expect(n.turnPending(90), isTrue); // T241: 요청만 하고 아직 말하지 않음
      n.finishAt(n.asking!);
      expect(n.turnPending(90), isFalse);
      expect(n.targetBearing(92), closeTo(270, 1)); // 말한 회전 뒤 서쪽
    });
  });

  group('T230 나침반·방향 확인', () {
    test('compassHeading: 세운 폰 후면이 자북 -> 진북 351.5°(편각 -8.5)', () {
      expect(compassHeading([0, 9.8, 0], [0, 0, -30]), closeTo(351.5, 0.1));
      expect(compassHeading([0, 0, 0], [0, 0, -30]), isNull);
    });

    test('circularStats·pickHeading: 퍼짐 크면 GPS', () {
      final st = circularStats([350, 10])!;
      expect(angleDiff(st.mean, 0).abs(), lessThan(0.01));
      expect(st.spread, lessThan(15));
      expect(pickHeading(st, 90), (heading: st.mean, src: 'compass'));
      expect(pickHeading(circularStats([0, 90, 180]), 90),
          (heading: 90.0, src: 'gps'));
      expect(pickHeading(null, null), (heading: null, src: 'none'));
    });

    test('HeadingCheck: 돈 뒤 맞으면 확인 1번, 걷는 중 어긋나면 시계 방향', () {
      final c = HeadingCheck();
      final t0 = DateTime(2026, 12, 11, 12);
      String? at(int ms, double h, {bool walking = false, bool hold = false}) =>
          c.update(t0.add(Duration(milliseconds: ms)),
              heading: h, target: 90, walking: walking, hold: hold, lang: ko);
      c.noteTurn(t0);
      expect(at(0, 80), isNull);
      expect(at(1600, 85), '경로 맞아요');
      expect(at(2000, 85), isNull); // 한 번만
      // 걷는 중 0°(목표 90°) 4초 -> "경로는 3시 방향", 15초 안엔 다시 안 함.
      expect(at(3000, 0, walking: true), isNull);
      expect(at(7100, 0, walking: true), '경로는 3시 방향');
      expect(at(12000, 0, walking: true), isNull);
      // 서 있으면(walking false)·횡단 중(hold)엔 말하지 않는다.
      expect(at(30000, 0), isNull);
      expect(at(40000, 0, walking: true, hold: true), isNull);
    });

    test('T284 HeadingCheck: 길을 등지고 멈춰 있으면 10초 뒤, 30초 간격으로 말한다', () {
      List<int> said(double heading, {bool standing = true}) {
        final c = HeadingCheck();
        final t0 = DateTime(2026);
        return [
          for (var s = 0; s <= 45; s++)
            if (c.update(t0.add(Duration(seconds: s)),
                    heading: heading,
                    target: 0,
                    walking: false,
                    standing: standing,
                    hold: false,
                    lang: AppLanguage.ko) !=
                null)
              s
        ];
      }

      expect(said(130), [10, 40]);
      expect(said(50), isEmpty); // 60도 안
      expect(said(130, standing: false), isEmpty); // 횡단보도 앞에서 기다림
    });

    test('T275 HeadingCheck: 30~60° 어긋난 채 5초 걸으면 말함, GPS가 같은 쪽일 때만', () {
      final t0 = DateTime(2026, 12, 30, 19);
      // 목표 353°, 나침반 311°(오른쪽 42°) — 게임 recd1 56초.
      List<String> run(double? course,
          {double heading = 311, bool walking = true, bool hold = false}) {
        final c = HeadingCheck();
        return [
          for (var i = 0; i <= 12; i++)
            c.update(t0.add(Duration(seconds: i)),
                heading: heading,
                target: 353,
                walking: walking,
                course: course,
                hold: hold,
                lang: ko)
        ].whereType<String>().toList();
      }

      expect(run(331), ['경로는 1시 방향']); // 12초 동안 한 번(15초 간격)
      expect(run(345), isEmpty); // GPS는 거의 맞음 = 나침반 오차일 수 있음
      expect(run(15), isEmpty); // GPS는 반대쪽
      expect(run(null), isEmpty);
      expect(run(331, heading: 325), isEmpty); // 28° — "경로 맞아요" 범위
      expect(run(331, walking: false), isEmpty);
      expect(run(331, hold: true), isEmpty);
    });
  });

  test('T276 ArrivedWatch: 도착 말 뒤 8m 넘게 다시 멀어지면 참, 다 왔으면 끝', () {
    final t0 = DateTime(2026, 12, 30, 21);
    DateTime at(int s) => t0.add(Duration(seconds: s));
    final w = ArrivedWatch(t0);
    expect(w.update(20, 8, at(1)), isFalse);
    expect(w.update(12, 8, at(9)), isFalse); // 가까워지는 중
    expect(w.update(19, 8, at(12)), isFalse); // 7m
    expect(w.update(21, 8, at(14)), isTrue);
    w.noteSaid(at(14));
    expect(w.update(30, 8, at(18)), isFalse, reason: '8초 간격');
    expect(w.update(29, 8, at(23)), isFalse);
    expect(w.update(38, 8, at(30)), isTrue); // 29m에서 다시 9m
    expect(w.done, isFalse);
    expect(w.update(41, 8, at(31)), isFalse);
    expect(w.done, isTrue, reason: '40m 넘으면 근처가 아니다');

    final near = ArrivedWatch(t0)..update(7, 8, at(3));
    expect(near.done, isTrue, reason: 'GPS 오차 안까지 갔으면 떠나도 말하지 않는다');
    final bad = ArrivedWatch(t0)..update(12, 8, at(3));
    expect(bad.update(35, 80, at(20)), isFalse, reason: '위치를 못 믿을 때');
  });

  test('T204 미니맵 방향: 걷는 중엔 GPS, 서면 직전 값, 처음엔 null', () {
    expect(gpsHeading(1.2, 90, null), 90);
    expect(gpsHeading(0.3, 90, 45), 45);
    expect(gpsHeading(0.3, 90, null), isNull);
    expect(gpsHeading(1.2, -1, 45), 45); // 방향 없음(-1)
  });
}
