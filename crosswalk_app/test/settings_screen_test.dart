// Widget tests for SettingsScreen (T39): language selection, TTS-rate /
// vibration-strength sliders, and the disabled "screen reader
// optimization" placeholder.
//
// FeedbackService.updateLanguage()/updateSpeechRate() await
// _tts.setLanguage()/setSpeechRate() on the real `flutter_tts` platform
// channel, so it must be mocked (same pattern as
// camera_screen_test.dart's mockFlutterTts() / feedback_service_test.dart).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/localization/app_strings.dart';
import 'package:crosswalk_app/screens/settings_screen.dart';
import 'package:crosswalk_app/services/dev_capture.dart';
import 'package:crosswalk_app/services/feedback_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // flutter_tts 4.2.5 (lib/flutter_tts.dart:330):
  // static const MethodChannel _channel = MethodChannel('flutter_tts');
  const ttsChannel = MethodChannel('flutter_tts');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ttsChannel, (call) async => 1);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ttsChannel, null);
  });

  // T209: 개발용 항목은 맨 아래 접힌 '개발자' 묶음 안에 있다 — 펼친 뒤 찾는다.
  Future<void> openDevGroup(WidgetTester tester) async {
    final header = find.text('개발자');
    await tester.scrollUntilVisible(header, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pumpAndSettle();
  }

  Widget buildSettingsScreen({
    required FeedbackService feedback,
    required AppLanguage language,
    required ValueChanged<AppLanguage> onLanguageChanged,
    bool torchEnabled = false,
    Future<void> Function(bool enabled)? onTorchChanged,
    bool powerSaveMode = true,
    ValueChanged<bool>? onPowerSaveModeChanged,
    bool surfaceGuidanceEnabled = false,
    ValueChanged<bool>? onSurfaceGuidanceChanged,
    bool cautionGuidanceEnabled = false,
    ValueChanged<bool>? onCautionGuidanceChanged,
    ValueChanged<bool>? onGroundPathChanged,
    ValueChanged<bool>? onFloorSignalChanged,
    bool crosswalkGateEnabled = false,
    ValueChanged<bool>? onCrosswalkGateChanged,
    bool eventLogEnabled = true,
    ValueChanged<bool>? onEventLogChanged,
    Future<String?> Function()? onShareEventLog,
    bool scoreEnabled = false,
    ValueChanged<bool>? onScoreChanged,
  }) {
    return MaterialApp(
      home: SettingsScreen(
        feedback: feedback,
        language: language,
        onLanguageChanged: onLanguageChanged,
        torchEnabled: torchEnabled,
        onTorchChanged: onTorchChanged ?? (_) async {},
        powerSaveMode: powerSaveMode,
        onPowerSaveModeChanged: onPowerSaveModeChanged ?? (_) {},
        surfaceGuidanceEnabled: surfaceGuidanceEnabled,
        onSurfaceGuidanceChanged: onSurfaceGuidanceChanged,
        cautionGuidanceEnabled: cautionGuidanceEnabled,
        onCautionGuidanceChanged: onCautionGuidanceChanged,
        onGroundPathChanged: onGroundPathChanged,
        onFloorSignalChanged: onFloorSignalChanged,
        crosswalkGateEnabled: crosswalkGateEnabled,
        onCrosswalkGateChanged: onCrosswalkGateChanged,
        eventLogEnabled: eventLogEnabled,
        onEventLogChanged: onEventLogChanged,
        onShareEventLog: onShareEventLog,
        scoreEnabled: scoreEnabled,
        onScoreChanged: onScoreChanged,
      ),
    );
  }

  group('SettingsScreen — initial values', () {
    testWidgets('shows the FeedbackService defaults (0.5 rate, 500ms)',
        (tester) async {
      final feedback = FeedbackService();

      await tester.pumpWidget(buildSettingsScreen(
        feedback: feedback,
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
      ));
      await tester.pumpAndSettle();

      expect(find.text('설정'), findsOneWidget);
      // Claude Design import: label and value are now separate Text
      // widgets in a Row (label left, value right) rather than one combined
      // "Label: value" string.
      expect(find.text('TTS 속도'), findsOneWidget);
      expect(find.text('0.5'), findsOneWidget);
      expect(find.text('진동 세기'), findsOneWidget);
      expect(find.text('500ms'), findsOneWidget);
      // T63: 세 개의 SwitchListTile이 있다 — 배터리 절약 모드(T63, 켜짐
      // 기본값), 화면 읽기 프로그램 최적화(비활성, T39), 손전등(T37, 꺼짐
      // 기본값). onChanged 유무만으로는 배터리 절약과 손전등이 둘 다
      // 활성이라 구분이 안 되므로 제목 텍스트로 특정한다.
      //
      // ListView는 SliverList라 뷰포트+캐시 범위 밖의 자식은 Element
      // 트리에 아예 안 들어간다(find로 못 찾는다) — 배터리 절약 섹션이
      // 추가되며 손전등 타일이 그 범위 밖으로 밀려났다. 손전등을 찾기
      // 전에 스크롤해서 실제로 빌드되게 만들어야 한다.
      final powerSaveTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, '배터리 절약 모드'),
      );
      expect(powerSaveTile.value, isTrue);

      await tester.scrollUntilVisible(
        find.text('손전등 켜기'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      final torchTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, '손전등 켜기'),
      );
      expect(torchTile.value, isFalse);

      await openDevGroup(tester); // T210: 자리표시 항목은 '개발자' 묶음 안
      final screenReaderTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, '화면 읽기 프로그램 최적화'),
      );
      expect(screenReaderTile.value, isFalse);
      expect(screenReaderTile.onChanged, isNull);
    });
  });

  group('SettingsScreen — 배터리 절약 모드 토글 (T63)', () {
    testWidgets(
      '기본값이 켜짐이고, 끄면 onPowerSaveModeChanged(false)를 호출한다',
      (tester) async {
        final feedback = FeedbackService();
        bool? toggledTo;

        await tester.pumpWidget(buildSettingsScreen(
          feedback: feedback,
          language: AppLanguage.ko,
          onLanguageChanged: (_) {},
          powerSaveMode: true,
          onPowerSaveModeChanged: (enabled) => toggledTo = enabled,
        ));
        await tester.pumpAndSettle();

        final tile = tester.widget<SwitchListTile>(
          find.widgetWithText(SwitchListTile, '배터리 절약 모드'),
        );
        expect(tile.value, isTrue);

        await tester.tap(find.byWidget(tile));
        await tester.pumpAndSettle();

        expect(toggledTo, isFalse);
      },
    );
  });

  group('SettingsScreen — 노면 안내 토글 (T104)', () {
    testWidgets('콜백이 없으면 스위치를 그리지 않는다', (tester) async {
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
      ));
      await tester.pumpAndSettle();
      expect(find.text('노면 안내 (실험)'), findsNothing);
    });

    testWidgets('기본 꺼짐이고, 켜면 onSurfaceGuidanceChanged(true)를 호출한다',
        (tester) async {
      bool? toggledTo;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onSurfaceGuidanceChanged: (v) => toggledTo = v,
      ));
      await tester.pumpAndSettle();
      final finder = find.widgetWithText(SwitchListTile, '노면 안내 (실험)');
      // T209: 글자가 커져 이 줄이 처음 화면 밖(아직 안 그려짐)이라 스크롤로 찾는다.
      await tester.scrollUntilVisible(finder, 300,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(finder).value, isFalse);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(toggledTo, isTrue);
    });
  });

  group('SettingsScreen — 주의 구역 안내 토글 (T105)', () {
    testWidgets('콜백이 없으면 스위치를 그리지 않는다', (tester) async {
      // 화면 밖이라 안 보이는 것과 구별하려고 목록 전체를 빌드한다.
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onSurfaceGuidanceChanged: (_) {},
      ));
      await tester.pumpAndSettle();
      expect(find.text('주의 구역 안내 (실험)'), findsNothing);
    });

    testWidgets('노면 안내와 별도 스위치 — 기본 꺼짐, 켜면 onCautionGuidanceChanged(true)',
        (tester) async {
      // 목록 전체가 한 화면에 빌드되게 크게 잡는다(ListView는 화면 밖 자식을
      // 만들지 않아 ensureVisible이 찾지 못한다 — CI #38212297253에서 실패).
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      bool? caution;
      bool? surface;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onSurfaceGuidanceChanged: (v) => surface = v,
        onCautionGuidanceChanged: (v) => caution = v,
      ));
      await tester.pumpAndSettle();
      final finder = find.widgetWithText(SwitchListTile, '주의 구역 안내 (실험)');
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(finder).value, isFalse);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(caution, isTrue);
      expect(surface, isNull, reason: '노면 안내 스위치는 건드리지 않는다');
    });

    testWidgets('T246: 바닥에 길 표시 — 기본 꺼짐, 켜면 onGroundPathChanged(true)',
        (tester) async {
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      bool? path;
      bool? surface;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onSurfaceGuidanceChanged: (v) => surface = v,
        onGroundPathChanged: (v) => path = v,
      ));
      await tester.pumpAndSettle();
      final finder = find.widgetWithText(SwitchListTile, '바닥에 길 표시 (실험)');
      expect(tester.widget<SwitchListTile>(finder).value, isFalse);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(path, isTrue);
      expect(surface, isNull, reason: '노면 안내 스위치는 건드리지 않는다');
    });

    testWidgets('T256: 바닥 신호등 색 안내 — 기본 꺼짐, 한계를 적고, 켜면 콜백',
        (tester) async {
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      bool? signal;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onFloorSignalChanged: (v) => signal = v,
      ));
      await tester.pumpAndSettle();
      final finder = find.widgetWithText(SwitchListTile, '바닥 신호등 색 안내 (실험)');
      expect(tester.widget<SwitchListTile>(finder).value, isFalse);
      expect(find.textContaining('말이 없어도 초록불이라는 뜻이 아닙니다'), findsOneWidget);
      expect(find.textContaining('초록불이 언제 끝날지는 알 수 없습니다'), findsOneWidget);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(signal, isTrue);
    });

    testWidgets('T125: 노면 횡단보도 확인 — 기본 꺼짐, 켜면 onCrosswalkGateChanged(true)',
        (tester) async {
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      bool? gate;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onCrosswalkGateChanged: (v) => gate = v,
      ));
      await tester.pumpAndSettle();
      await openDevGroup(tester); // T209: 개발용 항목은 접힌 '개발자' 묶음 안
      final finder =
          find.widgetWithText(SwitchListTile, '노면 횡단보도 확인 (개발)');
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(finder).value, isFalse);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(gate, isTrue);
    });
  });

  group('SettingsScreen — 개발용 기록 (T106)', () {
    testWidgets('콜백이 없으면 구역을 그리지 않는다', (tester) async {
      // 목록 전체가 한 화면에 빌드되게 크게 잡는다 — 그래야 "없음"이 의미가 있다
      // (ListView는 화면 밖 자식을 아예 만들지 않는다).
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
      ));
      await tester.pumpAndSettle();
      expect(find.text('빌드 dev'), findsOneWidget, reason: '목록 끝까지 빌드됨');
      expect(find.text('기록 남기기'), findsNothing);
      expect(find.text('기록 보내기'), findsNothing);
    });

    testWidgets('기본 켬이고, 끄면 onEventLogChanged(false)를 호출한다',
        (tester) async {
      bool? toggledTo;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onEventLogChanged: (v) => toggledTo = v,
      ));
      await tester.pumpAndSettle();
      await openDevGroup(tester); // T209: 개발용 항목은 접힌 '개발자' 묶음 안
      final finder = find.widgetWithText(SwitchListTile, '기록 남기기');
      await tester.scrollUntilVisible(
        finder,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(finder).value, isTrue);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(toggledTo, isFalse);
    });

    testWidgets('T129: 촉각 악보는 기본 꺼짐이고, 켜면 onScoreChanged(true)를 호출한다',
        (tester) async {
      bool? toggledTo;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onEventLogChanged: (_) {},
        onScoreChanged: (v) => toggledTo = v,
      ));
      await tester.pumpAndSettle();
      await openDevGroup(tester); // T209: 개발용 항목은 접힌 '개발자' 묶음 안
      final finder = find.widgetWithText(SwitchListTile, '촉각 악보 (개발)');
      await tester.scrollUntilVisible(
        finder,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(finder).value, isFalse);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(toggledTo, isTrue);
      expect(tester.widget<SwitchListTile>(finder).value, isTrue);
    });

    testWidgets('T129: onScoreChanged가 없으면 촉각 악보 줄을 그리지 않는다',
        (tester) async {
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onEventLogChanged: (_) {},
      ));
      await tester.pumpAndSettle();
      await openDevGroup(tester); // T209: 개발용 항목은 접힌 '개발자' 묶음 안
      await tester.scrollUntilVisible(
        find.widgetWithText(SwitchListTile, '기록 남기기'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('촉각 악보 (개발)'), findsNothing);
    });

    testWidgets('기록 보내기를 누르면 onShareEventLog를 부르고, 돌려준 문구를 띄운다',
        (tester) async {
      var calls = 0;
      await tester.pumpWidget(buildSettingsScreen(
        feedback: FeedbackService(),
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        onEventLogChanged: (_) {},
        onShareEventLog: () async {
          calls++;
          return '보낼 기록이 없습니다';
        },
      ));
      await tester.pumpAndSettle();
      await openDevGroup(tester); // T209: 개발용 항목은 접힌 '개발자' 묶음 안
      final button = find.text('기록 보내기');
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('보낼 기록이 없습니다'), findsOneWidget);
    });
  });

  group('SettingsScreen — low-light torch toggle (T37)', () {
    testWidgets(
      'is off by default and invokes onTorchChanged(true) when tapped',
      (tester) async {
        final feedback = FeedbackService();
        bool? toggledTo;

        await tester.pumpWidget(buildSettingsScreen(
          feedback: feedback,
          language: AppLanguage.ko,
          onLanguageChanged: (_) {},
          torchEnabled: false,
          onTorchChanged: (enabled) async => toggledTo = enabled,
        ));
        await tester.pumpAndSettle();

        // T63: 배터리 절약 섹션이 위에 추가되며 손전등 타일이 SliverList의
        // 빌드 범위 밖으로 밀려났다 — 찾기 전에 스크롤해야 한다.
        await tester.scrollUntilVisible(
          find.text('손전등 켜기'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        final torchTile = tester.widget<SwitchListTile>(
          find.widgetWithText(SwitchListTile, '손전등 켜기'),
        );
        expect(torchTile.value, isFalse);

        // Claude Design import: the new slow/fast + weak/strong sub-labels
        // under each slider push the torch tile below the default test
        // viewport (800x600) — scroll it into view before tapping, since
        // SettingsScreen's body is a ListView and the tile is genuinely
        // reachable by a real user scrolling, just not on-screen at the
        // initial scroll offset.
        await tester.ensureVisible(find.byWidget(torchTile));
        await tester.pumpAndSettle();

        await tester.tap(find.byWidget(torchTile));
        await tester.pumpAndSettle();

        expect(toggledTo, isTrue);
      },
    );

    testWidgets('reflects an initial torchEnabled=true from the parent',
        (tester) async {
      final feedback = FeedbackService();

      await tester.pumpWidget(buildSettingsScreen(
        feedback: feedback,
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
        torchEnabled: true,
      ));
      await tester.pumpAndSettle();

      // T63: 배터리 절약(onChanged != null)과 손전등(onChanged != null)이
      // 둘 다 활성 스위치라 onChanged 유무로는 더 이상 구분이 안 된다 —
      // 제목 텍스트로 특정한다. 손전등은 스크롤해야 빌드된다(위 설명 참조).
      await tester.scrollUntilVisible(
        find.text('손전등 켜기'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      final torchTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, '손전등 켜기'),
      );
      expect(torchTile.value, isTrue);
    });
  });

  group('SettingsScreen — language selection', () {
    testWidgets(
      'tapping English updates FeedbackService.language and invokes '
      'onLanguageChanged',
      (tester) async {
        final feedback = FeedbackService();
        AppLanguage? changedTo;

        await tester.pumpWidget(buildSettingsScreen(
          feedback: feedback,
          language: AppLanguage.ko,
          onLanguageChanged: (lang) => changedTo = lang,
        ));
        await tester.pumpAndSettle();

        await tester.tap(find.text('영어'));
        await tester.pumpAndSettle();

        expect(feedback.language, AppLanguage.en);
        expect(changedTo, AppLanguage.en);
        // The screen's own labels must reflect the new language too.
        expect(find.text('Settings'), findsOneWidget);
      },
    );
  });

  group('SettingsScreen — build identifier (T45)', () {
    testWidgets(
        'shows the default "dev" identifier when BUILD_SHA is not '
        'injected', (tester) async {
      final feedback = FeedbackService();

      await tester.pumpWidget(buildSettingsScreen(
        feedback: feedback,
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
      ));
      await tester.pumpAndSettle();

      // `flutter test` passes no --dart-define, so kBuildSha falls back to
      // 'dev' and is shown unchanged (shorter than the 7-char short SHA).
      expect(buildShaShort, 'dev');

      final label = find.text('빌드 dev');
      // The identifier sits at the very bottom of the ListView, below the
      // default 800x600 test viewport — same situation as the torch tile.
      await tester.scrollUntilVisible(
        label,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(label, findsOneWidget);
    });
  });

  group('SettingsScreen — sliders', () {
    testWidgets(
        'dragging the TTS-rate slider updates FeedbackService.speechRate',
        (tester) async {
      final feedback = FeedbackService();

      await tester.pumpWidget(buildSettingsScreen(
        feedback: feedback,
        language: AppLanguage.ko,
        onLanguageChanged: (_) {},
      ));
      await tester.pumpAndSettle();

      final sliders = find.byType(Slider);
      expect(sliders, findsNWidgets(2));

      // First slider = TTS rate (0.1..1.0). Drag toward the max end.
      await tester.drag(sliders.first, const Offset(200, 0));
      await tester.pumpAndSettle();

      expect(feedback.speechRate, isNot(0.5));
      expect(feedback.speechRate, greaterThan(0.5));
    });

    testWidgets(
      'dragging the vibration-strength slider updates '
      'FeedbackService.vibrationDurationMs',
      (tester) async {
        final feedback = FeedbackService();

        await tester.pumpWidget(buildSettingsScreen(
          feedback: feedback,
          language: AppLanguage.ko,
          onLanguageChanged: (_) {},
        ));
        await tester.pumpAndSettle();

        final sliders = find.byType(Slider);

        // Second slider = vibration duration (200..1000ms).
        await tester.drag(sliders.last, const Offset(200, 0));
        await tester.pumpAndSettle();

        expect(feedback.vibrationDurationMs, isNot(500));
        expect(feedback.vibrationDurationMs, greaterThan(500));
      },
    );
  });

  group('SettingsScreen — 개발용 수집 (B안 ①)', () {
    Widget build({
      ValueChanged<bool>? onUltraWide,
      ValueChanged<CameraMount>? onMount,
      ValueChanged<bool>? onFrameSave,
      Future<String?> Function()? onShareFrames,
    }) {
      return MaterialApp(
        home: SettingsScreen(
          feedback: FeedbackService(),
          language: AppLanguage.ko,
          onLanguageChanged: (_) {},
          torchEnabled: false,
          onTorchChanged: (_) async {},
          powerSaveMode: false,
          onPowerSaveModeChanged: (_) {},
          onUltraWideChanged: onUltraWide,
          onCameraMountChanged: onMount,
          onFrameSaveChanged: onFrameSave,
          onShareFrames: onShareFrames,
        ),
      );
    }

    testWidgets('콜백이 없으면 구역을 그리지 않는다(기존 화면 그대로)', (tester) async {
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();
      expect(find.text('빌드 dev'), findsOneWidget, reason: '목록 끝까지 빌드됨');
      expect(find.text('개발용 수집 (초광각)'), findsNothing);
      expect(find.text('초광각 0.6배'), findsNothing);
      expect(find.text('프레임 저장'), findsNothing);
    });

    testWidgets('셋 다 기본 꺼짐(세로)이고, 바꾸면 콜백을 부른다', (tester) async {
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      bool? ultraWide;
      CameraMount? mount;
      bool? frameSave;
      var shares = 0;
      await tester.pumpWidget(build(
        onUltraWide: (v) => ultraWide = v,
        onMount: (m) => mount = m,
        onFrameSave: (v) => frameSave = v,
        onShareFrames: () async {
          shares++;
          return '보낼 프레임이 없습니다';
        },
      ));
      await tester.pumpAndSettle();
      await openDevGroup(tester); // T209: 개발용 항목은 접힌 '개발자' 묶음 안

      final uw = find.widgetWithText(SwitchListTile, '초광각 0.6배');
      final fs = find.widgetWithText(SwitchListTile, '프레임 저장');
      expect(tester.widget<SwitchListTile>(uw).value, isFalse);
      expect(tester.widget<SwitchListTile>(fs).value, isFalse);
      final seg = tester.widget<SegmentedButton<CameraMount>>(
          find.byType(SegmentedButton<CameraMount>));
      expect(seg.selected, {CameraMount.portrait});

      await tester.tap(uw);
      await tester.tap(find.text('가로·위 왼쪽'));
      await tester.tap(fs);
      await tester.pumpAndSettle();
      expect(ultraWide, isTrue);
      expect(mount, CameraMount.landscapeTopLeft);
      expect(frameSave, isTrue);

      await tester.tap(find.text('프레임 보내기'));
      await tester.pumpAndSettle();
      expect(shares, 1);
      expect(find.text('보낼 프레임이 없습니다'), findsOneWidget);
    });
  });
}
