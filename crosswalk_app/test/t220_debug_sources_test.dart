import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:crosswalk_app/screens/camera_screen.dart';
import 'package:crosswalk_app/services/event_log.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/walk_info.dart';

// T220(시뮬레이터 PR1): 덮어쓰기 자리 — 기본 null, 둘 다 넣었을 때만 가짜 입출력.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // route_nav_test.dart와 같은 가상 경로: (37,127)에서 북쪽 100m, 왼쪽으로 50m.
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

  tearDown(() async {
    await WalkInfoService.instance.stop();
    WalkInfoService.debugPositionSource = null;
    WalkInfoService.debugHttpGet = null;
    CameraScreen.debugFrameSource = null;
  });

  test('① 덮어쓰기 자리 기본값은 모두 null(배포 동작 그대로)', () {
    expect(CameraScreen.debugFrameSource, isNull);
    expect(WalkInfoService.debugPositionSource, isNull);
    expect(WalkInfoService.debugHttpGet, isNull);
  });

  test('하나만 넣으면 지금처럼 키 확인에서 끝난다(no_key)', () async {
    final fb = FeedbackService();
    WalkInfoService.debugPositionSource = () => const Stream.empty();
    expect(await WalkInfoService.instance.start(fb), 'no_key');
    WalkInfoService.debugPositionSource = null;
    WalkInfoService.debugHttpGet = (uri, headers) async => {};
    expect(await WalkInfoService.instance.start(fb), 'no_key');
    expect(WalkInfoService.instance.running, isFalse);
  });

  // 실제 비동기로 돈다: FeedbackService 대기열은 실제 시계(DateTime.now)로 간격을 재서
  // testWidgets의 가짜 시간에서는 대기 타이머가 끝나지 않는다.
  test('②③ 위치 스트림 → _onPosition 안내, debugHttpGet GeoJSON → fromTmap',
      () async {
    EventLog.instance.clearForTest();
    final positions = StreamController<Position>();
    final calls = <String>[];
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async {
      calls.add(uri.path);
      // 경로만 GeoJSON, 나머지(역지오코딩 등)는 빈 응답 → 조용히 끝난다.
      return uri.path == '/tmap/routes/pedestrian' ? geo : <String, dynamic>{};
    };
    // TTS 채널이 테스트에 없으므로 바로 성공으로 답한다.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('flutter_tts'), (_) async => 1);
    final fb = FeedbackService();
    final w = WalkInfoService.instance;

    expect(await w.start(fb), isNull);
    expect(w.running, isTrue);

    positions.add(at(0));
    await pumpEventQueue();
    expect(calls, contains('/tmap/geo/reversegeocoding'));

    // ③ 경로 POST도 debugHttpGet으로 → RouteGeometry.fromTmap.
    expect(
        await w.startRouteTo(Place('목적지', lat0 + dLat100, lon0 - dLon50, 150)),
        isNull);
    expect(calls, contains('/tmap/routes/pedestrian'));
    expect(w.nav!.geo.length, closeTo(150, 0.5));
    expect(w.nav!.geo.guides.map((g) => g.turnType), [200, 12, 201]);

    // ② 65m 지점 위치 → _onPosition → _updateRoute → 예고 안내.
    positions.add(at(65));
    await pumpEventQueue();
    final turns = EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'walk.turn')
        .map((m) => m['text'])
        .toList();
    expect(turns, contains('40미터 앞 왼쪽'));

    await w.stop();
    await positions.close();
    await fb.dispose();
  });
}
