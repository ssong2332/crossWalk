import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:crosswalk_app/services/audio_policy.dart';
import 'package:crosswalk_app/services/event_log.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/walk_info.dart';

// 감사 12/06 5·8번: 경로 요청 중 안내 끝, 껐다 켠 뒤 옛 위치.
// t220_debug_sources_test.dart와 같은 가상 경로·덮어쓰기 자리를 쓴다.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const lat0 = 37.0, lon0 = 127.0;
  final dLat100 = 100 / 110540;
  final dLon50 = 50 / (111320 * math.cos(lat0 * math.pi / 180));
  final geo = {
    'features': [
      {
        'type': 'Feature',
        'geometry': {
          'type': 'LineString',
          'coordinates': [
            [lon0, lat0],
            [lon0, lat0 + dLat100],
            [lon0 - dLon50, lat0 + dLat100],
          ]
        },
        'properties': {'facilityType': '11'},
      },
    ]
  };
  Position at(double northM, {double eastM = 0, double heading = 0}) => Position(
        latitude: lat0 + northM / 110540,
        longitude: lon0 + eastM / (111320 * math.cos(lat0 * math.pi / 180)),
        timestamp: DateTime.now(),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: heading,
        headingAccuracy: 0,
        speed: 1,
        speedAccuracy: 0,
      );
  final dest = Place('목적지', lat0 + dLat100, lon0 - dLon50, 150);

  setUp(() {
    EventLog.instance.clearForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('flutter_tts'), (_) async => 1);
  });
  tearDown(() async {
    await WalkInfoService.instance.stop();
    WalkInfoService.debugPositionSource = null;
    WalkInfoService.debugHttpGet = null;
  });

  test('T249: 표준데이터가 실패해도 멈추지 않고 상태 코드를 남긴다', () async {
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async {
      if (uri.path == '/tmap/geo/reversegeocoding') {
        return {
          'addressInfo': {'city_do': '경기도', 'gu_gun': '성남시 분당구'}
        };
      }
      throw const HttpException('HTTP 500');
    };
    final w = WalkInfoService.instance;
    expect(await w.start(FeedbackService()), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    final lines = EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .toList();
    expect(lines.singleWhere((m) => m['ev'] == 'walk.error'),
        allOf(containsPair('where', 'std'), containsPair('e', 'HTTP 500')));
    expect(lines.where((m) => m['ev'] == 'walk.data'), hasLength(1));
    await positions.close();
  });

  // signlamp 쪽은 키가 있어야 요청한다: --dart-define=GG_KEY=x 로 돌릴 때만 시험.
  for (final (failing, skip) in [
    ('/openapi/tn_pubr_public_crosswalk_api', false),
    ('/Signlamp', kGgKey.isEmpty),
  ]) {
    test('T254: $failing만 실패하면 그쪽만 다시 받고, 받은 쪽은 그대로 둔다', () async {
      var down = true;
      final calls = <String>[];
      WalkInfoService.debugPositionSource = () => const Stream<Position>.empty();
      WalkInfoService.debugHttpGet = (uri, headers) async {
        if (uri.path == '/tmap/geo/reversegeocoding') {
          return {
            'addressInfo': {'city_do': '경기도', 'gu_gun': failing}
          };
        }
        calls.add(uri.path);
        if (down && uri.path == failing) throw const HttpException('HTTP 500');
        return <String, dynamic>{}; // 0건으로 성공.
      };
      final w = WalkInfoService.instance;
      await w.refreshArea(lat0, lon0);
      expect(calls, contains(failing));
      calls.clear();
      down = false;
      await w.refreshArea(lat0, lon0);
      expect(calls, [failing]);
      calls.clear();
      await w.refreshArea(lat0, lon0);
      expect(calls, isEmpty);
      final data = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'walk.data')
          .toList();
      final key = failing == '/Signlamp' ? 'signlamp' : 'std';
      expect(data.map((m) => m[key]), [null, 0]);
    }, skip: skip);
  }

  test('5번: 경로 응답을 기다리는 사이 안내를 끝내면 늦은 응답을 버린다', () async {
    final positions = StreamController<Position>();
    final route = Completer<Map<String, dynamic>>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) =>
        uri.path == '/tmap/routes/pedestrian'
            ? route.future
            : Future.value(<String, dynamic>{});
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();

    final pending = w.startRouteTo(dest);
    w.stopRoute(); // 사용자가 "경로 안내 끝"
    route.complete(geo);
    expect(await pending, 'stale');
    expect(w.nav, isNull, reason: '끈 안내가 되살아나면 안 된다');
    expect(
        EventLog.instance.earlyLines
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .where((m) => m['ev'] == 'walk.route_start'),
        isEmpty);
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  test('8번: 껐다 켜면 새 위치를 받기 전에는 경로를 잡지 않는다', () async {
    var positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    await w.stop();
    await positions.close();

    positions = StreamController<Position>();
    expect(await w.start(fb), isNull);
    expect(await w.startRouteTo(dest), 'no_position');
    positions.add(at(10));
    await pumpEventQueue();
    expect(await w.startRouteTo(dest), isNull);
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  // 북쪽 경로에서 동쪽으로 걸으면 30m 전(25m)에 다시 찾고, 북쪽을 보면 찾지 않는다.
  for (final (heading, n) in [(90.0, 1), (0.0, 0)]) {
    test('T254: 진행 방향 $heading도로 옆 25m까지 멀어지면 재탐색 $n번', () async {
      final positions = StreamController<Position>();
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async =>
          uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
      final fb = FeedbackService();
      final w = WalkInfoService.instance;
      expect(await w.start(fb), isNull);
      positions.add(at(30));
      await pumpEventQueue();
      expect(await w.startRouteTo(dest), isNull);
      for (final (eastM, wait) in [(5.0, 4100), (15.0, 4100), (25.0, 0)]) {
        positions.add(at(30, eastM: eastM, heading: heading));
        await Future<void>.delayed(Duration(milliseconds: wait));
      }
      await pumpEventQueue();
      expect(
          EventLog.instance.earlyLines
              .map((l) => jsonDecode(l) as Map<String, dynamic>)
              .where((m) => m['ev'] == 'walk.offroute'),
          hasLength(n));
      await w.stop();
      await positions.close();
      await fb.dispose();
    });
  }

  // T265: 북쪽 길에서 동쪽을 보고 옆으로 가면 돌아갈 방향을 말하고, 바로 뒤에 앞쪽 경로
  // 방향("경로는 9시")을 섞어 말하지 않는다.
  test('T265: 길에서 옆으로 멀어지면 몸 기준 돌아갈 방향을 말한다', () async {
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(30));
    await pumpEventQueue();
    expect(await w.startRouteTo(dest), isNull);
    for (var i = 0; i < 10; i++) {
      w.onHeading(90);
    }
    List<Object?> texts(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .map((m) => m['text'])
        .toList();
    positions.add(at(30, eastM: 4, heading: 90));
    await Future<void>.delayed(const Duration(milliseconds: 4600));
    positions.add(at(30, eastM: 12, heading: 90));
    await pumpEventQueue();
    expect(texts('walk.leave'), ['길에서 멀어짐. 돌아갈 방향은 6시']);
    final before = texts('walk.heading').length;
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      w.onHeading(90);
    }
    expect(texts('walk.heading'), hasLength(before));
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  // T254: 반경 검색이 오류(204 추정)거나 이름 맞는 곳이 없으면 전국 검색으로 넘어간다.
  for (final (nearName, reqs, first) in [
    ('스타필드 안성', 1, '스타필드 안성'),
    ('김밥집', 2, '김밥집'),
    (null, 2, '스타필드 서울'),
  ]) {
    test('T254: 가까운 결과가 $nearName이면 요청 $reqs번', () async {
      final positions = StreamController<Position>();
      final queries = <Map<String, String>>[];
      Map<String, dynamic> poi(String name, double northM) => {
            'searchPoiInfo': {
              'pois': {
                'poi': [
                  {
                    'name': name,
                    'frontLat': '${lat0 + northM / 110540}',
                    'frontLon': '$lon0'
                  }
                ]
              }
            }
          };
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async {
        if (uri.path != '/tmap/pois') return <String, dynamic>{};
        queries.add(uri.queryParameters);
        if (!uri.queryParameters.containsKey('radius')) {
          return poi('스타필드 서울', 65000);
        }
        if (nearName == null) throw const HttpException('HTTP 204');
        return poi(nearName, 1100);
      };
      final w = WalkInfoService.instance;
      expect(await w.start(FeedbackService()), isNull);
      positions.add(at(0));
      await pumpEventQueue();
      final r = await w.searchPlaces('스타필드');
      expect(r.why, isNull);
      expect(r.places.first.name, first);
      expect(queries, hasLength(reqs));
      expect(queries.first, containsPair('searchtypCd', 'R'));
      expect(queries.first, containsPair('radius', '33'));
      expect(queries.first, containsPair('centerLat', '$lat0'));
      expect(queries.first, containsPair('centerLon', '$lon0'));
      await positions.close();
    });
  }

  test('T246: routeFix는 경로 안내 중에만 있고 마지막 위치를 준다', () async {
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    expect(w.routeFix, isNull);
    expect(await w.startRouteTo(dest), isNull);
    positions.add(at(10));
    await pumpEventQueue();
    final f = w.routeFix!;
    expect(f.geo, same(w.nav!.geo));
    expect(f.me.y, closeTo(10, 0.01));
    expect(f.acc, 5);
    w.stopRoute();
    expect(w.routeFix, isNull);
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  // T239: 시뮬 12/23 auto_m1_9 — hold가 풀릴 때 서 있어 새 위치가 없으면 안내가 안 나왔다.
  // T257: 12/26 17:28:32 — 꺾는 곳이 12m 밖이면 예고를 내고, 뒤의 지점 안내도 막지 않는다.
  for (final (after, lastM, said) in [
    ('none', 97.0, ['경로는 왼쪽']),
    ('crossed', 97.0, ['경로는 왼쪽']),
    ('crossed', 82.0, ['20미터 앞 왼쪽']),
  ]) {
    test('T239: 횡단이 $after로 끝나면 마지막 위치(${lastM}m)로 길 안내를 다시 정한다', () async {
      final turnGeo = {
        'features': [
          ...geo['features']!,
          {
            'type': 'Feature',
            'geometry': {
              'type': 'Point',
              'coordinates': [lon0, lat0 + dLat100]
            },
            'properties': {'turnType': 12},
          },
        ]
      };
      List<Object?> turns() => EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'walk.turn')
          .map((m) => m['text'])
          .toList();
      final positions = StreamController<Position>();
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async =>
          uri.path == '/tmap/routes/pedestrian' ? turnGeo : <String, dynamic>{};
      final fb = FeedbackService();
      final w = WalkInfoService.instance;
      expect(await w.start(fb), isNull);
      positions.add(at(0));
      await pumpEventQueue();
      expect(await w.startRouteTo(dest), isNull);

      unawaited(fb.alert('front', 0.9));
      positions.add(at(lastM));
      await pumpEventQueue();
      expect(turns(), isEmpty, reason: '횡단 중에는 막는다');

      unawaited(fb.alert(after, 0.9));
      await pumpEventQueue();
      expect(turns(), said);

      unawaited(fb.alert('none', 0.9));
      positions.add(at(100));
      await pumpEventQueue();
      expect(turns(), {...said, '경로는 왼쪽'}.toList(),
          reason: '꺾기 안내는 한 번만 나온다');
      // T257: 횡단이 시작·끝난 순간의 자리가 남는다.
      final marks = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'walk.pos' && m['why'] != null)
          .toList();
      expect(marks.map((m) => m['why']), ['cw_on', 'cw_off']);
      expect(marks.first['s'], lastM.round());
      expect(marks.first['age'], isNotNull);

      await w.stop();
      await positions.close();
      await fb.dispose();
    });
  }

  test('T261: 서 있어도 카메라가 연석을 보는 순간 횡단보도 안내를 정한다', () async {
    final cwGeo = {
      'features': [
        ...geo['features']!,
        {
          'type': 'Feature',
          'geometry': {
            'type': 'Point',
            'coordinates': [lon0, lat0 + dLat100 * 0.5]
          },
          'properties': {'turnType': 212},
        },
      ]
    };
    List<Object?> turns() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'walk.turn')
        .map((m) => m['text'])
        .toList();
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? cwGeo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    expect(await w.startRouteTo(dest), isNull);
    positions.add(at(40));
    await pumpEventQueue();
    expect(turns(), ['10미터 앞 횡단보도']);
    unawaited(fb.alert('approach', 0.9)); // 새 위치 없음
    await pumpEventQueue();
    expect(turns(), hasLength(1), reason: '나침반이 없으면 방향을 말하지 않는다');
    // 몸을 돌리는 중(퍼짐 큼)에는 말하지 않고, 멈추면 그 방향으로 말한다. 길은 북쪽.
    for (var i = 0; i < 10; i++) {
      w.onHeading(i * 9.0);
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
    w.onHeading(90);
    await pumpEventQueue();
    expect(turns(), hasLength(1));
    for (var i = 0; i < 10; i++) {
      w.onHeading(90);
    }
    // T277: 횡단보도가 바로 앞에 없으면 방향을 말하지 않는다.
    fb.noteFrontCrosswalk(0.04, DateTime.now());
    await Future<void>.delayed(const Duration(milliseconds: 250));
    w.onHeading(90);
    await pumpEventQueue();
    expect(turns(), hasLength(1));
    fb.noteFrontCrosswalk(0.29, DateTime.now());
    await Future<void>.delayed(const Duration(milliseconds: 250));
    w.onHeading(90);
    await pumpEventQueue();
    expect(turns(), ['10미터 앞 횡단보도', '건너는 방향은 9시']);
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  test('T257: 다 건넌 말에 다음 길이 최소 간격 없이 이어지고, 보통 꺾기 안내는 기다린다', () async {
    final fb = FeedbackService();
    final now = DateTime.now();
    fb.audioPolicy.markFinished(FeedbackPriority.p1, now, now);
    List<Object?> spoken() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'say' && m['act'] == 'speakNow')
        .map((m) => m['text'])
        .toList();
    fb.announceTurn('경로는 왼쪽', () => '경로는 왼쪽', ({required again}) {});
    expect(spoken(), isEmpty, reason: '보통은 최소 간격을 기다린다');
    fb.announceTurn('20미터 앞 왼쪽', () => '20미터 앞 왼쪽', ({required again}) {},
        skipGap: true);
    expect(spoken(), ['20미터 앞 왼쪽']);
    await pumpEventQueue();
    await fb.dispose();
  });

  test('T241: 기다리던 꺾기 안내는 횡단에 들어가면 말하지 않고, 다 건너면 다시 정한다', () async {
    final turnGeo = {
      'features': [
        ...geo['features']!,
        {
          'type': 'Feature',
          'geometry': {
            'type': 'Point',
            'coordinates': [lon0, lat0 + dLat100]
          },
          'properties': {'turnType': 12},
        },
      ]
    };
    List<Object?> texts(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .map((m) => m['text'])
        .toList();
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? turnGeo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    expect(await w.startRouteTo(dest), isNull);

    fb.audioPolicy.markStarted(FeedbackPriority.p0, message: 'x');
    positions.add(at(97));
    await pumpEventQueue();
    expect(texts('walk.turn'), ['경로는 왼쪽']);
    expect(w.nav!.asking, isNotNull);

    unawaited(fb.alert('front', 0.9));
    final now = DateTime.now();
    fb.audioPolicy.markFinished(FeedbackPriority.p0, now, now);
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(w.nav!.asking, isNull);
    expect(texts('say.cancel'), contains('경로는 왼쪽'));

    unawaited(fb.alert('crossed', 0.9));
    await pumpEventQueue();
    expect(texts('walk.turn'), ['경로는 왼쪽', '경로는 왼쪽']);

    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  // T266: 게임 12/30 voice3_A2(0.2초)·B3(0.5초) — 도착 말이 경고에 끊기면 안내도 끝나 있었다.
  test('T266: 도착 말이 끊기면 다시 말하고, 다 말한 뒤에 안내를 끝낸다', () async {
    final said = <String>[];
    Completer<int>? talking;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_tts'), (c) async {
      if (c.method == 'stop' && !(talking?.isCompleted ?? true)) {
        talking!.complete(1);
      }
      if (c.method != 'speak') return 1;
      final a = c.arguments;
      said.add(a is Map ? a['text'] as String : a as String);
      return (talking = Completer<int>()).future;
    });
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    expect(await w.startRouteTo(dest), isNull);
    positions.add(at(100, eastM: -40)); // 끝 10m 앞
    await pumpEventQueue();
    expect(said, ['목적지 근처']);
    expect(w.nav, isNotNull, reason: '아직 다 말하지 않았다');
    unawaited(fb.alert('left', 0.9)); // P0가 끊는다
    await pumpEventQueue();
    expect(w.nav, isNotNull);
    expect(w.nav!.arrived, isTrue);
    unawaited(fb.alert('none', 0.9)); // 횡단 아님
    for (var i = 0; i < 40 && said.where((t) => t == '목적지 근처').length < 2; i++) {
      if (said.last != '목적지 근처' && !talking!.isCompleted) talking!.complete(1);
      if (i % 5 == 0) positions.add(at(100, eastM: -40));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    expect(said.where((t) => t == '목적지 근처'), hasLength(2), reason: '$said');
    talking!.complete(1);
    await pumpEventQueue();
    expect(w.nav, isNull);
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  test('T281: 횡단보도 예고가 차도 주의에 끊기면 지금 거리로 다시 말하고, 되풀이 차도에는 안 끊긴다', () async {
    final said = <String>[];
    Completer<int>? talking;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_tts'), (c) async {
      if (c.method == 'stop' && !(talking?.isCompleted ?? true)) {
        talking!.complete(1);
      }
      if (c.method != 'speak') return 1;
      final a = c.arguments;
      said.add(a is Map ? a['text'] as String : a as String);
      return (talking = Completer<int>()).future;
    });
    final cwGeo = {
      'features': [
        ...geo['features']!,
        {
          'type': 'Feature',
          'geometry': {
            'type': 'Point',
            'coordinates': [lon0, lat0 + dLat100 * 0.5]
          },
          'properties': {'turnType': 212},
        },
      ]
    };
    final positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async =>
        uri.path == '/tmap/routes/pedestrian' ? cwGeo : <String, dynamic>{};
    final fb = FeedbackService();
    final w = WalkInfoService.instance;
    expect(await w.start(fb), isNull);
    positions.add(at(0));
    await pumpEventQueue();
    expect(await w.startRouteTo(dest), isNull);
    positions.add(at(20)); // 횡단보도 30m 앞
    await pumpEventQueue();
    expect(said, hasLength(1));
    expect(said.last, startsWith('30미터 앞'));
    await fb.sayRoad('차도 주의', 0);
    await pumpEventQueue();
    expect(said.last, '차도 주의');
    positions.add(at(30)); // 그사이 10m 더 걸음
    await pumpEventQueue();
    talking!.complete(1);
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(said, hasLength(3));
    expect(said.last, startsWith('20미터 앞'));
    await fb.sayRoad('차도 주의', 0);
    await pumpEventQueue();
    expect(said, hasLength(3), reason: '되풀이 차도는 진동만');
    talking!.complete(1);
    await pumpEventQueue();
    await w.stop();
    await positions.close();
    await fb.dispose();
  });

  test('T278: 연석에 서 있는데 횡단보도가 옆 칸에만 보이면 그쪽을 말한다', () async {
    // (왼, 앞, 오, 서 있음) → 말. 셋째는 바로 앞, 넷째는 걷는 중.
    for (final (l, f, r, standing, want) in [
      (0.95, 0.19, 0.0, true, '왼쪽에 횡단보도'),
      (0.0, 0.0, 0.75, true, '오른쪽에 횡단보도'),
      (1.0, 0.97, 0.77, true, null),
      (0.0, 0.0, 0.75, false, null),
    ]) {
      EventLog.instance.clearForTest();
      final positions = StreamController<Position>();
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async =>
          uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
      final fb = FeedbackService();
      final w = WalkInfoService.instance;
      expect(await w.start(fb), isNull);
      positions.add(at(0));
      await pumpEventQueue();
      expect(await w.startRouteTo(dest), isNull);
      unawaited(fb.alert('approach', 0.9));
      final t0 = DateTime.now().subtract(const Duration(seconds: 4));
      for (var ms = 0; ms <= 4000; ms += 66) {
        fb.addAccelerometer(0, 0, standing || ms % 132 == 0 ? 9.81 : 5,
            t0.add(Duration(milliseconds: ms)));
      }
      // 조금 전 한 번 앞에 보였어도 지금 옆에만 보이면 바로 앞이 아니다.
      fb.noteFrontCrosswalk(0.6, DateTime.now());
      for (var i = 0; i < 2; i++) {
        fb.noteFrontCrosswalk(f, DateTime.now(), left: l, right: r);
      }
      expect(fb.crosswalkInFront(DateTime.now()), f > 0.5);
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        w.onHeading(0);
      }
      final said = EventLog.instance.earlyLines
          .map((x) => jsonDecode(x) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'walk.turn' && m['why'] == 'side')
          .map((m) => m['text'])
          .toList();
      expect(said, want == null ? isEmpty : [want], reason: '$l/$f/$r');
      await w.stop();
      await positions.close();
      await fb.dispose();
    }
  });

  test('T282: 멈춰 있고 경로 횡단보도가 가까우면 화면 전체로 본 쪽을 말한다', () async {
    final cwGeo = {
      'features': [
        ...geo['features']!,
        {
          'type': 'Feature',
          'geometry': {
            'type': 'Point',
            'coordinates': [lon0, lat0 + dLat100 * 0.5]
          },
          'properties': {'turnType': 212},
        },
      ]
    };
    // (북쪽 m, 몫, 가로, 앞 칸, 본 횟수, 서 있음) → 말. 둘째 줄은 마지막 판정이 '앞에 횡단보도'인
    // 채 판정이 끊긴 경우(게임 recm602).
    for (final (cls, m, all, x, front, n, standing, want) in [
      ('none', 42.0, 0.05, 0.8, 0.0, 3, true, '오른쪽에 횡단보도'),
      ('approach', 42.0, 0.05, 0.8, 0.0, 3, true, '오른쪽에 횡단보도'),
      ('front', 42.0, 0.05, 0.8, 0.0, 3, true, null), // 횡단보도 위
      ('none', 42.0, 0.05, 0.2, 0.0, 3, true, '왼쪽에 횡단보도'),
      ('none', 42.0, 0.05, 0.8, 0.0, 2, true, null), // 아직 두 번
      ('none', 42.0, 0.02, 0.8, 0.0, 3, true, null), // 너무 작음
      ('none', 42.0, 0.05, 0.5, 0.0, 3, true, null), // 가운데
      ('none', 42.0, 0.30, 0.8, 0.4, 3, true, null), // 바로 앞에도 있음
      ('none', 42.0, 0.05, 0.8, 0.0, 3, false, null), // 걷는 중
      ('none', 20.0, 0.05, 0.8, 0.0, 3, true, null), // 경로 횡단보도가 30m 앞
    ]) {
      EventLog.instance.clearForTest();
      final positions = StreamController<Position>();
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async =>
          uri.path == '/tmap/routes/pedestrian' ? cwGeo : <String, dynamic>{};
      final fb = FeedbackService();
      final w = WalkInfoService.instance;
      expect(await w.start(fb), isNull);
      positions.add(at(0));
      await pumpEventQueue();
      expect(await w.startRouteTo(dest), isNull);
      unawaited(fb.alert(cls, 0.9));
      positions.add(at(m));
      await pumpEventQueue();
      final t0 = DateTime.now().subtract(const Duration(seconds: 4));
      for (var ms = 0; ms <= 4000; ms += 66) {
        fb.addAccelerometer(0, 0, standing || ms % 132 == 0 ? 9.81 : 5,
            t0.add(Duration(milliseconds: ms)));
      }
      for (var i = 0; i < n; i++) {
        fb.noteFrontCrosswalk(front, DateTime.now());
        fb.noteFarCrosswalk(all, x, front);
      }
      for (var i = 0; i < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        w.onHeading(0);
      }
      final said = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((e) => e['ev'] == 'walk.turn' && e['why'] == 'side')
          .map((e) => e['text'])
          .toList();
      expect(said, want == null ? isEmpty : [want],
          reason: '$cls/$m/$all/$x/$front/$n/$standing');
      await w.stop();
      await positions.close();
      await fb.dispose();
    }
  });

  test('T276: 도착을 말한 뒤 목적지에서 멀어지면 쪽을 다시 말하고, 안내를 끄면 말하지 않는다', () async {
    List<String> said() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'say' && m['act'] == 'speakNow')
        .map((m) => m['text'] as String)
        .toList();
    for (final off in [false, true]) {
      EventLog.instance.clearForTest();
      final positions = StreamController<Position>();
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async =>
          uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
      final fb = FeedbackService();
      final w = WalkInfoService.instance;
      expect(await w.start(fb), isNull);
      positions.add(at(0));
      await pumpEventQueue();
      expect(await w.startRouteTo(dest), isNull);
      Future<void> walk(Position p, int halfSeconds) async {
        for (var i = 0; i < halfSeconds; i++) {
          w.onHeading(0);
          if (i % 2 == 0) positions.add(p);
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }

      for (var i = 0; i < 10; i++) {
        w.onHeading(0);
      }
      await walk(at(100, eastM: -35), 10); // 목적지 15m 앞
      expect(said(), ['목적지 근처, 9시 방향']);
      expect(w.nav, isNull);
      if (off) w.stopRoute();
      await walk(at(100, eastM: -24), off ? 12 : 10); // 26m로 멀어짐
      expect(said(), hasLength(off ? 1 : 2), reason: 'off=$off ${said()}');
      await w.stop();
      await positions.close();
      await fb.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  // T267: (길에서 옆으로 m, 몸 방향, 끝까지 남은 m) → 나와야 할 말.
  for (final (name, pos, heading, said) in [
    ('도착: 15m 앞 목적지는 왼쪽', at(100, eastM: -35), 0.0, '목적지 근처, 9시 방향'),
    ('도착: 6m 앞이면 GPS 오차 안이라 쪽을 뺀다', at(100, eastM: -44), 0.0, '목적지 근처'),
    ('길에서 14m, 길과 반대로 걸으면 돌아갈 쪽', at(40, eastM: 14), 180.0, '길에서 멀어짐. 돌아갈 방향은 3시'),
    ('길에서 4m면 전처럼 길이 뻗은 쪽', at(40, eastM: 4), 180.0, '경로는 6시 방향'),
    ('이미 돌아가는 중이면 말하지 않는다', at(40, eastM: 14), 270.0, null),
  ]) {
    test('T267 $name', () async {
      final positions = StreamController<Position>();
      WalkInfoService.debugPositionSource = () => positions.stream;
      WalkInfoService.debugHttpGet = (uri, headers) async =>
          uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
      final fb = FeedbackService();
      final w = WalkInfoService.instance;
      expect(await w.start(fb), isNull);
      positions.add(at(0));
      await pumpEventQueue();
      expect(await w.startRouteTo(dest), isNull);
      for (var i = 0; i < 10; i++) {
        w.onHeading(heading);
      }
      positions.add(pos);
      await pumpEventQueue();
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        w.onHeading(heading);
      }
      final texts = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'say' && m['act'] == 'speakNow')
          .map((m) => m['text'])
          .toList();
      expect(texts, said == null ? isEmpty : [said]);
      await w.stop();
      await positions.close();
      await fb.dispose();
    });
  }
}
