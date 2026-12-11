import 'dart:async';

import 'package:crosswalk_app/localization/app_strings.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/voice_search.dart';
import 'package:crosswalk_app/services/walk_info.dart';
import 'package:crosswalk_app/widgets/walk_info_section.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

// T231: 목적지 — 낭독 중에도 고르기, 화면 아무 곳 탭으로 고르기, 말로 검색.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const lat0 = 37.0, lon0 = 127.0;
  final dLat100 = 100 / 110540;
  // t220_debug_sources_test.dart와 같은 가상 경로(북쪽 100m).
  final geo = {
    'features': [
      {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [lon0, lat0]
        },
        'properties': {'turnType': 200},
      },
      {
        'type': 'Feature',
        'geometry': {
          'type': 'LineString',
          'coordinates': [
            [lon0, lat0],
            [lon0, lat0 + dLat100],
          ]
        },
        'properties': {'facilityType': '11'},
      },
      {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [lon0, lat0 + dLat100]
        },
        'properties': {'turnType': 201},
      },
    ]
  };
  final pois = {
    'searchPoiInfo': {
      'pois': {
        'poi': [
          {'name': '시청역', 'frontLat': '${lat0 + dLat100}', 'frontLon': '$lon0'},
          {'name': '시청', 'frontLat': '${lat0 + 3 * dLat100}', 'frontLon': '$lon0'},
        ]
      }
    }
  };
  final here = Position(
      latitude: lat0,
      longitude: lon0,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 1,
      speedAccuracy: 0);

  late List<String> calls; // debugHttpGet이 받은 경로
  late List<String> spoken; // TTS speak 문구
  late List<Completer<Object?>> playing; // 끝나지 않은 speak(낭독 중)
  late StreamController<Position> positions;
  late FeedbackService fb;
  const usage = '화면을 한 번 누르면 다음, 두 번 누르면 선택, 길게 누르면 취소';

  setUp(() {
    calls = [];
    spoken = [];
    playing = [];
    positions = StreamController<Position>();
    WalkInfoService.debugPositionSource = () => positions.stream;
    WalkInfoService.debugHttpGet = (uri, headers) async {
      calls.add(uri.path);
      if (uri.path == '/tmap/pois') return pois;
      if (uri.path == '/tmap/routes/pedestrian') return geo;
      return <String, dynamic>{};
    };
    // speak는 끝나지 않는다 = 낭독 중. stop 등은 바로 성공.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_tts'), (c) {
      if (c.method == 'speak') {
        spoken.add('${c.arguments}');
        final done = Completer<Object?>();
        playing.add(done);
        return done.future;
      }
      return Future.value(1);
    });
  });

  tearDown(() async {
    await WalkInfoService.instance.stop();
    WalkInfoService.debugPositionSource = null;
    WalkInfoService.debugHttpGet = null;
    VoiceSearch.debugListen = null;
    // 듣는 쪽이 없으면(위젯을 안 그린 테스트) close가 끝나지 않으므로 기다리지 않는다.
    unawaited(positions.close());
  });

  /// 보행 정보를 켜고 위치 하나를 받은 뒤 목적지 화면을 그린다.
  Future<void> open(WidgetTester t) async {
    fb = FeedbackService();
    expect(await WalkInfoService.instance.start(fb), isNull);
    positions.add(here);
    await t.pump();
    await t.pumpWidget(MaterialApp(
        home: DestinationScreen(feedback: fb, language: AppLanguage.ko)));
  }

  Future<void> search(WidgetTester t) async {
    await t.enterText(find.byType(TextField), '시청');
    await t.tap(find.text('목적지 찾기'));
    await t.pump();
    await t.pump();
    expect(calls, contains('/tmap/pois'));
  }

  /// 끝나지 않은 speak를 끝내고 남은 타이머를 흘려보낸다(테스트 끝 정리).
  Future<void> finish(WidgetTester t) async {
    for (final c in playing) {
      if (!c.isCompleted) c.complete(1);
    }
    await t.pump(const Duration(seconds: 11));
  }

  testWidgets('(a) 결과 낭독이 끝나지 않았어도 목록을 누르면 바로 안내를 시작한다', (t) async {
    await open(t);
    await search(t);
    // 목록 낭독이 재생 중(끝나지 않음)이고 끝에 사용법이 붙는다.
    expect(spoken.last, startsWith('검색 결과 2곳'));
    expect(spoken.last, endsWith(usage));
    expect(playing.last.isCompleted, isFalse);

    await t.ensureVisible(find.text('2. 시청'));
    await t.pump();
    await t.tap(find.text('2. 시청'));
    await t.pump();
    await t.pump();
    expect(calls, contains('/tmap/routes/pedestrian'));
    expect(WalkInfoService.instance.destName, '시청');
    // 새 안내가 낭독을 끊고 바로 말한다(supersedes).
    expect(spoken.last, startsWith('시청까지'));
    await finish(t);
  });

  testWidgets('(b) 선택 영역: 한 번 탭=다음 읽기, 두 번 탭=지금 항목 선택', (t) async {
    await open(t);
    await search(t);
    final pad = find.byType(PlacePicker);
    expect(find.text('1번, 시청역, 100미터'), findsOneWidget);

    await t.tap(pad);
    await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await t.pump();
    expect(find.text('2번, 시청, 300미터'), findsOneWidget);
    expect(spoken.last, '2번, 시청, 300미터');

    // 끝이면 처음으로.
    await t.tap(pad);
    await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await t.pump();
    expect(find.text('1번, 시청역, 100미터'), findsOneWidget);

    await t.tap(pad);
    await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await t.pump();
    // 두 번 탭 → 지금 항목(2번 시청)으로 안내.
    await t.tap(pad);
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(pad);
    await t.pump();
    await t.pump();
    expect(WalkInfoService.instance.destName, '시청');
    expect(find.byType(PlacePicker), findsNothing);
    await finish(t);
  });

  testWidgets('(b) 선택 영역: 길게 누르면 취소(목록 닫힘, 안내 없음)', (t) async {
    await open(t);
    await search(t);
    await t.longPress(find.byType(PlacePicker));
    await t.pump();
    expect(find.byType(PlacePicker), findsNothing);
    expect(find.text('1. 시청역'), findsNothing);
    expect(spoken.last, '선택을 취소했습니다');
    expect(calls, isNot(contains('/tmap/routes/pedestrian')));
    await finish(t);
  });

  testWidgets('(c) 화면 읽기: 값=지금 항목, 올리기=다음, 탭=선택', (t) async {
    final h = t.ensureSemantics();
    await open(t);
    await search(t);
    final node = find.semantics.byLabel(usage);
    expect(t.getSemantics(find.byType(PlacePicker)).value, '1번, 시청역, 100미터');

    t.semantics.increase(node);
    await t.pump();
    expect(t.getSemantics(find.byType(PlacePicker)).value, '2번, 시청, 300미터');
    // 화면 읽기가 값을 읽으므로 앱은 따로 읽지 않는다.
    expect(spoken.last, startsWith('검색 결과'));

    t.semantics.decrease(node);
    await t.pump();
    expect(t.getSemantics(find.byType(PlacePicker)).value, '1번, 시청역, 100미터');

    t.semantics.tap(node);
    await t.pump();
    await t.pump();
    expect(WalkInfoService.instance.destName, '시청역');
    await finish(t);
    h.dispose();
  });

  testWidgets('말로 검색: 들은 문장을 입력칸에 넣고 바로 검색', (t) async {
    final locales = <String>[];
    VoiceSearch.debugListen = (loc) async {
      locales.add(loc);
      return (text: '시청', why: null);
    };
    await open(t);
    final btn = find.text('말로 검색');
    expect(t.getSize(find.ancestor(
            of: btn, matching: find.byWidgetPredicate((w) => w is FilledButton))).height,
        greaterThanOrEqualTo(56));
    await t.tap(btn);
    await t.pump();
    await t.pump();
    expect(locales, ['ko_KR']);
    expect(find.widgetWithText(TextField, '시청'), findsOneWidget);
    expect(calls, contains('/tmap/pois'));
    expect(find.byType(PlacePicker), findsOneWidget);
    await finish(t);
  });

  testWidgets('말로 검색 실패(권한 거부)는 음성으로 알린다', (t) async {
    VoiceSearch.debugListen =
        (_) async => (text: null, why: 'mic_permission');
    await open(t);
    await t.tap(find.text('말로 검색'));
    await t.pump();
    await t.pump();
    expect(find.text('마이크 권한이 없습니다'), findsOneWidget);
    expect(calls, isNot(contains('/tmap/pois')));
    expect(spoken, contains('마이크 권한이 없습니다'));
    await finish(t);
  });

  testWidgets('선택 영역: 긴 이름·큰 글자(2배)에서도 넘치지 않음', (t) async {
    const long = '1번, 서울특별시청 시민청 지하 1층 서울도서관 앞 정류장, 350미터';
    await t.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(
                size: Size(360, 640), textScaler: TextScaler.linear(2)),
            child: Scaffold(
                body: ListView(children: [
              PlacePicker(
                  labels: const [long],
                  index: 0,
                  usage: usage,
                  onTap: () {},
                  onIncrease: () {},
                  onDecrease: () {},
                  onSelect: () {},
                  onCancel: () {}),
            ])))));
    expect(t.takeException(), isNull);
  });

  test('placeLabel: "2번, 이름, 거리"', () {
    expect(placeLabel(1, const Place('시청', 0, 0, 346), AppLanguage.ko),
        '2번, 시청, 350미터');
    expect(placeLabel(0, const Place('A', 0, 0, 1500), AppLanguage.en),
        '1, A, 1.5 kilometers');
  });
}
