import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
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
  Position at(double northM) => Position(
        latitude: lat0 + northM / 110540,
        longitude: lon0,
        timestamp: DateTime.now(),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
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
}
