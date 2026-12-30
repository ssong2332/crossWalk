// Unit tests for FeedbackService's pure decision logic (cooldown,
// class-change, front-silence).
//
// alert() entangles the decision logic with real side effects
// (flutter_tts / vibration platform channels) and reads DateTime.now()
// internally, making it non-deterministic and unmockable without heavy
// platform-channel mocking. Following the same pattern used for
// Classifier (T9), the decision logic is exposed as the
// `@visibleForTesting` `decideMessage()` method, which takes the current
// time as an explicit parameter. Tests drive this method directly on a
// fresh FeedbackService() instance and never call init() or touch
// _tts/Vibration.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/localization/app_strings.dart';
import 'package:crosswalk_app/services/audio_policy.dart';
import 'package:crosswalk_app/services/crossing_hold.dart';
import 'package:crosswalk_app/services/event_log.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/stillness_detector.dart';
import 'package:crosswalk_app/services/surface_guide.dart';
import 'package:crosswalk_app/services/vehicle_approach.dart';

/// T142: 가짜 시계·타이머. [advanceTo]는 예정 시각 순서대로 타이머를 부른다.
class _FakeSched {
  _FakeSched(this.now);
  DateTime now;
  final _items = <_FakeTimer>[];

  Timer create(Duration d, void Function() cb) {
    final t = _FakeTimer(now.add(d), cb);
    _items.add(t);
    return t;
  }

  void advanceTo(DateTime t) {
    while (true) {
      final due = _items.where((i) => i.isActive && !i.at.isAfter(t)).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (due.isEmpty) break;
      final it = due.first;
      it.isActive = false;
      now = it.at;
      it.cb();
    }
    now = t;
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this.at, this.cb);
  final DateTime at;
  final void Function() cb;
  @override
  bool isActive = true;
  @override
  void cancel() => isActive = false;
  @override
  int get tick => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const leftMild = '2시 쪽으로';
  const leftSevere = '즉시 3시 쪽으로';
  const rightMild = '10시 쪽으로';
  const rightSevere = '즉시 9시 쪽으로';
  // T84: decideMessage(class, angleDegrees, now)의 두 번째 인자는 각도
  // 모델의 보정 각도(도)다. |각도| >= FeedbackService.severeAngleDegrees(25)
  // 이면 심함. 아래 두 상수로 강도와 무관한 기존 쿨다운/전이 테스트를
  // 그대로 재사용한다. (T63~T83까지는 분류기 신뢰도 0.6/0.9였다.)
  const mild = 10.0;
  const severe = 40.0;

  // flutter_tts 4.2.5 (lib/flutter_tts.dart:330):
  // static const MethodChannel _channel = MethodChannel('flutter_tts');
  // T39's updateLanguage()/updateSpeechRate() await _tts.setLanguage()/
  // setSpeechRate(), which would otherwise throw MissingPluginException
  // with no handler registered on this channel (same pattern as
  // camera_screen_test.dart's mockFlutterTts()).
  const ttsChannel = MethodChannel('flutter_tts');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ttsChannel, (call) async => 1);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ttsChannel, null);
  });

  group('FeedbackService.decideMessage — front silence', () {
    test('returns null for "front" regardless of prior state', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideMessage('front', 0.0, t0), isNull);

      // Even after a prior alert has fired for another class, "front"
      // must still stay silent.
      service.decideMessage('left', mild, t0);
      expect(
        service.decideMessage(
            'front', 0.0, t0.add(const Duration(seconds: 10))),
        isNull,
      );
    });
  });

  // T42: "none"(횡단보도 없음)도 "front"와 동일하게 무음 처리되어야 한다 —
  // 횡단보도가 안 보이는 상태에서 좌/우 이탈 경보를 울리는 것은 의미가 없다.
  group('FeedbackService.decideMessage — none silence', () {
    test('returns null for "none" regardless of prior state', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideMessage('none', 0.0, t0), isNull);

      // Even after a prior alert has fired for another class, "none"
      // must still stay silent.
      service.decideMessage('left', mild, t0);
      expect(
        service.decideMessage('none', 0.0, t0.add(const Duration(seconds: 10))),
        isNull,
      );
    });
  });

  // T51: "approach"(인도 위인데 앞에 진입할 횡단보도가 보임)도 "front"/"none"과
  // 동일하게 무음이어야 한다 — 아직 횡단보도 위가 아니므로 좌/우 이탈 경보를
  // 울릴 근거가 없다. 5-class 전환으로 사용자가 겪는 동작이 바뀌지 않는다는
  // 보장이 이 테스트다 (docs/PRD.md §클래스 정의).
  group('FeedbackService.decideMessage — approach silence', () {
    test('returns null for "approach" regardless of prior state', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideMessage('approach', 0.0, t0), isNull);

      // Even after a prior alert has fired for another class, "approach"
      // must still stay silent.
      service.decideMessage('left', mild, t0);
      expect(
        service.decideMessage(
            'approach', 0.0, t0.add(const Duration(seconds: 10))),
        isNull,
      );
    });
  });

  group('FeedbackService.decideMessage — first alert', () {
    test('fires immediately on a fresh instance for "left"', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final message = service.decideMessage('left', mild, t0);

      expect(message, isNotNull);
      expect(message, leftMild);
    });
  });

  group('FeedbackService.decideMessage — cooldown', () {
    test(
        'suppresses a same-class-and-severity repeat within the cooldown '
        'window', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final first = service.decideMessage('left', mild, t0);
      expect(first, isNotNull);

      final second = service.decideMessage(
          'left', mild, t0.add(const Duration(seconds: 1)));
      expect(second, isNull);
    });

    test('fires again once the cooldown has elapsed for the same class', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final first = service.decideMessage('left', mild, t0);
      expect(first, isNotNull);

      // T120: 같은 방향 재경고는 3초 -> 6초(sameDirectionBundle). 검사는
      // `< 6초`이므로 정확히 6초 뒤에는 더 이상 묶이지 않는다.
      expect(
          service.decideMessage(
              'left', mild, t0.add(const Duration(seconds: 3))),
          isNull);
      final second = service.decideMessage(
          'left', mild, t0.add(const Duration(seconds: 6)));
      expect(second, isNotNull);
      expect(second, leftMild);
    });

    // T63: 강도가 바뀌면(약함<->심함) 방향이 그대로여도 쿨다운을 무시하고
    // 즉시 재발화한다 — 갑자기 심해진 이탈을 3초 동안 못 알리면 안 된다.
    // T88: 올라가는 변화는 dwell 없이 즉시 반영되므로 1ms 뒤에도 발화한다.
    // 내려가는 변화는 여전히 dwell(2초)을 채워야 인정된다.
    test('severity escalation bypasses cooldown immediately (T63/T88)', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideMessage('left', mild, t0), leftMild);

      final escalated = service.decideMessage(
        'left',
        severe,
        t0.add(const Duration(milliseconds: 1)),
      );
      expect(escalated, leftSevere,
          reason: '심해진 이탈은 쿨다운·dwell 없이 즉시 알린다');

      // 내려가는 변화: 1ms 뒤에는 아직 심함, 2초를 채우면 약함으로 재발화.
      final tooSoon = service.decideMessage(
        'left',
        mild,
        t0.add(const Duration(milliseconds: 2)),
      );
      expect(tooSoon, isNull, reason: '내려가는 변화는 dwell 전에는 인정하지 않는다');
      // T120: 2초를 채워 약함으로 바뀌어도 내려간 것이라 6초 묶음 안에서는 침묵.
      final deescalated = service.decideMessage(
        'left',
        mild,
        t0.add(const Duration(milliseconds: 2002)),
      );
      expect(deescalated, isNull,
          reason: 'T120: 같은 방향에서 내려간 단계는 6초 안에 다시 말하지 않는다');
    });

    // T82(2026-09-08, 사용자 실기기 보고): "가만히 서 있는데 '크게 벗어남'과
    // '이탈'이 번갈아 나오고 그때마다 음성·진동이 다시 나온다."
    // 원인은 쿨다운 키가 (클래스, 강도)라서 강도가 뒤집히면 쿨다운이
    // 무효화되는 것이었다. 실측: 같은 방향 연속쌍 46쌍 중 11쌍(23.9%)에서
    // 강도가 뒤집혔고 변화폭이 0.98->0.68처럼 컸다.
    // T88(2026-09-13): 올라가는 변화(약함->심함)는 즉시 반영하므로 첫 상승은
    // 1회 재발화한다(안전 경고를 늦추지 않기 위해). 내려가는 쪽은 여전히
    // 2초를 기다리므로, 그 뒤의 요동은 재발화하지 않는다.
    test('튀는 강도 변화는 최대 1회(상승)만 재발화한다 (T82 -> T88)', () {
      final service = FeedbackService();
      var t = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideMessage('left', mild, t), leftMild);

      final fired = <String>[];
      for (final angle in [severe, mild, severe, mild, severe]) {
        t = t.add(const Duration(milliseconds: 500));
        final m = service.decideMessage('left', angle, t);
        if (m != null) fired.add(m);
      }
      expect(fired, [leftSevere],
          reason: '상승 1회만 재발화하고 이후 요동은 흡수돼야 한다');
    });

    test('방향이 바뀌면 강도를 물려받지 않는다 (T82)', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      // 왼쪽에서 심함으로 확정된 상태를 만든다.
      service.decideMessage('left', severe, t0);
      expect(service.isSevere, isTrue);

      // 오른쪽으로 바뀌고 신뢰도가 낮으면, 왼쪽의 '심함'을 물려받지 않고
      // 그 방향의 첫 관측대로 약함이 되어야 한다. (래치를 초기화하지 않으면
      // 여기서 dwell 때문에 2초간 '심함'이 그대로 남는다.)
      final right = service.decideMessage(
          'right', mild, t0.add(const Duration(seconds: 3)));
      expect(right, rightMild,
          reason: '왼쪽에서 심했다고 오른쪽도 심한 것은 아니다');
      expect(service.isSevere, isFalse);
    });

    test('이탈이 아닌 상태로 가면 강도가 초기화된다 (T82)', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      service.decideMessage('left', severe, t0);
      service.decideMessage('left', severe, t0.add(const Duration(seconds: 2)));
      expect(service.isSevere, isTrue);

      service.decideMessage('front', 0.0, t0.add(const Duration(seconds: 3)));
      expect(service.isSevere, isFalse);
    });
  });

  group('FeedbackService.decideMessage — class change', () {
    test('bypasses cooldown immediately when the detected class changes', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final first = service.decideMessage('left', mild, t0);
      expect(first, isNotNull);

      // Well within what would be the "left" cooldown window, but the
      // class changed to "right" — cooldown is per-class, not global.
      final second = service.decideMessage(
        'right',
        mild,
        t0.add(const Duration(milliseconds: 1)),
      );
      expect(second, isNotNull);
      expect(second, rightMild);
    });
  });

  group('FeedbackService.decideMessage — message content', () {
    // T82: 강도 변화는 SeverityLatch의 dwell(2초)을 넘겨야 반영되므로,
    // 한 인스턴스에서 약함 -> 심함을 한 번의 호출로 확인할 수 없다. 문구 자체를
    // 확인하는 테스트이므로 각각 새 인스턴스의 **첫 관측**으로 본다
    // (첫 관측은 dwell 없이 곧바로 반영된다).
    test('returns the exact left-deviation Korean messages (mild/severe)', () {
      expect(
        FeedbackService().decideMessage('left', mild, DateTime(2026, 1, 1)),
        '2시 쪽으로',
      );
      expect(
        FeedbackService().decideMessage('left', severe, DateTime(2026, 1, 1)),
        '즉시 3시 쪽으로',
      );
    });

    test('returns the exact right-deviation Korean messages (mild/severe)', () {
      expect(
        FeedbackService().decideMessage('right', mild, DateTime(2026, 1, 1)),
        '10시 쪽으로',
      );
      expect(
        FeedbackService().decideMessage('right', severe, DateTime(2026, 1, 1)),
        rightSevere,
      );
    });

    // T84: |각도| == severeAngleDegrees 정확히 그 값은 심함으로 친다(>=, > 아님).
    test('treats |angle| exactly at severeAngleDegrees as severe', () {
      final service = FeedbackService();
      final message = service.decideMessage(
          'left', FeedbackService.severeAngleDegrees, DateTime(2026, 1, 1));

      expect(message, leftSevere);
    });

    // T84: 강도는 각도의 **크기**로만 정한다. 부호(방향)는 분류기 클래스가
    // 담당하므로, 클래스와 각도 부호가 어긋나도 강도 판정은 크기만 본다.
    test('severity uses |angle| — sign does not matter (T84)', () {
      expect(
        FeedbackService().decideMessage('right', 40.0, DateTime(2026, 1, 1)),
        rightSevere,
      );
      expect(
        FeedbackService().decideMessage('left', -40.0, DateTime(2026, 1, 1)),
        leftSevere,
      );
    });

    // T84: 각도 모델이 아직 값을 못 내면(준비 중·미검출) 보수적으로 약함.
    test('null angle is mild, not severe (T84)', () {
      expect(
        FeedbackService().decideMessage('left', null, DateTime(2026, 1, 1)),
        leftMild,
      );
    });

    // T84 회귀 방지: 분류기 신뢰도는 강도에 영향을 주지 않는다. 실기기에서
    // "신뢰도 100%인데 18도 -> 크게 벗어남"이 나왔던 것을 막는다.
    test('18 degrees is mild regardless of classifier confidence (T84)', () {
      final service = FeedbackService();
      final message = service.decideMessage('left', 18.0, DateTime(2026, 1, 1));
      expect(message, leftMild);
      expect(service.isSevere, isFalse);
    });
  });

  // T63: 구간 전이 — 반복 경고가 아니라 1회성 사실. decidePhaseMessage는
  // "직전 클래스"를 인자로 받는 순수 함수라, 시간 흐름을 시뮬레이션하지
  // 않고도 모든 전이 조합을 테스트할 수 있다.
  group('FeedbackService.decidePhaseMessage — 구간 전이 (T63)', () {
    test('approach -> front/left/right는 진입 안내를 낸다', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      for (final entering in ['front', 'left', 'right']) {
        final s = FeedbackService();
        expect(
          s.decidePhaseMessage('approach', entering, t0),
          '횡단보도 진입.',
          reason: 'approach -> $entering',
        );
      }
    });

    // T103(사용자 확정): 다 건넘은 위 -> crossed 순간에 안내한다.
    test('front/left/right -> crossed는 완료 안내를 낸다 (T103)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      for (final crossing in ['front', 'left', 'right']) {
        final s = FeedbackService();
        expect(
          s.decidePhaseMessage(crossing, 'crossed', t0),
          '다 건넜어요.',
          reason: '$crossing -> crossed',
        );
      }
    });

    // T103: 위 -> none은 줄무늬가 잠깐 안 보이거나 오판일 수 있어 침묵.
    test('front/left/right -> none은 안내하지 않는다 (T103)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      for (final on in ['front', 'left', 'right']) {
        expect(FeedbackService().decidePhaseMessage(on, 'none', t0), isNull,
            reason: '$on -> none');
      }
    });

    // T103: 다 건넌 과정(위 -> crossed -> none)의 나머지 전이는 침묵.
    test('crossed -> none/approach, none/approach -> crossed는 침묵 (T103)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      expect(FeedbackService().decidePhaseMessage('crossed', 'none', t0),
          isNull);
      expect(FeedbackService().decidePhaseMessage('crossed', 'approach', t0),
          isNull,
          reason: '건너편 횡단보도가 보여도 "앞에 횡단보도"는 none에서 올 때만');
      expect(FeedbackService().decidePhaseMessage('none', 'crossed', t0),
          isNull);
      expect(FeedbackService().decidePhaseMessage('approach', 'crossed', t0),
          isNull);
    });

    // T118(A2): 발밑이 인도라서 hold를 일찍 푼 뒤 5초 안의 crossed는 건넘 안내.
    test('hold 일찍 해제 뒤 5초 안 none/approach -> crossed는 완료 안내 (T118)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      for (final prev in ['none', 'approach']) {
        final s = FeedbackService()..noteHoldReleasedByGround(t0);
        expect(s.decidePhaseMessage(prev, 'crossed',
                t0.add(const Duration(seconds: 3))),
            '다 건넜어요.', reason: '$prev -> crossed');
      }
      expect(FeedbackService.groundReleaseCrossedWindow,
          const Duration(seconds: 5));
    });

    test('hold 일찍 해제 뒤라도 5초가 지나면 침묵, 한 번 쓰면 비운다 (T118)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      final late = FeedbackService()..noteHoldReleasedByGround(t0);
      expect(late.decidePhaseMessage('none', 'crossed',
              t0.add(const Duration(seconds: 6))), isNull);

      final once = FeedbackService()..noteHoldReleasedByGround(t0);
      expect(once.decidePhaseMessage('none', 'crossed',
              t0.add(const Duration(seconds: 1))), '다 건넜어요.');
      expect(once.decidePhaseMessage('none', 'crossed',
              t0.add(const Duration(seconds: 9))), isNull,
          reason: '3초 재쿨다운이 지나도 창은 이미 비었다');
    });

    test('hold 일찍 해제 뒤 다시 위로 들어오면 창을 비운다 (T118)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      final s = FeedbackService()..noteHoldReleasedByGround(t0);
      s.decidePhaseMessage('none', 'front', t0.add(const Duration(seconds: 1)));
      expect(s.decidePhaseMessage('none', 'crossed',
              t0.add(const Duration(seconds: 2))), isNull);
    });

    // T93: none(또는 콜드스타트) -> approach는 "앞에 횡단보도".
    test('none/콜드스타트 -> approach는 앞에 횡단보도 안내를 낸다 (T93)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      expect(FeedbackService().decidePhaseMessage('none', 'approach', t0),
          '앞에 횡단보도');
      expect(FeedbackService().decidePhaseMessage('', 'approach', t0),
          '앞에 횡단보도',
          reason: '앱을 켰을 때 이미 앞에 횡단보도가 있으면 알려야 한다');
    });

    test('앞에 횡단보도는 20초 안에 다시 말하지 않고, 횡단이 시작되면 풀린다 (T253)', () {
      final t0 = DateTime(2026, 12, 27, 12);
      DateTime at(int s) => t0.add(Duration(seconds: s));
      final s = FeedbackService();
      expect(s.decidePhaseMessage('none', 'approach', at(0)), '앞에 횡단보도');
      expect(s.decidePhaseMessage('none', 'approach', at(19)), isNull);
      expect(s.decidePhaseMessage('none', 'approach', at(20)), '앞에 횡단보도');
      s.decidePhaseMessage('approach', 'front', at(22));
      expect(s.decidePhaseMessage('none', 'approach', at(30)), '앞에 횡단보도',
          reason: '건넌 뒤 바로 이어지는 다음 횡단보도');
    });

    // T93: 건넌 직후 approach 오검출(실기기 #10)에 "앞에 횡단보도"를 말하면
    // 안 되므로, 횡단보도 위 -> approach는 침묵한다.
    test('front/left/right -> approach는 안내하지 않는다 (T93)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      for (final on in ['front', 'left', 'right']) {
        expect(FeedbackService().decidePhaseMessage(on, 'approach', t0), isNull,
            reason: '$on -> approach');
      }
    });

    test('approach에 머무는 동안 반복하지 않는다 (T93)', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      expect(service.decidePhaseMessage('none', 'approach', t0), isNotNull);
      expect(
          service.decidePhaseMessage(
              'approach', 'approach', t0.add(const Duration(seconds: 10))),
          isNull);
    });

    test('그 외 전이는 안내하지 않는다', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decidePhaseMessage('approach', 'none', t0), isNull);
      expect(service.decidePhaseMessage('front', 'left', t0), isNull);
      expect(service.decidePhaseMessage('left', 'right', t0), isNull);
      expect(
        service.decidePhaseMessage('', 'front', t0),
        isNull,
        reason: '콜드 스타트(직전 클래스 없음)는 진입으로 보지 않는다',
      );
    });

    // T149: approach 없이 none -> 위도 진입(10/28 E10·E24), 건넌 직후는 제외.
    test('none -> front/left/right는 진입 안내를 낸다 (T149)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      for (final on in ['front', 'left', 'right']) {
        expect(FeedbackService().decidePhaseMessage('none', on, t0),
            '횡단보도 진입.', reason: 'none -> $on');
      }
      expect(FeedbackService().decidePhaseMessage('crossed', 'front', t0),
          isNull, reason: 'crossed -> 위는 여전히 침묵');
    });

    test('crossed 뒤 9초 안의 none -> 위는 침묵, 9초부터 진입 (T149)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      final s = FeedbackService();
      expect(s.decidePhaseMessage('front', 'crossed', t0), isNotNull);
      s.decidePhaseMessage('crossed', 'none', t0.add(const Duration(seconds: 1)));
      expect(
          s.decidePhaseMessage(
              'none', 'front', t0.add(const Duration(milliseconds: 8999))),
          isNull);
      expect(
          s.decidePhaseMessage(
              'none', 'front', t0.add(const Duration(seconds: 9))),
          '횡단보도 진입.');
      expect(FeedbackService.entryAfterCrossedQuiet,
          const Duration(seconds: 9));
    });

    test('발밑 인도 해제 건넘(T140) 뒤 0.8초 none -> 위는 침묵 (T149, 10/28 16:29:48)',
        () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      final s = FeedbackService()..noteHoldReleasedByGround(t0, crossed: true);
      expect(s.decidePhaseMessage('front', 'none', t0), '다 건넜어요.');
      expect(
          s.decidePhaseMessage(
              'none', 'front', t0.add(const Duration(milliseconds: 875))),
          isNull);
      expect(
          s.decidePhaseMessage(
              'none', 'right', t0.add(const Duration(seconds: 30))),
          '횡단보도 진입.');
    });

    test('approach -> 위는 건넌 직후라도 지금처럼 진입 (T149 범위 밖)', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      final s = FeedbackService();
      s.decidePhaseMessage('front', 'crossed', t0);
      expect(
          s.decidePhaseMessage(
              'approach', 'front', t0.add(const Duration(seconds: 2))),
          '횡단보도 진입.');
    });

    test('같은 전이가 3초 안에 반복되면(떨림) 억제한다', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final first = service.decidePhaseMessage('approach', 'front', t0);
      expect(first, isNotNull);

      final flicker = service.decidePhaseMessage(
        'approach',
        'front',
        t0.add(const Duration(seconds: 2)),
      );
      expect(flicker, isNull);

      final after = service.decidePhaseMessage(
        'approach',
        'front',
        t0.add(const Duration(seconds: 3)),
      );
      expect(after, isNotNull);
    });

    // T123(사용자 결정 2026-10-21): 3초 재쿨다운은 같은 문장끼리만.
    // 10/21 기록: "앞에 횡단보도" 뒤 0.87~2.87초 만에 위로 들어오면 "진입했습니다"가
    // 요청조차 되지 않았다(10번 중 8번).
    test('앞에 횡단보도 직후 진입은 3초 안이어도 안내한다 (T123)', () {
      final s = FeedbackService();
      final t0 = DateTime(2026, 10, 21, 17, 15, 0);
      final ko = AppStrings.of(AppLanguage.ko);
      expect(s.decidePhaseMessage('none', 'approach', t0),
          ko.approachAheadMessage);
      expect(
          s.decidePhaseMessage(
              'approach', 'front', t0.add(const Duration(milliseconds: 870))),
          ko.enteredCrosswalkMessage);
    });

    test('진입 직후 건넘도 서로 막지 않는다 (T123)', () {
      final s = FeedbackService();
      final t0 = DateTime(2026, 10, 21, 17, 15, 0);
      final ko = AppStrings.of(AppLanguage.ko);
      expect(s.decidePhaseMessage('approach', 'left', t0),
          ko.enteredCrosswalkMessage);
      expect(
          s.decidePhaseMessage(
              'front', 'crossed', t0.add(const Duration(seconds: 1))),
          ko.crossedCrosswalkMessage);
    });

    test('같은 문장은 여전히 3초 안에 다시 말하지 않는다 (T123)', () {
      final s = FeedbackService();
      final t0 = DateTime(2026, 10, 21, 17, 15, 0);
      final ko = AppStrings.of(AppLanguage.ko);
      expect(s.decidePhaseMessage('none', 'approach', t0),
          ko.approachAheadMessage);
      expect(
          s.decidePhaseMessage(
              'approach', 'front', t0.add(const Duration(seconds: 1))),
          ko.enteredCrosswalkMessage);
      // 떨림: approach -> none -> approach -> front 가 3초 안에 다시 일어남.
      expect(
          s.decidePhaseMessage(
              'none', 'approach', t0.add(const Duration(seconds: 2))),
          isNull);
      expect(
          s.decidePhaseMessage(
              'approach', 'front', t0.add(const Duration(milliseconds: 2500))),
          isNull);
      expect(
          s.decidePhaseMessage(
              'approach', 'front', t0.add(const Duration(milliseconds: 4000))),
          ko.enteredCrosswalkMessage);
    });

    testWidgets('alert(): none -> approach -> front가 바로 이어져도 진입 요청 (T123)',
        (tester) async {
      EventLog.instance.clearForTest();
      final ko = AppStrings.of(AppLanguage.ko);
      final s = FeedbackService();
      await s.alert('none', 0.9);
      await s.alert('approach', 0.9);
      await s.alert('front', 0.9);
      final says = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'say')
          .map((m) => (m['text'], m['act']))
          .toList();
      // T259: 진입은 앞말이 끝나면(가짜 TTS는 곧바로 끝남) 대기에서 바로 나온다.
      expect(says, [
        (ko.approachAheadMessage, 'speakNow'),
        (ko.enteredCrosswalkMessage, 'queue'),
        (ko.enteredCrosswalkMessage, 'speakNow'),
      ]);
      await _disposeIn(tester, s);
    });
  });

  // T63: 이탈에서 회복했을 때만 1회 발화. 처음부터 똑바로 가는 경우
  // (previousClass가 'left'/'right'가 아님)는 항상 null이어야 한다.
  group('FeedbackService.decideRecoveryMessage — 회복 안내 (T63)', () {
    test('left/right -> front에서만 발화한다', () {
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final fromLeft = FeedbackService();
      expect(fromLeft.decideRecoveryMessage('left', 'front', t0), '방향 맞아요');

      final fromRight = FeedbackService();
      expect(fromRight.decideRecoveryMessage('right', 'front', t0), '방향 맞아요');
    });

    test('처음부터 front였다면 발화하지 않는다', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideRecoveryMessage('front', 'front', t0), isNull);
      expect(service.decideRecoveryMessage('', 'front', t0), isNull);
      expect(service.decideRecoveryMessage('approach', 'front', t0), isNull);
    });

    test('front가 아닌 상태로의 전이는 발화하지 않는다', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      expect(service.decideRecoveryMessage('left', 'right', t0), isNull);
      expect(service.decideRecoveryMessage('left', 'none', t0), isNull);
    });

    test('짧은 시간 안의 반복(떨림)은 억제한다', () {
      final service = FeedbackService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);

      final first = service.decideRecoveryMessage('left', 'front', t0);
      expect(first, isNotNull);

      final flicker = service.decideRecoveryMessage(
        'left',
        'front',
        t0.add(const Duration(seconds: 1)),
      );
      expect(flicker, isNull);
    });
  });

  // Reviewer fix (Major): isSpeaking/isVibrating race-condition regression
  // tests. alert() itself entangles real flutter_tts/vibration platform
  // channels (see file header), and `Vibration.hasVibrator()` short-circuits
  // to `false` in the flutter_tester host environment regardless of any
  // mocking (it gates on `Platform.isAndroid`/`Platform.isIOS`, both false
  // on a desktop test host), so the vibration branch of alert() never runs
  // under `flutter test`. These tests instead exercise the exact guarded
  // state-transition helpers (`beginSpeechGeneration`/`finishSpeechGeneration`,
  // `activateVibrationIndicator`) that alert() calls internally to fix the
  // race — same code path, called directly instead of through the plugin
  // gate.
  group('FeedbackService — isVibrating race guard', () {
    test(
        'a single activation resets isVibrating to false after the '
        'vibration duration', () async {
      final service = FeedbackService();

      service.activateVibrationIndicator();
      expect(service.isVibrating.value, isTrue);

      // _vibrationDurationMs is 500ms; wait comfortably past it.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(service.isVibrating.value, isFalse);
    });

    test(
      'an earlier timer does not prematurely clear a later activation '
      '(rapid class-change scenario)',
      () async {
        final service = FeedbackService();

        // Simulates alert('left') immediately followed by alert('right')
        // within the 500ms vibration window (decideMessage bypasses the
        // cooldown on a class change, so this can happen in production).
        service.activateVibrationIndicator();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        service.activateVibrationIndicator();

        // 350ms after the second activation (550ms after the first): the
        // first call's timer would have fired at 500ms if it had not been
        // cancelled, incorrectly clearing the second activation's state.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(
          service.isVibrating.value,
          isTrue,
          reason: 'the first activation\'s timer must have been cancelled by '
              'the second activateVibrationIndicator() call',
        );

        // The second activation's own timer still fires ~150ms later.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(service.isVibrating.value, isFalse);
      },
    );
  });

  group('FeedbackService — isSpeaking race guard', () {
    test(
        'finishSpeechGeneration resets isSpeaking when it is the current '
        'generation', () {
      final service = FeedbackService();

      final generation = service.beginSpeechGeneration();
      expect(service.isSpeaking.value, isTrue);

      service.finishSpeechGeneration(generation);
      expect(service.isSpeaking.value, isFalse);
    });

    test(
      'a stale completion from an earlier call does not clear a newer '
      'call\'s isSpeaking (rapid class-change scenario)',
      () {
        final service = FeedbackService();

        // Simulates alert('left') starting speech, then alert('right')
        // starting a new utterance before the first one's completion
        // handler has fired.
        final firstGeneration = service.beginSpeechGeneration();
        final secondGeneration = service.beginSpeechGeneration();
        expect(service.isSpeaking.value, isTrue);

        // The first utterance's stale completion handler fires late — it
        // must not clear the second (current) utterance's isSpeaking.
        service.finishSpeechGeneration(firstGeneration);
        expect(
          service.isSpeaking.value,
          isTrue,
          reason: 'a stale handler for an older generation must not reset a '
              'newer, still-active speech',
        );

        // The second utterance's own completion handler correctly clears it.
        service.finishSpeechGeneration(secondGeneration);
        expect(service.isSpeaking.value, isFalse);
      },
    );
  });

  // T39: runtime setters used by SettingsScreen (language / TTS speed /
  // vibration duration), applied for the remainder of the session.
  group('FeedbackService — T39 runtime setters', () {
    test('defaults match the pre-T39 hardcoded values', () {
      final service = FeedbackService();

      expect(service.language, AppLanguage.ko);
      expect(service.speechRate, 0.5);
      expect(service.vibrationDurationMs, 500);
    });

    test(
        'updateVibrationDuration changes vibrationDurationMs immediately '
        'without touching any platform channel', () {
      final service = FeedbackService();

      service.updateVibrationDuration(800);

      expect(service.vibrationDurationMs, 800);
    });

    test('updateSpeechRate changes speechRate', () async {
      final service = FeedbackService();

      await service.updateSpeechRate(0.8);

      expect(service.speechRate, 0.8);
    });

    test(
      'updateLanguage changes language, and subsequent decideMessage() '
      'calls use the new language\'s deviation messages',
      () async {
        final service = FeedbackService();
        final t0 = DateTime(2026, 1, 1, 12, 0, 0);

        // Before switching: Korean (default).
        expect(service.decideMessage('left', mild, t0), leftMild);

        await service.updateLanguage(AppLanguage.en);
        expect(service.language, AppLanguage.en);

        // A class change ('left' -> 'right') bypasses cooldown, so this
        // is reachable immediately after the prior Korean alert above.
        final englishMessage = service.decideMessage(
          'right',
          mild,
          t0.add(const Duration(milliseconds: 1)),
        );
        expect(
          englishMessage,
          AppStrings.of(AppLanguage.en).rightDeviationMessageMild,
        );
      },
    );
  });

  group('FeedbackService — 끝 안내 (T102)', () {
    final t0 = DateTime(2026, 9, 27, 12, 0, 0);

    test('끝이면 끝 전용 문구(B안)를 낸다', () {
      expect(FeedbackService().decideMessage('left', 20, t0, atEdge: true),
          '3시 쪽으로, 가장자리');
      expect(FeedbackService().decideMessage('right', -20, t0, atEdge: true),
          '9시 쪽으로, 가장자리');
    });

    test('끝이 아니면 기존 문구 그대로', () {
      expect(FeedbackService().decideMessage('left', mild, t0), leftMild);
      expect(FeedbackService().decideMessage('right', -severe, t0),
          rightSevere);
    });

    test('같은 방향이라도 일반 이탈 -> 끝으로 바뀌면 쿨다운 안에서도 즉시 안내', () {
      final service = FeedbackService();
      expect(service.decideMessage('left', mild, t0), leftMild);
      // T160: 단계 상승(보통 → 강, |c| >= 29)일 때만 묶음을 깬다 — 35로 올린다.
      expect(
        service.decideMessage('left', 35, t0.add(const Duration(seconds: 1)),
            atEdge: true),
        '3시 쪽으로, 가장자리',
      );
      // 끝이 유지되면 쿨다운이 다시 걸린다.
      expect(
        service.decideMessage('left', 35, t0.add(const Duration(seconds: 2)),
            atEdge: true),
        isNull,
      );
    });

    test('끝에서 이미 튼 front면 회복 안내("직진하세요")는 침묵', () {
      expect(
        FeedbackService()
            .decideRecoveryMessage('left', 'front', t0, atEdge: true),
        isNull,
      );
    });

    test('끝에서 이미 튼 front로 들어올 때 "왼쪽 끝입니다" 1회', () {
      final service = FeedbackService();
      expect(
          service.decideEdgeTurnedMessage('left', t0,
              atEdge: true, edgeSteerClass: 'left'),
          isNull);
      expect(
        service.decideEdgeTurnedMessage(
            'front', t0.add(const Duration(seconds: 1)),
            atEdge: true, edgeSteerClass: 'left'),
        '위치는 왼쪽 끝',
      );
      // 머무는 동안은 반복하지 않는다(쿨다운이 지나도).
      expect(
        service.decideEdgeTurnedMessage(
            'front', t0.add(const Duration(seconds: 10)),
            atEdge: true, edgeSteerClass: 'left'),
        isNull,
      );
    });

    test('T158: 오른쪽 끝이면 "오른쪽 끝입니다", 쪽을 모르면 침묵', () {
      expect(
          FeedbackService().decideEdgeTurnedMessage('front', t0,
              atEdge: true, edgeSteerClass: 'right'),
          '위치는 오른쪽 끝');
      expect(
          FeedbackService().decideEdgeTurnedMessage('front', t0,
              atEdge: true, edgeSteerClass: null),
          isNull);
    });

    test('중앙에서의 front는 "왼쪽 끝입니다"를 내지 않는다', () {
      expect(
        FeedbackService().decideEdgeTurnedMessage('front', t0,
            atEdge: false, edgeSteerClass: null),
        isNull,
      );
    });

    test('경계에서 떨리면 3초 안의 재진입은 침묵, 이후 재진입은 안내', () {
      final service = FeedbackService();
      expect(
          service.decideEdgeTurnedMessage('front', t0,
              atEdge: true, edgeSteerClass: 'left'),
          '위치는 왼쪽 끝');
      service.decideEdgeTurnedMessage(
          'left', t0.add(const Duration(seconds: 1)),
          atEdge: true, edgeSteerClass: 'left');
      expect(
        service.decideEdgeTurnedMessage(
            'front', t0.add(const Duration(seconds: 2)),
            atEdge: true, edgeSteerClass: 'left'),
        isNull,
      );
      service.decideEdgeTurnedMessage(
          'left', t0.add(const Duration(seconds: 5)),
          atEdge: true, edgeSteerClass: 'left');
      expect(
        service.decideEdgeTurnedMessage(
            'front', t0.add(const Duration(seconds: 6)),
            atEdge: true, edgeSteerClass: 'left'),
        '위치는 왼쪽 끝',
      );
    });
  });

  // T230: 긴급도 진동 — 급할수록 켜짐이 길거나 많다. 차도는 긴급(종전 T104 짧게 3번).
  test('urgencyPattern: 주의 < 경고 < 긴급 (T230)', () {
    int on(List<int> p) => [for (var i = 1; i < p.length; i += 2) p[i]].fold(0, (a, b) => a + b);
    final info = urgencyPattern(Urgency.info),
        warn = urgencyPattern(Urgency.warn),
        urgent = urgencyPattern(Urgency.urgent);
    expect(info, [0, 80]);
    expect(on(info) < on(warn) && on(warn) < on(urgent), isTrue);
    // 경고는 짧게 빠르게 3번, 긴급은 길게 3번.
    expect([for (var i = 1; i < warn.length; i += 2) warn[i]], [120, 120, 120]);
    expect([for (var i = 1; i < urgent.length; i += 2) urgent[i]], [450, 450, 450]);
  });

  // T255: 말이 없는 장애물 진동이 오토바이·길 안내와 같아 구별이 안 됐다(12/26).
  test('T255: 진동 모양이 서로 다르고, 가장자리 빠른 상승 문장은 보통 문장과 다르다', () {
    expect(Urgency.values.map((u) => urgencyPattern(u).join(',')).toSet(),
        hasLength(Urgency.values.length));
    final s = AppStrings.of(AppLanguage.ko);
    // 같으면 AudioPolicy가 same_p0로 버린다.
    expect(s.leftEdgeRapidMessage, isNot(s.leftEdgeMessage));
    expect(s.rightEdgeRapidMessage, isNot(s.rightEdgeMessage));
  });

  // T236(Astra R4): 12/14 긴급 진동 58번 중 26번이 다른 진동에 덮였다.
  test('T236: 긴급 진동이 끝날 때까지 다른 진동은 건너뛴다(vib.skip why=urgent)', () {
    EventLog.instance.clearForTest();
    final t0 = DateTime(2026, 12, 17, 12);
    final s = FeedbackService();
    expect(s.skipForUrgent('left', t0), isFalse, reason: '긴급 진동 전');
    s.noteUrgentVibration(t0, 1550);
    expect(s.skipForUrgent('left', t0.add(const Duration(milliseconds: 1549))),
        isTrue);
    expect(s.skipForUrgent('left', t0.add(const Duration(milliseconds: 1550))),
        isFalse);
    final skips = EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'vib.skip')
        .toList();
    expect(skips.single, containsPair('why', 'urgent'));
    expect(urgencyPattern(Urgency.urgent).fold<int>(0, (a, b) => a + b), 1550);
  });

  // T106: 진동 기록 — 앱이 요청한 패턴을 그대로 남긴다.
  group('FeedbackService — 진동 기록 (T106)', () {
    test('패턴 지원 기기: 요청한 패턴 그대로', () {
      final d = FeedbackService.vibrationLogData('left', [0, 125, 125, 125],
          hasVibrator: true, supportsPattern: true, fallbackMs: 500);
      expect(d, {
        'kind': 'left',
        'ok': true,
        'mode': 'pattern',
        'pat': [0, 125, 125, 125],
      });
    });

    test('패턴 미지원 기기: 실제로 나간 단일 진동 길이', () {
      final d = FeedbackService.vibrationLogData('road', [0, 125, 125, 125],
          hasVibrator: true, supportsPattern: false, fallbackMs: 500);
      expect(d['mode'], 'single');
      expect(d['pat'], [0, 500]);
    });

    test('T132: 방향 진동이면 단계(lvl)와 적용 간격(gap ms)을 붙인다', () {
      final d = FeedbackService.vibrationLogData('right', [0, 500],
          hasVibrator: true,
          supportsPattern: true,
          fallbackMs: 500,
          level: 2,
          gapMs: 1000);
      expect(d['lvl'], 2);
      expect(d['gap'], 1000);
      final n = FeedbackService.vibrationLogData('left', [0, 125, 125, 125],
          hasVibrator: false,
          supportsPattern: false,
          fallbackMs: 500,
          level: 1,
          gapMs: 1500);
      expect(n, {
        'kind': 'left',
        'ok': false,
        'why': 'no_vibrator',
        'lvl': 1,
        'gap': 1500
      });
    });

    // T143: '이미 틀었음'(front + 끝)은 끝 유도 방향의 보통 단계 박자로 진동한다.
    test('T143: edgeTurnedVibrationClass — front + 끝일 때만 중앙 쪽 방향', () {
      expect(FeedbackService.edgeTurnedVibrationClass('front', true, 'left'),
          'left');
      expect(FeedbackService.edgeTurnedVibrationClass('front', true, 'right'),
          'right');
      expect(FeedbackService.edgeTurnedVibrationClass('front', false, 'left'),
          isNull);
      expect(FeedbackService.edgeTurnedVibrationClass('left', true, 'left'),
          isNull);
      expect(
          FeedbackService.edgeTurnedVibrationClass('front', true, null), isNull);
    });

    test('T143: 이미 틀었음 동안 lvl0 진동, 왼쪽 끝입니다는 들어갈 때 한 번', () async {
      EventLog.instance.clearForTest();
      // T157 P1: 단계 2→0(T160)은 700ms 유지 뒤 — 호출 사이를 800ms로 둔다.
      var now = DateTime(2026, 10, 29, 16, 0, 0);
      final s = FeedbackService()..clock = (() => now);
      final ko = AppStrings.of(AppLanguage.ko);
      // 왼쪽 끝 유도 → 이미 틀었음 3번. T146: 단계는 보정각 c로(T162: 40 → 단계 2).
      await s.alert('left', 0.9, angleDegrees: 40, atEdge: true,
          edgeSteerClass: 'left');
      expect(s.vibrationPolicy.lastLevel, 2);
      for (var i = 0; i < 3; i++) {
        now = now.add(const Duration(milliseconds: 800));
        await s.alert('front', 0.9, angleDegrees: 0, atEdge: true,
            edgeSteerClass: 'left');
      }
      expect(s.vibrationPolicy.lastLevel, 0);
      expect(s.vibrationPolicy.lastClass, 'left',
          reason: '직진(회복)으로 보지 않는다 — 회복 진동·딩 없음');
      final lines = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .toList();
      final alerts = lines.where((m) => m['ev'] == 'alert').toList();
      expect(alerts.skip(1).map((m) => m['vibAs']), ['left', 'left', 'left']);
      expect(
          alerts.where((m) => m['edgeTurned'] == ko.leftEdgeTurnedMessage),
          hasLength(1));
      expect(lines.where((m) => m['ev'] == 'vib' && m['kind'] == 'recover'),
          isEmpty);
      // 끝을 벗어나 일반 직진이 되면 그때 회복 진동(lvl0을 700ms 넘게 냈음).
      now = now.add(const Duration(milliseconds: 800));
      await s.alert('front', 0.9, angleDegrees: 0);
      expect(s.vibrationPolicy.lastClass, 'front');
      expect(
          EventLog.instance.earlyLines
              .map((l) => jsonDecode(l) as Map<String, dynamic>)
              .where((m) => m['ev'] == 'vib' && m['kind'] == 'recover'),
          hasLength(1));
    });

    test('T164 L1: levelAngleDegrees가 있으면 단계는 그것으로, 로그 ang은 c 그대로',
        () async {
      EventLog.instance.clearForTest();
      final now = DateTime(2026, 11, 5, 10, 0, 0);
      final s = FeedbackService()..clock = (() => now);
      // 평활각 25, 끝 보정으로 c 45 → 단계 0(약).
      await s.alert('left', 0.9, angleDegrees: 45, levelAngleDegrees: 25);
      expect(s.vibrationPolicy.lastLevel, 0);
      final alert = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .firstWhere((m) => m['ev'] == 'alert');
      expect(alert['ang'], 45);
      expect(alert['lvAng'], 25);
      await s.dispose();
    });

    test('T132: alert()는 이번 프레임 단계로 진동 간격을 정하고 기록한다', () async {
      // 테스트 호스트는 진동기가 없다(ok=false) — 단계·간격이 기록되는지만 본다.
      EventLog.instance.clearForTest();
      var now = DateTime(2026, 10, 29, 16, 0, 0);
      final s = FeedbackService()..clock = (() => now);
      // T146: 단계는 보정각 c로 — 끝 + c = −35 → 큰 이탈(2).
      await s.alert('right', 0.9, angleDegrees: -35, atEdge: true);
      expect(s.vibrationPolicy.lastLevel, 2);
      // 같은 방향, 단계가 내려감(큰 → 보통): 음성은 묶인다. T157 P1: 진동 박자는 700ms
      // 유지 — 100ms 뒤에는 아직 2, 800ms에 T160 2 → 0 바로(간격 0.6초, T139).
      now = now.add(const Duration(milliseconds: 100));
      await s.alert('right', 0.9, angleDegrees: -mild);
      expect(s.vibrationPolicy.lastLevel, 2);
      now = now.add(const Duration(milliseconds: 700));
      await s.alert('right', 0.9, angleDegrees: -mild);
      expect(s.vibrationPolicy.lastLevel, 0);
      expect(s.vibrationPolicy.lastInterval,
          const Duration(milliseconds: 600));
      final vib = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'vib')
          .toList();
      expect(vib.first['kind'], 'right');
      expect(vib.first['lvl'], 2);
      expect(vib.first['gap'], 300);
      await s.dispose();
    });

    // T146: 끝에서 중앙 쪽으로 돌면(보정각 c가 줄면) 진동 단계가 내려간다(T160: 2→0).
    test('T160: 끝에서 중앙 쪽으로 돌면 진동 단계 2→0, 간격 300→600', () async {
      EventLog.instance.clearForTest();
      // T157 P1: 내려가는 단계는 700ms마다 한 단계 — 호출 사이를 800ms로 둔다.
      var now = DateTime(2026, 10, 29, 16, 0, 0);
      final s = FeedbackService()..clock = (() => now);
      final levels = <int>[];
      final gaps = <int>[];
      for (final c in <double>[40, 33, 28, 18, 15]) {
        now = now.add(const Duration(milliseconds: 800));
        await s.alert('left', 0.9,
            angleDegrees: c, atEdge: true, edgeSteerClass: 'left');
        levels.add(s.vibrationPolicy.lastLevel);
        gaps.add(s.vibrationPolicy.lastInterval.inMilliseconds);
      }
      expect(levels, [2, 2, 0, 0, 0]); // T162: 33 >= 32라 2 유지
      expect(gaps, [300, 300, 600, 600, 600]);
      expect(s.isSevere, isFalse);
      await s.dispose();
    });

    test('T162: 강 경계(35) 근처가 ±3° 흔들려도 진동 단계가 깜빡이지 않는다', () async {
      final s = FeedbackService();
      final levels = <int>[];
      for (final c in <double>[36, 33.5, 34.2, 32.4, 35.9, 33, 34.6]) {
        await s.alert('left', 0.9,
            angleDegrees: c, atEdge: true, edgeSteerClass: 'left');
        levels.add(s.vibrationPolicy.lastLevel);
      }
      expect(levels, everyElement(2));
      await s.dispose();
    });

    test('진동기가 없으면 ok=false와 이유', () {
      final d = FeedbackService.vibrationLogData('recover', [0, 125],
          hasVibrator: false, supportsPattern: false, fallbackMs: 500);
      expect(d, {'kind': 'recover', 'ok': false, 'why': 'no_vibrator'});
    });

    test('surfaceAlert(블록 위)는 진동 요청을 기록에 남긴다', () async {
      // 테스트 호스트는 진동기가 없다고 답한다(위 race guard 주석) — 그래서
      // ok=false 줄이 남는다. 기록 지점이 진동 경로에 붙어 있는지를 확인한다.
      EventLog.instance.clearForTest();
      await FeedbackService().surfaceAlert([SurfaceEvent.linearOn]);
      final vib = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'vib')
          .toList();
      expect(vib, hasLength(1));
      expect(vib.single['kind'], 'line_on');
    });

    // T137(결정 2-b): 점자블록 좌우·벗어남은 말하지 않고 기록만.
    group('T137 점자블록 좌우·벗어남 음성 끄기', () {
      final ko = AppStrings.of(AppLanguage.ko);
      List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == ev)
          .toList();
      Iterable<Object?> spokenOrQueued() => EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => (m['ev'] as String).startsWith('say'))
          .map((m) => m['text']);

      test('상수로 꺼져 있고, 좌우·벗어남·멈춤 블록(T148)만 끈다', () {
        expect(SurfaceGuide.linearSideSpeechEnabled, isFalse);
        expect(SurfaceGuide.isMuted(SurfaceEvent.linearLeft), isTrue);
        expect(SurfaceGuide.isMuted(SurfaceEvent.linearRight), isTrue);
        expect(SurfaceGuide.isMuted(SurfaceEvent.linearLost), isTrue);
        // T148: 멈춤 블록도 꺼짐(SurfaceGuide.dotBlockSpeechEnabled).
        expect(SurfaceGuide.dotBlockSpeechEnabled, isFalse);
        expect(SurfaceGuide.isMuted(SurfaceEvent.dotBlock), isTrue);
        expect(SurfaceGuide.isMuted(SurfaceEvent.linearOn), isFalse);
        expect(SurfaceGuide.isMuted(SurfaceEvent.road), isFalse);
      });

      test('좌우·벗어남은 말하지 않고 surf.mute만 남긴다', () async {
        EventLog.instance.clearForTest();
        final s = FeedbackService();
        await s.surfaceAlert([SurfaceEvent.linearLeft]);
        await s.surfaceAlert([SurfaceEvent.linearRight]);
        await s.surfaceAlert([SurfaceEvent.linearLost]);
        final said = spokenOrQueued().toList();
        expect(said, isNot(contains(ko.surfaceLinearLeftMessage)));
        expect(said, isNot(contains(ko.surfaceLinearRightMessage)));
        expect(said, isNot(contains(ko.surfaceLinearLostMessage)));
        expect(lines('surf.mute').map((m) => m['names']), [
          ['linearLeft'],
          ['linearRight'],
          ['linearLost'],
        ]);
        expect(lines('vib'), isEmpty, reason: '좌우·벗어남은 원래 진동 없음');
      });

      // T148: 멈춤 블록은 말하지 않고(보류 타이머도 없음) surf.mute에 남긴다. 진동은 원래 없다.
      testWidgets('멈춤 블록은 말하지 않고 surf.mute만, 선형 있음은 그대로 진동', (tester) async {
        EventLog.instance.clearForTest();
        final s = FeedbackService();
        await s.alert('none', 0.9);
        await s.surfaceAlert([SurfaceEvent.linearLost, SurfaceEvent.dotBlock]);
        await tester.pump(const Duration(seconds: 2));
        expect(spokenOrQueued(), isNot(contains(ko.surfaceDotBlockMessage)));
        expect(lines('surf.mute').single['names'], ['linearLost', 'dotBlock']);
        expect(lines('vib'), isEmpty, reason: '멈춤 블록은 원래 진동 없음');
        EventLog.instance.clearForTest();
        await FeedbackService().surfaceAlert([SurfaceEvent.linearOn]);
        expect(lines('surf.mute'), isEmpty);
        expect(lines('vib').single['kind'], 'line_on');
      });
    });
  });

  // T40: OnboardingScreen's general-purpose read-aloud, reusing _speak().
  group('FeedbackService.decideHeldRecovery — 회복 안내 보류 (T108 Q1)', () {
    final t0 = DateTime(2026, 10, 12, 12, 0, 0);
    Duration ms(int v) => Duration(milliseconds: v);

    test('front가 1.0초 안 됐으면 기다린다 (T194 B: 0.7 → 1.0)', () {
      for (final v in [500, 700, 999]) {
        expect(
            FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(v)),
                deviationPlaying: false),
            HeldRecoveryVerdict.wait,
            reason: '$v');
      }
    });

    test('front가 1.0초 유지되고 이탈 경고가 없으면 말한다', () {
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(1000)),
              deviationPlaying: false),
          HeldRecoveryVerdict.speak);
    });

    test('T194 B: 끝 이미 틀었음(edge) 안내는 종전 0.7초 그대로', () {
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(700)),
              deviationPlaying: false, edge: true),
          HeldRecoveryVerdict.speak);
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(2800)),
              deviationPlaying: true, edge: true),
          HeldRecoveryVerdict.expire);
    });

    // T236(Astra R2): 12/14 기록 줄 9089~9104 — 끝이 풀린 뒤 보류한 끝 안내가 재생됨.
    test('T236: 끝 안내(edge)는 이번 프레임이 끝이 아니면 취소한다', () {
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(750)),
              deviationPlaying: false, edge: true, atEdgeNow: false),
          HeldRecoveryVerdict.cancel);
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(750)),
              deviationPlaying: false, edge: true, atEdgeNow: true),
          HeldRecoveryVerdict.speak);
      // 일반 회복 안내는 끝 여부와 상관없다.
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(1000)),
              deviationPlaying: false, atEdgeNow: false),
          HeldRecoveryVerdict.speak);
    });

    test('이탈 경고가 재생 중이면 끊지 않고 기다린다', () {
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(1000)),
              deviationPlaying: true),
          HeldRecoveryVerdict.wait);
    });

    test('기다리다 3.0초가 넘으면 버린다', () {
      expect(
          FeedbackService().decideHeldRecovery('front', t0, t0.add(ms(3100)),
              deviationPlaying: true),
          HeldRecoveryVerdict.expire);
    });

    test('front가 아니게 되면(깜빡임) 취소한다', () {
      for (final c in ['left', 'right', 'none', 'approach']) {
        expect(
            FeedbackService().decideHeldRecovery(c, t0, t0.add(ms(300)),
                deviationPlaying: false),
            HeldRecoveryVerdict.cancel,
            reason: c);
      }
    });
  });

  group('FeedbackService.supersedesDotBlock — 연석 겹침 (T108 Q3)', () {
    final s = AppStrings.of(AppLanguage.ko);

    bool sup(String m, String? active) => FeedbackService.supersedesDotBlock(
        m, active,
        approachMessage: s.approachAheadMessage,
        dotBlockMessage: s.surfaceDotBlockMessage);

    test('앞에 횡단보도는 재생 중인 멈춤 블록을 대체한다', () {
      expect(sup(s.approachAheadMessage, s.surfaceDotBlockMessage), isTrue);
    });

    test('그 밖의 조합은 대체하지 않는다', () {
      expect(sup(s.approachAheadMessage, null), isFalse);
      expect(sup(s.crossedCrosswalkMessage, s.surfaceDotBlockMessage), isFalse);
      expect(sup(s.approachAheadMessage, s.crossedCrosswalkMessage), isFalse);
    });
  });

  group('FeedbackService.cautionMessage — 주의 구역 문구 (T105)', () {
    final s = AppStrings.of(AppLanguage.ko);

    test('하나면 그 문구', () {
      expect(FeedbackService.cautionMessage([CautionEvent.manholeGrating], s), '발밑 주의');
      expect(FeedbackService.cautionMessage([CautionEvent.treeZone], s), '가로수 주의');
    });

    test('같은 판정에서 둘 다면 C1 -> C2 차례로 한 문장 (C8)', () {
      expect(
          FeedbackService.cautionMessage(
              [CautionEvent.treeZone, CautionEvent.manholeGrating], s),
          '발밑 주의. 가로수 주의');
    });

    test('없으면 null', () {
      expect(FeedbackService.cautionMessage(const [], s), isNull);
    });
  });

  group('FeedbackService — speak (T40)', () {
    test('drives the same isSpeaking generation guard as alert()', () async {
      final service = FeedbackService();

      final future = service.speak('테스트 안내 문구');
      // beginSpeechGeneration() runs synchronously before any await, so
      // isSpeaking must already be true right after speak() is called.
      expect(service.isSpeaking.value, isTrue);

      await future;
      expect(service.isSpeaking.value, isFalse);
    });
  });

  // T118: 대기 꺼내기 타이머 여유 — 조금 일찍 울려 헛도는 것을 막는다.
  group('대기 꺼내기 타이머 (T118)', () {
    final t0 = DateTime(2026, 10, 19, 16, 54, 0);
    test('간격 끝까지 남은 시간에 20ms를 더한다', () {
      expect(FeedbackService.drainMargin, const Duration(milliseconds: 20));
      expect(
          FeedbackService.drainDelay(
              t0.add(const Duration(milliseconds: 500)), t0),
          const Duration(milliseconds: 520));
    });
    test('µs만 남았어도 20ms 넘게 기다린다 (10/19 L3471 반복)', () {
      final d = FeedbackService.drainDelay(
          t0.add(const Duration(microseconds: 300)), t0);
      expect(d > const Duration(milliseconds: 20), isTrue);
    });
    test('이미 지났거나 직전 발화가 없으면 20ms', () {
      expect(FeedbackService.drainDelay(t0, t0),
          const Duration(milliseconds: 20));
      expect(FeedbackService.drainDelay(null, t0),
          const Duration(milliseconds: 20));
    });
  });

  // T118(사용자 확정 A): 횡단보도 없음에서 멈춤 블록은 1.3초 보류.
  group('멈춤 블록 보류 (T118)', () {
    test('보류 시간은 1.3초', () {
      expect(FeedbackService.dotBlockHold, const Duration(milliseconds: 1300));
    });
    test('횡단보도 없음·콜드스타트에서만 보류한다', () {
      expect(FeedbackService.holdsDotBlock('none'), isTrue);
      expect(FeedbackService.holdsDotBlock(''), isTrue);
      for (final c in ['crossed', 'approach', 'front', 'left', 'right']) {
        expect(FeedbackService.holdsDotBlock(c), isFalse, reason: c);
      }
    });
  });

  // T118 보완(리뷰 4): 보류·대기 타이머 동작을 고정한다. testWidgets의 가짜 시계로
  // 타이머를 돌린다(서비스 안의 DateTime.now()는 실제 시각 그대로).
  group('멈춤 블록 보류·대기 타이머 (T118 보완)', () {
    final ko = AppStrings.of(AppLanguage.ko);
    final dotBlock = ko.surfaceDotBlockMessage;
    final approach = ko.approachAheadMessage;
    // T148: 멈춤 블록 음성이 꺼져 있으면(SurfaceGuide.dotBlockSpeechEnabled) 보류 경로를
    // 지나지 않는다. 다시 켜면 이 시험들이 그대로 돈다.
    const dotSkip = !SurfaceGuide.dotBlockSpeechEnabled;

    List<Map<String, dynamic>> logged(String ev, String text) =>
        EventLog.instance.earlyLines
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .where((m) => m['ev'] == ev && m['text'] == text)
            .toList();

    testWidgets('(a) 횡단보도 없음에서 블록은 1.3초 뒤 발화', skip: dotSkip, (tester) async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.dotBlock]);
      expect(logged('say.defer', dotBlock), hasLength(1));
      await tester.pump(const Duration(milliseconds: 1200));
      expect(logged('say', dotBlock), isEmpty, reason: '1.3초 전에는 침묵');
      await tester.pump(const Duration(milliseconds: 200));
      expect(logged('say', dotBlock), hasLength(1));
      expect(logged('say', dotBlock).single['act'], 'speakNow');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets("(b) 보류 중 none -> approach면 블록 취소, '앞에 횡단보도'만",
        skip: dotSkip, (tester) async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.dotBlock]);
      await tester.pump(const Duration(milliseconds: 500));
      await s.alert('approach', 0.9);
      await tester.pump(const Duration(seconds: 2));
      expect(logged('say', dotBlock), isEmpty);
      expect(logged('say.cancel', dotBlock).single['why'], 'superseded');
      expect(logged('say', approach), hasLength(1));
    });

    testWidgets('(c) 보류 중 front로 바뀌면 발화하지 않는다', skip: dotSkip, (tester) async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.dotBlock]);
      await tester.pump(const Duration(milliseconds: 500));
      await s.alert('front', 0.9);
      await tester.pump(const Duration(seconds: 2));
      expect(logged('say', dotBlock), isEmpty);
      expect(logged('say.cancel', dotBlock).single['why'], 'state');
    });

    testWidgets('(d) 마지막 상태가 위(front, hold 중 포함)·crossed면 즉시 발화',
        skip: dotSkip, (tester) async {
      // hold 동안에는 alert가 불리지 않아 마지막 상태가 front로 남는다.
      for (final last in ['front', 'crossed']) {
        EventLog.instance.clearForTest();
        final s = FeedbackService();
        await s.alert(last, 0.9);
        await s.surfaceAlert([SurfaceEvent.dotBlock]);
        expect(logged('say.defer', dotBlock), isEmpty, reason: last);
        expect(logged('say', dotBlock), hasLength(1), reason: last);
        await tester.pump(const Duration(seconds: 2));
      }
    });

    testWidgets('(e) dispose는 보류 타이머를 취소한다', skip: dotSkip, (tester) async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.dotBlock]);
      await s.dispose();
      await tester.pump(const Duration(seconds: 2));
      expect(logged('say', dotBlock), isEmpty);
    });

    testWidgets(
        "(f) front -> 일찍 해제 -> none -> crossed가 hold 시작 10초 안이면 '건넜습니다'",
        (tester) async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('front', 0.9);
      // hold 시작 8초 뒤가 지금, 해제는 6초 전 — 해제 + 5초는 이미 지났다.
      final now = DateTime.now();
      s.noteHoldReleasedByGround(now.subtract(const Duration(seconds: 6)),
          holdStartedAt: now.subtract(const Duration(seconds: 8)));
      await s.alert('none', 0.9);
      await s.alert('crossed', 0.9);
      expect(logged('say', ko.crossedCrosswalkMessage), hasLength(1));
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('(g) 대기 칸이 찬 상태에서 같은 안내는 한 번만 대기로 기록된다',
        skip: dotSkip, (tester) async {
      // 최소 간격은 실제 시각으로 재므로, 이 시험은 실제 시간으로 돌린다.
      await tester.runAsync(() async {
        EventLog.instance.clearForTest();
        final s = FeedbackService();
        await s.alert('front', 0.9); // 블록을 바로 처리하는 상태
        await s.surfaceAlert([SurfaceEvent.dotBlock]); // 재생
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await s.surfaceAlert([SurfaceEvent.dotBlock]); // 최소 간격 -> 대기
        await s.surfaceAlert([SurfaceEvent.dotBlock]); // 칸이 참 -> 버림
        await Future<void>.delayed(const Duration(milliseconds: 1800));
        final says = logged('say', dotBlock);
        expect(says.where((m) => m['act'] == 'queue'), hasLength(1));
        expect(says.where((m) => m['why'] == 'slot_full'), hasLength(1));
        expect(says.where((m) => m['act'] == 'speakNow'), hasLength(2),
            reason: '처음 1번 + 대기에서 꺼낸 1번');
        expect(says, hasLength(4));
      });
    });
  });

  // T133(사용자 승인 안 A): 서 있으면 같은 방향 음성 반복 대신 진동만.
  test('T260: 같은 방향 묶음 안이라도 가장자리에 처음 닿으면 2초 뒤 한 번 말한다', () {
    final s = FeedbackService();
    final t0 = DateTime(2026, 12, 28, 16, 17, 24);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    String? right(int ms, double angle, {bool edge = false}) =>
        s.decideMessage('right', angle, at(ms), atEdge: edge);
    expect(right(0, -40), isNotNull); // 즉시 9시 쪽으로
    expect(right(1900, -20, edge: true), isNull); // 방금 말함
    expect(right(2100, -20, edge: true), contains('가장자리'));
    expect(right(5000, -20, edge: true), isNull); // 이미 가장자리를 말함
    expect(right(7000, -20), isNull); // 묶음 6초는 그대로
  });

  group('서 있을 때 같은 방향 반복 생략 (T133)', () {
    final t0 = DateTime(2026, 10, 25, 18, 9, 35);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    const severe = 40.0; // T162: 강 경계 35 위(종전 30)

    /// [fromMs]~[toMs] 동안 가만히 선 가속도(중력만)를 66ms마다 넣는다.
    void stand(FeedbackService s, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.stillness.add(0, 0, 9.81, at(ms));
      }
    }

    List<Map<String, dynamic>> cancels() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'say.cancel')
        .toList();

    // T207 ②(안 가): 서 있으면 첫 경고·재경고 모두 말하지 않는다(진동은 그대로).
    test('T207: 서 있으면 첫 경고도 말하지 않는다(say.cancel why=still_all)', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      stand(s, -3000, 0);
      expect(s.decideMessage('left', mild, at(0)), isNull);
      stand(s, 66, 6500);
      expect(s.decideMessage('left', mild, at(6500)), isNull);
      expect(cancels().last, containsPair('why', 'still_all'));
      expect(cancels().last['text'], leftMild);
      // 진동은 그대로 — 진동 정책은 서 있음과 무관하다.
      expect(s.vibrationPolicy.decidePattern('left', at(0), 500), isNotNull);
      expect(s.vibrationPolicy.decidePattern('left', at(3100), 500), isNotNull);
    });

    test('서 있지 않으면 6초 재경고는 종전대로 말한다', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, at(0)), leftMild);
      expect(s.decideMessage('left', mild, at(6500)), leftMild);
    });

    test('T207: 서 있으면 단계 오름·방향 바뀜·회복 뒤 새 이탈도 말하지 않는다', () {
      final s = FeedbackService();
      stand(s, -3000, 9000);
      expect(s.decideMessage('left', mild, at(0)), isNull);
      expect(s.decideMessage('left', severe, at(1000)), isNull);
      expect(s.decideMessage('right', mild, at(2000)), isNull);
      s.decideMessage('front', null, at(7000));
      s.decideMessage('front', null, at(8000));
      expect(s.decideMessage('left', mild, at(9000)), isNull);
    });

    test('T207: 서 있다가 걸음을 떼면 바로 말한다', () {
      final s = FeedbackService();
      stand(s, -3000, 0);
      expect(s.decideMessage('left', mild, at(0)), isNull);
      for (var ms = 66; ms <= 1000; ms += 66) {
        s.addAccelerometer(0, 0, (ms ~/ 66).isEven ? 12.0 : 7.6, at(ms));
      }
      expect(s.isStillAt(at(1000)), isFalse);
      expect(s.decideMessage('left', mild, at(1000)), leftMild);
    });

    test('센서가 멈추면 서 있음으로 보지 않는다 — 재경고를 말한다', () {
      final s = FeedbackService();
      stand(s, -3000, 0);
      expect(s.decideMessage('left', mild, at(0)), isNull);
      expect(s.decideMessage('left', mild, at(6500)), leftMild,
          reason: '마지막 표본이 6.5초 전');
    });

    test('addAccelerometer: 서 있음이 바뀌면 still 기록(on, mot)', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      for (var ms = 0; ms <= 3000; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, at(ms));
      }
      for (var ms = 3066; ms <= 4000; ms += 66) {
        s.addAccelerometer(0, 0, ms % 132 == 0 ? 12.0 : 7.6, at(ms));
      }
      final still = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'still')
          .toList();
      expect(still.map((m) => m['on']), [true, false]);
      expect(still.first['mot'], lessThan(StillnessDetector.stillThreshold));
      expect(still.last['mot'],
          greaterThanOrEqualTo(StillnessDetector.moveThreshold));
    });

    // T137(결정 5): 흔들림 값을 1초에 한 줄.
    List<Map<String, dynamic>> motLines() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'mot')
        .toList();

    test('T137: 기록이 켜져 있으면 mot를 1초 간격으로 남긴다(값, still)', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      for (var ms = 0; ms <= 3960; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, at(ms));
      }
      final mot = motLines();
      // 창이 찬 첫 표본(5번째, 264ms)부터 1초마다: 264, 1320, 2376, 3432.
      expect(mot, hasLength(4));
      for (final m in mot) {
        expect(m['mot'], lessThan(StillnessDetector.stillThreshold));
        expect(m['still'], isA<bool>());
      }
      expect(mot.first['still'], isFalse);
      expect(mot.last['still'], isTrue, reason: '2초 넘게 가만히 섬');
      // 기준값·판정은 그대로: still on 기록은 종전대로 1번.
      expect(
          EventLog.instance.earlyLines
              .map((l) => jsonDecode(l) as Map<String, dynamic>)
              .where((m) => m['ev'] == 'still')
              .map((m) => m['on']),
          [true]);
    });

    test('T137: 기록 남기기가 꺼져 있으면 mot가 없다', () {
      EventLog.instance.clearForTest();
      final tapped = <String>[];
      EventLog.instance.tap = (ev, data, at) => tapped.add(ev);
      EventLog.instance.setEnabled(false);
      final s = FeedbackService();
      for (var ms = 0; ms <= 3960; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, at(ms));
      }
      EventLog.instance.tap = null;
      expect(motLines(), isEmpty);
      expect(tapped, isNot(contains('mot')));
      expect(s.stillness.isStill, isTrue, reason: '판정은 기록과 무관');
      EventLog.instance.clearForTest();
    });
  });

  // T142: 같은 방향 반복 진동을 경고 호출 주기(약 272ms)와 분리 — 타이머가
  // 마지막 진동 + 단계 간격(600/350/250ms, T146부터 600/350/300ms)에 맞춰 울린다.
  group('T157 P1 진동 단계 하강 최소 유지', () {
    final t0 = DateTime(2026, 10, 29, 16, 0, 0);
    late _FakeSched sched;
    late FeedbackService s;
    late List<(int, int)> vibs; // (ms, 단계) — 복귀 확인 진동은 -1
    DateTime? lastSeen;

    void record() {
      final at = s.vibrationPolicy.lastVibratedAt;
      if (at != null && at != lastSeen) {
        lastSeen = at;
        final cls = s.vibrationPolicy.lastClass;
        vibs.add((
          at.difference(t0).inMilliseconds,
          cls == 'front' ? -1 : s.vibrationPolicy.lastLevel
        ));
      }
    }

    setUp(() {
      EventLog.instance.clearForTest();
      sched = _FakeSched(t0);
      s = FeedbackService()
        ..clock = (() => sched.now)
        ..chimePlayer = (() async {})
        ..timerFactory = (d, cb) => sched.create(d, () {
              cb();
              record();
            });
      vibs = [];
      lastSeen = null;
    });

    tearDown(() async => s.dispose());

    Future<void> alertAt(int ms, String cls, {double? angle}) async {
      sched.advanceTo(t0.add(Duration(milliseconds: ms)));
      await s.alert(cls, 0.9, angleDegrees: angle);
      record();
    }

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    test('T160: 큰 이탈(2) 뒤 바로 직진이어도 2→0 박자를 700ms씩 내고 멈춘다', () async {
      await alertAt(0, 'left', angle: 40);
      for (var ms = 250; ms <= 2500; ms += 250) {
        await alertAt(ms, 'front', angle: 0);
      }
      final levels = vibs.where((v) => v.$2 >= 0).toList();
      expect(levels.where((v) => v.$1 < 700).every((v) => v.$2 == 2), isTrue);
      expect(levels.any((v) => v.$2 == 1), isFalse, reason: '단계 1 없음');
      expect(levels.any((v) => v.$2 == 0), isTrue, reason: '보통 단계 박자');
      final recover = vibs.where((v) => v.$2 == -1).single;
      // 단계 0은 750(700 뒤 첫 호출), 멈춤은 1500.
      expect(recover.$1, 1500);
      expect(levels.last.$1, lessThan(1500));
      final end = lines('vib.dwell').where((m) => m['act'] == 'end').single;
      expect(end['late'], 1250, reason: '직진 판정(250) 뒤 1250ms');
      expect(lines('vib.dwell').where((m) => m['act'] == 'step').length, 1);
    });

    test('직진 확인 딩은 유지가 끝난 뒤 울린다(유지 중에는 없음)', () async {
      await alertAt(0, 'left', angle: 35); // T160: 단계 2(25는 이제 보통)
      await alertAt(250, 'front', angle: 0);
      await alertAt(500, 'front', angle: 0);
      expect(lines('chime'), isEmpty);
      for (var ms = 750; ms <= 1500; ms += 250) {
        await alertAt(ms, 'front', angle: 0);
      }
      expect(lines('chime'), isNotEmpty);
    });

    test('처음부터 보통 단계(0)였던 이탈은 유지 없이 직진 1초 뒤 확인(T194 B)',
        () async {
      await alertAt(0, 'left', angle: 15);
      await alertAt(250, 'front', angle: 0);
      expect(vibs.where((v) => v.$2 == -1), isEmpty);
      await alertAt(1250, 'front', angle: 0);
      expect(vibs.last, (1250, -1));
      expect(lines('vib.dwell'), isEmpty);
    });

    test('음성 판정은 그대로 — 직진 판정 순간 회복 안내를 보류한다', () async {
      await alertAt(0, 'left', angle: 40);
      await alertAt(250, 'front', angle: 0);
      expect(lines('say.defer').map((m) => m['text']), contains('방향 맞아요'));
      expect(s.isSevere, isFalse, reason: '화면 단계는 판정 그대로');
    });

    test('hold(stopDirectionVibration)면 유지도 비운다', () async {
      await alertAt(0, 'left', angle: 40);
      await alertAt(250, 'front', angle: 0);
      s.stopDirectionVibration('hold');
      expect(s.levelDwell.cls, isNull);
    });
  });

  // T178(사용자 승인 C안): 서 있는 동안 같은 쪽 끝 확인 문구는 첫 1번만.
  group('T178 서 있을 때 끝 문구 1회', () {
    final base = DateTime(2026, 11, 8, 15, 23, 40);
    DateTime at(int ms) => base.add(Duration(milliseconds: ms));

    void stand(FeedbackService s, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, at(ms));
      }
    }

    void walk(FeedbackService s, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(
            0, 0, ((ms - fromMs) ~/ 66).isEven ? 12.0 : 7.6, at(ms));
      }
    }

    /// 끝에서 이탈(edge 쪽)로 나갔다가 front로 다시 들어온다.
    String? reenter(FeedbackService s, int ms, String side) {
      s.decideEdgeTurnedMessage(side, at(ms - 500),
          atEdge: true, edgeSteerClass: side);
      return s.decideEdgeTurnedMessage('front', at(ms),
          atEdge: true, edgeSteerClass: side);
    }

    List<Map<String, dynamic>> stillEdgeCancels() =>
        EventLog.instance.earlyLines
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .where((m) => m['ev'] == 'say.cancel' && m['why'] == 'still_edge')
            .toList();

    test('서 있는 동안 같은 쪽 재진입은 침묵(say.cancel why=still_edge)', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      stand(s, 0, 30000);
      expect(s.isStillAt(at(30000)), isTrue);
      // T207 ②: 정지 중에는 첫 1번도 말하지 않는다.
      expect(reenter(s, 30000, 'left'), isNull);
      stand(s, 30066, 40000);
      expect(reenter(s, 35000, 'left'), isNull);
      expect(reenter(s, 40000, 'left'), isNull);
      final c = stillEdgeCancels();
      expect(c, hasLength(3));
      expect(c.first['text'], '위치는 왼쪽 끝');
    });

    test('T207: 서 있는 동안 반대쪽 끝으로 바뀌어도 말하지 않는다', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      stand(s, 0, 40000);
      expect(reenter(s, 30000, 'left'), isNull);
      expect(reenter(s, 35000, 'right'), isNull);
      expect(stillEdgeCancels(), hasLength(2));
    });

    test('서 있음이 풀리면 원래대로 다시 말한다', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      stand(s, 0, 30000);
      expect(reenter(s, 30000, 'left'), isNull);
      walk(s, 30066, 34000);
      expect(s.isStillAt(at(34000)), isFalse);
      expect(reenter(s, 34000, 'left'), '위치는 왼쪽 끝');
      // 걷는 중에는 3초 쿨다운만(종전과 같다).
      walk(s, 34066, 38000);
      expect(reenter(s, 38000, 'left'), '위치는 왼쪽 끝');
      expect(stillEdgeCancels(), hasLength(1));
    });

    test('감사 12/06 4번: 끝에서 서 있다가 그대로 걷기 시작하면 끝 문구를 말한다', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      stand(s, 0, 30000);
      expect(reenter(s, 30000, 'left'), isNull);
      walk(s, 30066, 34000);
      expect(s.isStillAt(at(34000)), isFalse);
      // 끝을 벗어나지 않고 front·끝 그대로 — 전에는 "이미 말함"으로 남아 끝내 침묵.
      expect(
          s.decideEdgeTurnedMessage('front', at(34000),
              atEdge: true, edgeSteerClass: 'left'),
          '위치는 왼쪽 끝');
    });

    test('T207: 걷는 중엔 말하고 정지 뒤에는 말하지 않는다', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      walk(s, 0, 2000);
      expect(reenter(s, 2000, 'left'), '위치는 왼쪽 끝');
      stand(s, 2066, 30000);
      expect(s.isStillAt(at(30000)), isTrue);
      expect(reenter(s, 30000, 'left'), isNull);
      stand(s, 30066, 34000);
      expect(reenter(s, 34000, 'left'), isNull);
    });
  });

  // T183(사용자 승인 G4·G3, 2026-11-10): 서 있을 때 '가장자리입니다' 같은 쪽 1번,
  // '방향 맞아요' 생략. 걷는 중은 종전과 같다.
  group('T183 서 있을 때 가장자리·직진 음성', () {
    final base = DateTime(2026, 11, 10, 19, 34, 40);
    DateTime at(int ms) => base.add(Duration(milliseconds: ms));
    const rightEdge = '9시 쪽으로, 가장자리';
    const leftEdge = '3시 쪽으로, 가장자리';
    const leftMild = '2시 쪽으로';
    const rightMild = '10시 쪽으로';
    const straight = '방향 맞아요';

    void stand(FeedbackService s, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, at(ms));
      }
    }

    void walk(FeedbackService s, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(
            0, 0, ((ms - fromMs) ~/ 66).isEven ? 12.0 : 7.6, at(ms));
      }
    }

    List<Map<String, dynamic>> cancels(String why) => EventLog.instance
        .earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'say.cancel' && m['why'] == why)
        .toList();

    /// 11/10 P 19:34:42 G4 모양 한 바퀴(12초): 오른쪽 끝 이탈 → front 1초 →
    /// 왼쪽 이탈 → front 1초. 각 판정의 decideMessage 결과를 돌려준다.
    List<String?> g4Lap(FeedbackService s, int startMs) => [
          s.decideMessage('right', -20, at(startMs), atEdge: true),
          s.decideMessage('front', 0, at(startMs + 2000)),
          s.decideMessage('front', 0, at(startMs + 3000)),
          s.decideMessage('left', 15, at(startMs + 6000)),
          s.decideMessage('front', 0, at(startMs + 8000)),
          s.decideMessage('front', 0, at(startMs + 9000)),
        ].where((m) => m != null).toList();

    setUp(EventLog.instance.clearForTest);

    test('G4: 서 있는 동안 좌우 왕복해도 같은 쪽 가장자리 문구는 1번(why=still_edge_dev)',
        () {
      final s = FeedbackService();
      stand(s, 0, 60000);
      expect(s.isStillAt(at(60000)), isTrue);
      final said = <String?>[];
      for (var lap = 0; lap < 4; lap++) {
        said.addAll(g4Lap(s, 12000 + lap * 12000));
      }
      // T207 ②: 서 있으면 가장자리 문구·일반 이탈 모두 말하지 않는다(11/10 기록은 66초에 4번).
      expect(said, isEmpty);
      expect(cancels('still_all').map((m) => m['text']),
          containsAll([rightEdge, leftMild]));
    });

    test('T207: 서 있는 동안 반대쪽 가장자리로 바뀌어도 말하지 않는다', () {
      final s = FeedbackService();
      stand(s, 0, 30000);
      expect(s.decideMessage('right', -20, at(20000), atEdge: true), isNull);
      expect(s.decideMessage('left', 20, at(22000), atEdge: true), isNull);
      expect(cancels('still_all').map((m) => m['text']), [rightEdge, leftEdge]);
    });

    test('G4: 서 있음이 풀리면 같은 쪽 가장자리 문구를 다시 말한다', () {
      final s = FeedbackService();
      stand(s, 0, 30000);
      expect(g4Lap(s, 12000), isEmpty);
      walk(s, 30066, 34000);
      expect(s.isStillAt(at(34000)), isFalse);
      expect(s.decideMessage('right', -20, at(34000), atEdge: true), rightEdge);
      expect(cancels('still_edge_dev'), isEmpty);
    });

    test('T207: 걷는 중엔 말하고 정지 뒤에는 말하지 않는다(가장자리)', () {
      final s = FeedbackService();
      walk(s, 0, 2000);
      expect(s.decideMessage('right', -20, at(2000), atEdge: true), rightEdge);
      s.decideMessage('left', 15, at(2500));
      stand(s, 2066, 32000);
      expect(s.decideMessage('right', -20, at(30000), atEdge: true), isNull);
      s.decideMessage('left', 15, at(31000));
      expect(s.decideMessage('right', -20, at(32000), atEdge: true), isNull);
    });

    test('G4 걷는 중 회귀 없음: 같은 왕복이면 매번 말한다', () {
      final s = FeedbackService();
      walk(s, 0, 60000);
      expect(s.isStillAt(at(60000)), isFalse);
      final said = <String?>[];
      for (var lap = 0; lap < 4; lap++) {
        said.addAll(g4Lap(s, 12000 + lap * 12000));
      }
      expect(said.where((m) => m == rightEdge), hasLength(4));
      expect(said.where((m) => m == leftMild), hasLength(4));
      expect(cancels('still_edge_dev'), isEmpty);
    });

    test('G3: 서 있으면 직진하세요를 말하지 않는다(why=still_recover), 이탈 음성은 그대로',
        () {
      final s = FeedbackService();
      stand(s, 0, 70000);
      final said = <String?>[];
      var prev = 'front';
      // 11/10 P 19:37:12~19:38:10 모양: 왼쪽 ↔ 오른쪽을 중앙(front)을 거쳐 왕복.
      for (var k = 0; k < 10; k++) {
        final side = k.isEven ? 'left' : 'right';
        final ms = 10000 + k * 6000;
        said.add(s.decideMessage(side, side == 'left' ? 15 : -15, at(ms)));
        said.add(s.decideRecoveryMessage(prev, side, at(ms)));
        prev = side;
        said.add(s.decideMessage('front', 0, at(ms + 3000)));
        said.add(s.decideRecoveryMessage(prev, 'front', at(ms + 3000)));
        prev = 'front';
      }
      expect(said.where((m) => m == straight), isEmpty);
      // T207 ②: 서 있으면 좌우 이탈 음성도 말하지 않는다.
      expect(said.where((m) => m == leftMild || m == rightMild), isEmpty);
      final c = cancels('still_recover');
      expect(c, hasLength(10));
      expect(c.first['text'], straight);
    });

    test('G3: 서 있음이 풀리면 직진하세요를 다시 말한다(쿨다운도 잡히지 않았다)', () {
      final s = FeedbackService();
      stand(s, 0, 20000);
      expect(s.decideRecoveryMessage('left', 'front', at(20000)), isNull);
      walk(s, 20066, 21000);
      expect(s.isStillAt(at(21000)), isFalse);
      expect(s.decideRecoveryMessage('left', 'front', at(21000)), straight,
          reason: '정지 중 취소는 3초 쿨다운을 잡지 않는다');
    });

    test('G3 걷는 중 회귀 없음: 직진하세요와 3초 쿨다운은 종전과 같다', () {
      final s = FeedbackService();
      walk(s, 0, 30000);
      expect(s.decideRecoveryMessage('left', 'front', at(10000)), straight);
      expect(s.decideRecoveryMessage('right', 'front', at(12000)), isNull,
          reason: '3초 쿨다운');
      expect(s.decideRecoveryMessage('right', 'front', at(13000)), straight);
      expect(cancels('still_recover'), isEmpty);
    });

    test('G3: 서 있을 때도 확인 진동·효과음은 그대로 낸다(alert)', () async {
      final sched = _FakeSched(at(0));
      final s = FeedbackService()
        ..clock = (() => sched.now)
        ..chimePlayer = (() async {})
        ..timerFactory = sched.create;
      stand(s, 0, 24000); // 표본이 1초 넘게 끊기면 서 있음이 아니다(staleAfter).
      sched.advanceTo(at(20000));
      await s.alert('left', 0.9, angleDegrees: 15);
      sched.advanceTo(at(23000));
      await s.alert('front', 0.9, angleDegrees: 0);
      sched.advanceTo(at(24000)); // T194 B: front 1초 뒤 확인
      await s.alert('front', 0.9, angleDegrees: 0);
      final alerts = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'alert')
          .toList();
      expect(alerts.last['recover'], isNull);
      expect(alerts.last['vib'], isTrue);
      expect(
          EventLog.instance.earlyLines
              .map((l) => jsonDecode(l) as Map<String, dynamic>)
              .where((m) => m['ev'] == 'chime'),
          isNotEmpty);
      expect(cancels('still_recover'), hasLength(1));
      s.dispose();
    });
  });

  group('T157 A 서 있을 때 진입 미룸', () {
    void stand(FeedbackService s, DateTime base, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, base.add(Duration(milliseconds: ms)));
      }
    }

    void walk(FeedbackService s, DateTime base, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, ((ms - fromMs) ~/ 66).isEven ? 12.0 : 7.6,
            base.add(Duration(milliseconds: ms)));
      }
    }

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    final base = DateTime(2026, 10, 29, 16, 26, 0);
    DateTime at(int ms) => base.add(Duration(milliseconds: ms));
    const entry = '횡단보도 진입.';

    setUp(EventLog.instance.clearForTest);

    test('none→위인데 서 있으면 말하지 않고, 걸음이 시작되면 말한다', () {
      final s = FeedbackService();
      stand(s, base, -3000, 0);
      expect(s.isStillAt(at(0)), isTrue);
      expect(s.decidePhaseMessage('none', 'front', at(0)), isNull);
      expect(lines('say.defer').single,
          allOf(containsPair('text', entry), containsPair('why', 'still')));
      stand(s, base, 66, 1000);
      expect(s.decidePhaseMessage('front', 'left', at(1000)), isNull);
      walk(s, base, 1066, 3500);
      expect(s.isStillAt(at(3500)), isFalse);
      expect(s.decidePhaseMessage('left', 'front', at(3500)), entry);
      expect(lines('say.force').single,
          allOf(containsPair('why', 'walk'), containsPair('wait', 3500)));
      expect(s.decidePhaseMessage('front', 'front', at(3700)), isNull,
          reason: '한 번만');
    });

    test('미룬 진입은 위를 벗어나면 버린다', () {
      final s = FeedbackService();
      stand(s, base, -3000, 0);
      expect(s.decidePhaseMessage('none', 'front', at(0)), isNull);
      stand(s, base, 66, 2000);
      expect(s.decidePhaseMessage('front', 'none', at(2000)), isNull);
      expect(lines('say.cancel').single,
          allOf(containsPair('text', entry), containsPair('why', 'state')));
      walk(s, base, 2066, 4500);
      expect(s.decidePhaseMessage('none', 'none', at(4500)), isNull);
    });

    test('직전 3초 안에 approach가 있었으면 서 있어도 바로 말한다', () {
      final s = FeedbackService();
      stand(s, base, -3000, 0);
      s.decidePhaseMessage('none', 'approach', at(-2500));
      s.decidePhaseMessage('approach', 'none', at(-1000));
      expect(s.decidePhaseMessage('none', 'front', at(0)), entry);
      expect(lines('say.defer'), isEmpty);
    });

    test('approach가 3초보다 전이면 미룬다', () {
      final s = FeedbackService();
      stand(s, base, -5000, 0);
      s.decidePhaseMessage('none', 'approach', at(-3100));
      s.decidePhaseMessage('approach', 'none', at(-2000));
      expect(s.decidePhaseMessage('none', 'front', at(0)), isNull);
    });

    test('걷고 있으면 none→위 진입은 종전대로 바로(T149)', () {
      final s = FeedbackService();
      walk(s, base, -3000, 0);
      expect(s.decidePhaseMessage('none', 'front', at(0)), entry);
    });

    test('발밑 인도 해제: 위에서 걸은 시간이 6초 안 되면 건넜습니다를 말하지 않는다', () {
      final s = FeedbackService();
      // 위 12초 중 앞 2초 걷고 나머지는 서 있음(still은 서고 약 3초 뒤 켜짐 — 1초 창 + 2초
      // 유지 → 정지 약 7초, 걸은 시간 약 5초).
      walk(s, base, -12000, -10000);
      stand(s, base, -9934, 0);
      final still = s.stillTimeBetween(at(-12000), at(0));
      expect(still.inMilliseconds, inInclusiveRange(6500, 7500));
      expect(
          s.noteHoldReleasedByGround(at(0),
              crossed: true, onDuration: const Duration(seconds: 12)),
          isFalse);
      expect(s.lastReleaseWalk!.inSeconds, lessThan(6));
      expect(s.lastReleaseStillRatio, closeTo(7 / 12, 0.05));
      expect(FeedbackService.groundCrossedMinWalk, const Duration(seconds: 6));
      expect(s.decidePhaseMessage('front', 'none', at(0)), isNull);
    });

    test('발밑 인도 해제: 걸은 시간이 6초 이상이면 지금처럼 말한다', () {
      final s = FeedbackService();
      walk(s, base, -9000, 0);
      expect(
          s.noteHoldReleasedByGround(at(0),
              crossed: true, onDuration: const Duration(seconds: 9)),
          isTrue);
      expect(s.lastReleaseWalk, const Duration(seconds: 9));
      expect(s.lastReleaseStillRatio, 0.0);
      expect(s.decidePhaseMessage('front', 'none', at(0)),
          '다 건넜어요.');
    });

    test('발밑 인도 해제: T140 조건(위 6초)이 아니면 걸은 시간과 무관하게 침묵', () {
      final s = FeedbackService();
      walk(s, base, -5000, 0);
      expect(
          s.noteHoldReleasedByGround(at(0),
              crossed: false, onDuration: const Duration(seconds: 5)),
          isFalse);
    });

    test('approach→위는 서 있어도 바로(종전)', () {
      final s = FeedbackService();
      stand(s, base, -3000, 0);
      expect(s.decidePhaseMessage('approach', 'front', at(0)), entry);
    });
  });

  group('T157 B 진입이 대기 중인 앞에 횡단보도를 대신함', () {
    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    test('진입 순간 대기 슬롯의 앞에 횡단보도를 지우고 진입을 넣는다', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('none', 0.9);
      // '건넜습니다' 재생 중, '앞에 횡단보도'가 대기(10/29 16:19:56, 줄 5296).
      s.audioPolicy.markStarted(FeedbackPriority.p1, message: '다 건넜어요.');
      expect(
          s.audioPolicy
              .putPending(FeedbackPriority.p1, '앞에 횡단보도', DateTime.now()),
          isTrue);
      await s.alert('front', 0.9, angleDegrees: 0);
      expect(s.audioPolicy.pendingMessage, '횡단보도 진입.');
      expect(
          lines('say.cancel').single,
          allOf(containsPair('text', '앞에 횡단보도'),
              containsPair('why', 'entry')));
      expect(lines('say').where((m) => m['why'] == 'slot_full'), isEmpty);
      await s.dispose();
    });

    test('대기 중인 것이 다른 안내면 지우지 않는다(종전대로)', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('none', 0.9);
      s.audioPolicy.markStarted(FeedbackPriority.p1, message: '앞에 횡단보도');
      // T187: 대기 중인 '건넜습니다'는 이제 진입이 지운다 — 이 테스트는 그와 무관한
      // 다른 안내(멈춤 블록)로 'T157 B는 앞에 횡단보도만 지운다'를 확인한다.
      s.audioPolicy
          .putPending(FeedbackPriority.p1, '멈춤 블록', DateTime.now());
      await s.alert('front', 0.9, angleDegrees: 0);
      expect(s.audioPolicy.pendingMessage, '멈춤 블록');
      expect(lines('say.cancel'), isEmpty);
      await s.dispose();
    });
  });

  group('T187 대기 중인 건넜습니다를 새 횡단이 지움', () {
    const crossed = '다 건넜어요.';
    const approach = '앞에 횡단보도';
    const entry = '횡단보도 진입.';

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    /// 방금 P0(예: '차도 주의')가 끝났다 — 최소 간격(1.5초) 안이라 P1은 gap_p1로 대기.
    void p0JustEnded(FeedbackService s) {
      final now = DateTime.now();
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: '차도 주의');
      s.audioPolicy.markFinished(FeedbackPriority.p0,
          now.subtract(const Duration(seconds: 1)), now);
    }

    // 최소 간격 1.5초 + 여유 뒤 대기 슬롯이 꺼내진다(실제 타이머).
    Future<void> waitDrain() =>
        Future<void>.delayed(const Duration(milliseconds: 1800));

    test('11/11 17:54 순서: 건넜습니다 대기 -> approach -> 진입이면 진입을 말하고 건넜습니다는 버린다',
        () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      // 실패해도 대기 타이머가 다음 테스트 기록에 섞이지 않게 정리한다.
      addTearDown(s.dispose);
      await s.alert('front', 0.9, angleDegrees: 0);
      p0JustEnded(s);
      // 위 -> crossed: '건넜습니다'가 최소 간격 때문에 대기(17:54:50.27 gap_p1).
      await s.alert('crossed', 0.9);
      expect(s.audioPolicy.pendingMessage, crossed);
      expect(
          lines('say').last,
          allOf(containsPair('text', crossed), containsPair('act', 'queue'),
              containsPair('why', 'gap_p1')));
      await s.alert('none', 0.9);
      // 그사이 다시 P0가 재생·종료(17:54:51.37 '차도 주의') — 아직 대기 중.
      p0JustEnded(s);
      expect(s.audioPolicy.pendingMessage, crossed);
      // none -> approach (17:54:53.06): 종전에는 slot_full로 버려졌다.
      await s.alert('approach', 0.9);
      expect(
          lines('say.cancel').single,
          allOf(containsPair('text', crossed),
              containsPair('why', 'stale_crossed')));
      expect(s.audioPolicy.pendingMessage, approach);
      // approach -> front (17:54:53.51): 진입이 앞에 횡단보도를 대신한다(T157 B).
      // T245: 진입은 최소 간격을 기다리지 않고 바로 말한다.
      await s.alert('front', 0.9, angleDegrees: 0);
      expect(s.audioPolicy.pendingMessage, isNull);
      expect(
          lines('say').last,
          allOf(containsPair('text', entry), containsPair('act', 'speakNow'),
              containsPair('why', 'after_p0')));
      expect(lines('say').where((m) => m['why'] == 'slot_full'), isEmpty);

      await waitDrain();
      final spoken = lines('say')
          .where((m) => m['act'] == 'speakNow')
          .map((m) => m['text'])
          .toList();
      expect(spoken, contains(entry));
      expect(spoken, isNot(contains(crossed)));
    });

    test('approach만 와도 대기 중인 건넜습니다를 버리고 앞에 횡단보도를 넣는다', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      // 실패해도 대기 타이머가 다음 테스트 기록에 섞이지 않게 정리한다.
      addTearDown(s.dispose);
      await s.alert('none', 0.9);
      // P0 재생 중이라 P1은 대기(wait_p0).
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: '차도 주의');
      s.audioPolicy.putPending(FeedbackPriority.p1, crossed, DateTime.now());
      await s.alert('approach', 0.9);
      expect(s.audioPolicy.pendingMessage, approach);
      expect(lines('say.cancel').single, containsPair('why', 'stale_crossed'));
      expect(lines('say').where((m) => m['why'] == 'slot_full'), isEmpty);
    });

    test('정상 건넘(새 횡단 없음): 대기한 건넜습니다는 종전대로 말한다', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      // 실패해도 대기 타이머가 다음 테스트 기록에 섞이지 않게 정리한다.
      addTearDown(s.dispose);
      await s.alert('front', 0.9, angleDegrees: 0);
      p0JustEnded(s);
      await s.alert('crossed', 0.9);
      expect(s.audioPolicy.pendingMessage, crossed);
      await s.alert('crossed', 0.9);
      await s.alert('none', 0.9);
      expect(s.audioPolicy.pendingMessage, crossed);
      await waitDrain();
      expect(lines('say.cancel'), isEmpty);
      expect(
          lines('say').where(
              (m) => m['text'] == crossed && m['act'] == 'speakNow'),
          hasLength(1));
    });

    test('재생 중인 건넜습니다는 끊지 않는다(대기 슬롯만 본다)', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      // 실패해도 대기 타이머가 다음 테스트 기록에 섞이지 않게 정리한다.
      addTearDown(s.dispose);
      await s.alert('none', 0.9);
      s.audioPolicy.markStarted(FeedbackPriority.p1, message: crossed);
      await s.alert('approach', 0.9);
      expect(s.audioPolicy.activeMessage, crossed);
      expect(lines('say.cancel'), isEmpty);
      expect(s.audioPolicy.pendingMessage, approach);
    });
  });

  group('T237 건넌 직후 꺾기 안내를 건넜습니다와 합침', () {
    const crossed = '다 건넜어요.';
    const turn = '경로는 9시 방향';

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    test('12/22 시뮬 M1: P0 재생 중 건넜습니다 대기 -> 꺾기 안내는 버리지 않고 합쳐 대기', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      addTearDown(s.dispose);
      await s.alert('none', 0.9);
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: '10시 쪽으로');
      s.audioPolicy.putPending(FeedbackPriority.p1, crossed, DateTime.now());
      await s.announceRoute(turn);
      expect(s.audioPolicy.pendingMessage, '$crossed $turn');
      expect(lines('say.cancel').single,
          allOf(containsPair('text', crossed), containsPair('why', 'merged')));
      expect(lines('say').where((m) => m['why'] == 'slot_full'), isEmpty);
    });

    test('대기 중인 것이 건넜습니다가 아니면 종전대로(합치지 않음)', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      addTearDown(s.dispose);
      await s.alert('none', 0.9);
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: '10시 쪽으로');
      s.audioPolicy.putPending(FeedbackPriority.p1, '앞에 횡단보도', DateTime.now());
      await s.announceRoute(turn);
      expect(s.audioPolicy.pendingMessage, '앞에 횡단보도');
      expect(lines('say.cancel'), isEmpty);
    });

    testWidgets('예산이 가득해도 합친 문장은 버리지 않는다(건넜습니다까지 잃지 않게)',
        (tester) async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      final now = DateTime.now();
      s.audioPolicy.markStarted(FeedbackPriority.p1);
      s.audioPolicy.markFinished(FeedbackPriority.p1,
          now.subtract(const Duration(seconds: 25)),
          now.subtract(const Duration(seconds: 2)));
      s.audioPolicy.putPending(FeedbackPriority.p1, crossed, now);
      await s.announceRoute(turn);
      final merged = lines('say').singleWhere((m) => m['text'] == '$crossed $turn');
      expect(merged['why'], isNot('budget'));
      expect(merged['act'], isNot('drop'));
      await _disposeIn(tester, s);
    });
  });

  group('T241 꺾기 안내 전달', () {
    const turn = '경로는 9시 방향';
    const channel = MethodChannel('flutter_tts');
    final spoken = <String>[];
    var fail = 0;

    void mockTts() {
      spoken.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'speak') {
          final a = c.arguments;
          spoken.add(a is Map ? a['text'] as String : a as String);
          if (fail > 0) {
            fail--;
            throw PlatformException(code: 'tts');
          }
        }
        return 1;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
    }

    // 60초 창에 25초를 써 예산이 찬 상태(최소 간격은 지남).
    void fillBudget(FeedbackService s) {
      final now = DateTime.now();
      s.audioPolicy.markStarted(FeedbackPriority.p1);
      s.audioPolicy.markFinished(
          FeedbackPriority.p1,
          now.subtract(const Duration(seconds: 27)),
          now.subtract(const Duration(seconds: 2)));
    }

    test('예산이 가득해도 말하고, 말한 뒤에만 끝났다고 알린다', () async {
      mockTts();
      final s = FeedbackService();
      addTearDown(s.dispose);
      fillBudget(s);
      final done = <bool>[];
      s.announceTurn(turn, () => turn, ({required again}) => done.add(again));
      expect(done, isEmpty);
      await pumpEventQueue();
      expect(spoken, [turn]);
      expect(done, [false]);
    });

    test('대기 중인 건넜습니다를 밀지도 합치지도 않고, 비면 그때 문장을 다시 받는다', () async {
      mockTts();
      final s = FeedbackService();
      addTearDown(s.dispose);
      s.audioPolicy.putPending(
          FeedbackPriority.p1, '다 건넜어요.', DateTime.now());
      s.announceTurn(turn, () => '경로는 10시 방향', ({required again}) {});
      expect(s.audioPolicy.pendingMessage, '다 건넜어요.');
      s.audioPolicy.clearPending();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(spoken, ['경로는 10시 방향']);
    });

    test('T269: 되풀이되는 차도는 길 안내를 끊지 않고 진동만, 처음 차도는 끊는다', () async {
      final heard = <String>[];
      Completer<int>? talking;
      void finish() {
        if (!(talking?.isCompleted ?? true)) talking!.complete(1);
      }

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'stop') finish();
        if (c.method != 'speak') return 1;
        final a = c.arguments;
        heard.add(a is Map ? a['text'] as String : a as String);
        return (talking = Completer<int>()).future;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      addTearDown(s.dispose);
      List<Object?> ev(String name, String key) => EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == name)
          .map((m) => m[key])
          .toList();
      final done = <bool>[];
      s.announceTurn(turn, () => turn, ({required again}) => done.add(again),
          retries: 5);
      await pumpEventQueue();
      expect(heard, [turn]);
      await s.sayRoad('차도 주의', 80); // 처음: 끊는다
      await pumpEventQueue();
      expect(heard, [turn, '차도 주의']);
      finish();
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      expect(heard, [turn, '차도 주의', turn], reason: '끊긴 안내를 다시');
      await s.sayRoad('차도 주의', 80); // 되풀이: 진동만
      await pumpEventQueue();
      expect(heard, hasLength(3));
      expect(done, isEmpty);
      expect(ev('say.cancel', 'why'), ['road_repeat']);
      expect(ev('vib', 'kind').where((k) => k == 'road'), hasLength(2));
      finish();
      await pumpEventQueue();
      expect(done, [false]);
      await s.sayRoad('차도 주의', 80); // 길 안내 중이 아니면 되풀이도 말한다
      await pumpEventQueue();
      expect(heard, hasLength(4));
      finish();
      await pumpEventQueue();
    });

    test('더는 맞지 않으면(null) 말하지 않는다', () async {
      mockTts();
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      addTearDown(s.dispose);
      s.announceTurn(turn, () => null, ({required again}) {});
      await pumpEventQueue();
      expect(spoken, isEmpty);
      expect(EventLog.instance.earlyLines.join(), contains('turn_stale'));
    });

    test('말하지 못하면 한 번만 더 말하고 끝낸다', () async {
      mockTts();
      fail = 5;
      addTearDown(() => fail = 0);
      final s = FeedbackService();
      addTearDown(s.dispose);
      final done = <bool>[];
      s.announceTurn(turn, () => turn, ({required again}) => done.add(again));
      await Future<void>.delayed(const Duration(seconds: 4));
      expect(spoken, [turn, turn]);
      expect(done, [false]);
    });

    test('설정에 들어가면 기다리던 안내를 버리고 다시 정하게 한다', () async {
      mockTts();
      final s = FeedbackService();
      addTearDown(s.dispose);
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: 'x');
      final done = <bool>[];
      s.announceTurn(turn, () => turn, ({required again}) => done.add(again));
      await s.pauseGuidance();
      expect(done, [true]);
      expect(spoken, isEmpty);
    });
  });

  group('T256 바닥 신호등 색 안내', () {
    const channel = MethodChannel('flutter_tts');
    final spoken = <String>[];
    Completer<int>? talking;

    /// speak는 [finish]나 다음 stop까지 끝나지 않는다(실제 플러그인과 같게).
    void finish() {
      final t = talking;
      talking = null;
      if (t != null && !t.isCompleted) t.complete(1);
    }

    FeedbackService service() {
      spoken.clear();
      talking = null;
      EventLog.instance.clearForTest();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'stop') finish();
        if (c.method == 'speak') {
          final a = c.arguments;
          spoken.add(a is Map ? a['text'] as String : a as String);
          return (talking = Completer<int>()).future;
        }
        return 1;
      });
      final s = FeedbackService();
      addTearDown(s.dispose);
      return s;
    }

    tearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
    String logs() => EventLog.instance.earlyLines.join();

    test('초록 대기 중 빨강이 되면 초록을 말하지 않고 빨강만 말한다', () async {
      final s = service();
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: 'x');
      var now = 'G';
      var dropped = 0;
      s.announceSignal(
          red: false,
          text: () => now == 'G' ? '초록불' : null,
          dropped: () => dropped++);
      now = 'R';
      s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
      expect(spoken, isEmpty);
      final t = DateTime.now();
      s.audioPolicy.markFinished(FeedbackPriority.p0, t,
          t.subtract(const Duration(seconds: 2)));
      await wait(400);
      expect(spoken, ['빨간불']);
      expect(dropped, 0);
    });

    test('T261: 신호 색이 앞에 횡단보도·경로 맞아요보다 먼저, 다 건넜어요 뒤', () async {
      for (final (pending, order) in [
        ('앞에 횡단보도', ['초록불', '앞에 횡단보도']),
        ('경로 맞아요', ['초록불', '경로 맞아요']),
        ('다 건넜어요.', ['다 건넜어요.', '초록불']),
      ]) {
        final s = service();
        unawaited(s.announceRoute('20미터 앞 왼쪽'));
        await pumpEventQueue();
        unawaited(s.announceRoute(pending));
        s.announceSignal(red: false, text: () => '초록불', dropped: () {});
        s.announceTurn('경로는 왼쪽', () => '경로는 왼쪽', ({required again}) {});
        for (var i = 0; i < 3; i++) {
          finish();
          await wait(2300);
        }
        expect(spoken, ['20미터 앞 왼쪽', ...order, '경로는 왼쪽'], reason: pending);
        finish();
        await pumpEventQueue();
      }
    });

    test('차례가 왔는데 색이 달라졌으면(확정 전이라도) 버리고 알린다', () async {
      final s = service();
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: 'x');
      String? text = '초록불';
      var dropped = 0;
      s.announceSignal(red: false, text: () => text, dropped: () => dropped++);
      text = null;
      final t = DateTime.now();
      s.audioPolicy.markFinished(FeedbackPriority.p0, t,
          t.subtract(const Duration(seconds: 2)));
      await wait(400);
      expect(spoken, isEmpty);
      expect(dropped, 1);
      expect(logs(), contains('sig_stale'));
    });

    test('초록을 말하는 중 빨강이 확정되면 끊고 빨강 — 초록은 다시 말하지 않는다', () async {
      final s = service();
      s.announceSignal(red: false, text: () => '초록불로 바뀜', dropped: () {});
      await pumpEventQueue();
      expect(spoken, ['초록불로 바뀜']);
      s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
      await pumpEventQueue();
      expect(spoken, ['초록불로 바뀜', '빨간불']);
      finish();
      await wait(2000);
      expect(spoken, ['초록불로 바뀜', '빨간불']);
    });

    test('초록이 막 끝났으면 빨강은 최소 간격을 기다리지 않는다', () async {
      final s = service();
      s.announceSignal(red: false, text: () => '초록불', dropped: () {});
      await pumpEventQueue();
      finish();
      await pumpEventQueue();
      s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
      await pumpEventQueue();
      expect(spoken, ['초록불', '빨간불']);
    });

    test('초록 뒤 빨강도 차량·이탈 경고(P0)와 다른 안내(P1)는 끊지 않는다', () async {
      for (final p in [FeedbackPriority.p0, FeedbackPriority.p1]) {
        final s = service();
        s.announceSignal(red: false, text: () => '초록불', dropped: () {});
        await pumpEventQueue();
        finish();
        await pumpEventQueue();
        s.audioPolicy.markStarted(p, message: '횡단보도 진입.');
        s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
        await wait(300);
        expect(spoken, ['초록불'], reason: p.name);
      }
    });

    test('경고에 끊긴 빨강은 경고 뒤 한 번 더 말한다', () async {
      final s = service();
      s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
      await pumpEventQueue();
      unawaited(s.vehicleAlert(VehicleKind.car, 3));
      await pumpEventQueue();
      expect(spoken, hasLength(2));
      expect(spoken.last, contains('3시'));
      finish();
      await wait(2000);
      expect(spoken, hasLength(3));
      expect(spoken.last, '빨간불');
    });

    test('횡단이 시작되거나 설정에 들어가면 기다리던 색을 버린다', () async {
      for (final stop in <void Function(FeedbackService)>[
        (s) => s.cancelSignal('state'),
        (s) => s.pauseGuidance(),
      ]) {
        final s = service();
        s.audioPolicy.markStarted(FeedbackPriority.p0, message: 'x');
        s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
        stop(s);
        final t = DateTime.now();
        s.audioPolicy.markFinished(FeedbackPriority.p0, t,
            t.subtract(const Duration(seconds: 2)));
        await wait(400);
        expect(spoken, isEmpty);
        expect(logs(), contains('say.cancel'));
      }
    });

    test('대기 슬롯을 차지하지 않는다 — 진입 안내가 밀리지 않게', () {
      final s = service();
      s.audioPolicy.markStarted(FeedbackPriority.p0, message: 'x');
      s.announceSignal(red: true, text: () => '빨간불', dropped: () {});
      expect(s.audioPolicy.pendingMessage, isNull);
    });
  });

  group('반복 진동 타이머 (T142)', () {
    final t0 = DateTime(2026, 10, 27, 12, 0, 0);

    late _FakeSched sched;
    late FeedbackService s;
    // 진동이 난 시각(ms, t0 기준)과 방향.
    late List<(int, String)> vibs;
    DateTime? lastSeen;

    void record() {
      final at = s.vibrationPolicy.lastVibratedAt;
      if (at != null && at != lastSeen) {
        lastSeen = at;
        vibs.add((at.difference(t0).inMilliseconds,
            s.vibrationPolicy.lastClass ?? '?'));
      }
    }

    setUp(() {
      EventLog.instance.clearForTest();
      sched = _FakeSched(t0);
      s = FeedbackService()
        ..clock = (() => sched.now)
        ..timerFactory = (d, cb) => sched.create(d, () {
              cb();
              record();
            });
      vibs = [];
      lastSeen = null;
    });

    tearDown(() async => s.dispose());

    /// [ms] 시각까지 타이머를 돌리고 그 시각에 경고를 부른다.
    Future<void> alertAt(int ms, String cls,
        {double? angle, bool atEdge = false}) async {
      sched.advanceTo(t0.add(Duration(milliseconds: ms)));
      await s.alert(cls, 0.9, angleDegrees: angle, atEdge: atEdge);
      record();
    }

    void runTo(int ms) => sched.advanceTo(t0.add(Duration(milliseconds: ms)));

    /// 경고 호출을 [step]ms마다 [fromMs]~[toMs] 동안 같은 상태로 부른다.
    Future<void> alertsEvery(int step, int fromMs, int toMs, String cls,
        {double? angle, bool atEdge = false}) async {
      for (var ms = fromMs; ms <= toMs; ms += step) {
        await alertAt(ms, cls, angle: angle, atEdge: atEdge);
      }
    }

    List<int> times() => vibs.map((v) => v.$1).toList();

    List<Map<String, dynamic>> stops() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'vib.stop')
        .toList();

    test('경고 호출이 272ms마다여도 보통 단계는 정확히 600ms마다 울린다', () async {
      await alertsEvery(272, 0, 2448, 'left', angle: mild);
      expect(times(), [0, 600, 1200, 1800, 2400]);
    });

    test('T160: 28.9는 보통(600ms), 큰 이탈(2)은 300ms마다 — 중간 없음', () async {
      await alertsEvery(272, 0, 1088, 'right', angle: -28.9);
      expect(times(), [0, 600]);
      s.stopDirectionVibration('test');
      vibs.clear();
      await s.alert('front', 0.9); // 이탈 상태를 비운다
      vibs.clear();
      await alertsEvery(272, 2000, 2816, 'left', angle: 35, atEdge: true);
      expect(times(), [2000, 2300, 2600]);
    });

    test('방향이 바뀌면 바로 새 방향으로 울리고, 앞 방향 타이머는 다시 울리지 않는다',
        () async {
      await alertAt(0, 'left', angle: mild);
      await alertAt(400, 'right', angle: -mild);
      runTo(3000);
      expect(vibs.first, (0, 'left'));
      expect(vibs.skip(1).every((v) => v.$2 == 'right'), isTrue,
          reason: '바뀐 뒤 왼쪽 진동이 나가면 안 된다');
      expect(times().take(3), [0, 400, 1000]);
    });

    for (final to in ['front', 'crossed', 'none', 'approach']) {
      test('$to로 바뀌면 바로 멈춘다(vib.stop why=state)', () async {
        await alertsEvery(272, 0, 544, 'left', angle: mild);
        await alertAt(700, to);
        final before = vibs.where((v) => v.$2 == 'left').length;
        runTo(5000);
        expect(vibs.where((v) => v.$2 == 'left').length, before);
        expect(times().where((t) => t > 700), isEmpty,
            reason: '$to 뒤 방향 진동 없음(front 복귀 확인 진동은 700에 1번)');
        expect(stops().single, containsPair('why', 'state'));
        expect(stops().single['to'], to);
      });
    }

    for (final why in ['hold', 'pause', 'dispose']) {
      test('$why: stopDirectionVibration이면 바로 멈춘다', () async {
        await alertsEvery(272, 0, 544, 'left', angle: mild);
        s.stopDirectionVibration(why);
        runTo(5000);
        expect(times(), [0], reason: '600ms 예정 진동도 나가지 않는다');
        expect(stops().single, containsPair('why', why));
      });
    }

    test('dispose()도 타이머를 멈춘다', () async {
      final d = FeedbackService()
        ..clock = (() => sched.now)
        ..timerFactory = sched.create;
      await d.alert('left', 0.9, angleDegrees: mild);
      expect(d.directionTimer.active, isTrue);
      await d.dispose();
      expect(d.directionTimer.active, isFalse);
    });

    // T143: '이미 틀었음'(front + 끝)도 타이머가 중앙 쪽 방향·보통 단계로 울린다.
    Future<void> turnedAt(int ms, String steer) async {
      sched.advanceTo(t0.add(Duration(milliseconds: ms)));
      await s.alert('front', 0.9,
          angleDegrees: 0, atEdge: true, edgeSteerClass: steer);
      record();
    }

    test('T143: 이미 틀었음은 타이머로 정확히 600ms마다 중앙 쪽(left)으로 울린다',
        () async {
      // 왼쪽 끝 유도(가장자리) 0ms → 100ms부터 이미 틀었음, 경고 호출 272ms마다.
      await s.alert('left', 0.9,
          angleDegrees: 40, atEdge: true, edgeSteerClass: 'left');
      record();
      for (var ms = 100; ms <= 3000; ms += 272) {
        await turnedAt(ms, 'left');
      }
      runTo(3000);
      // T157 P1: 끝 유도의 단계 2(c 40, T162)는 700ms 유지 — 0·300·600·900에 큰 박자,
      // 916 호출에서 보통(0)으로 바로 내려간 뒤 마지막 진동(900) + 600마다.
      expect(times(), [0, 300, 600, 900, 1500, 2100, 2700]);
      expect(vibs.every((v) => v.$2 == 'left'), isTrue,
          reason: '반대 방향(right)·회복(front) 진동이 나가면 안 된다');
      expect(stops(), isEmpty, reason: '이미 틀었음 동안 타이머가 멈추면 안 된다');
      expect(s.directionTimer.active, isTrue);
      expect(s.directionTimer.cls, 'left');
      expect(s.directionTimer.level, 0);
      final timerVibs = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'vib' && m['src'] == 'timer')
          .toList();
      expect(timerVibs, isNotEmpty);
      // T157 P1: 처음 700ms(300·600·900)는 단계 2 유지, 그 뒤는 보통(0).
      expect(timerVibs.map((m) => m['lvl']), [2, 2, 2, 0, 0, 0]);
      expect(timerVibs.every((m) => m['kind'] == 'left'), isTrue);
    });

    test('T143: 오른쪽 끝에서 이미 틀었음이면 right로 600ms마다', () async {
      for (var ms = 0; ms <= 1500; ms += 272) {
        await turnedAt(ms, 'right');
      }
      runTo(1800);
      expect(times(), [0, 600, 1200, 1800]);
      expect(vibs.every((v) => v.$2 == 'right'), isTrue);
    });

    test('T143: 이미 틀었음에서 일반 직진(끝 아님)이 되면 타이머가 멈춘다', () async {
      for (var ms = 0; ms <= 816; ms += 272) {
        await turnedAt(ms, 'left');
      }
      await alertAt(900, 'front');
      await alertAt(1900, 'front'); // T194 B: 복귀 확인은 front 1초 뒤
      runTo(5000);
      expect(times().where((t) => t > 900), [1900], reason: '복귀 확인 1번뿐');
      expect(stops().first, containsPair('why', 'state'));
      expect(s.vibrationPolicy.lastClass, 'front');
    });

    test('T143: 이미 틀었음 경고 호출이 끊기면 stale로 멈춘다', () async {
      await turnedAt(0, 'left');
      runTo(5000);
      expect(times(), [0, 600]);
      expect(stops().single, containsPair('why', 'stale'));
    });

    test('멈춘 뒤 같은 방향 경고가 다시 오면 다시 돈다', () async {
      await alertAt(0, 'left', angle: mild);
      s.stopDirectionVibration('hold');
      await alertsEvery(272, 1000, 2088, 'left', angle: mild);
      expect(times(), [0, 1000, 1600]);
    });

    test('단계가 오르면 바로 다시 맞춘다 — 보통→큰 이탈, 이미 300ms 지났으면 바로',
        () async {
      await alertAt(0, 'left', angle: mild);
      await alertAt(350, 'left', angle: 35, atEdge: true);
      await alertsEvery(272, 622, 1166, 'left', angle: 35, atEdge: true);
      expect(times(), [0, 350, 650, 950]);
    });

    test('T160: 단계가 내려가면 큰 이탈을 700ms 낸 뒤 보통으로 바로', () async {
      await alertsEvery(272, 0, 544, 'left', angle: 35, atEdge: true);
      expect(times(), [0, 300]);
      // 650ms에 보통 판정 — T157 이전에는 바로 600ms 간격(1200)이었다. 큰 이탈 박자를
      // 700ms까지 내고(600·900), 922 호출에서 보통(600ms)으로 바로 → 1500.
      await alertsEvery(272, 650, 1738, 'left', angle: mild);
      expect(times(), [0, 300, 600, 900, 1500]);
    });

    test('경고 호출이 1초 넘게 없으면(판정 멈춤) 울리지 않고 멈춘다(why=stale)', () async {
      await alertAt(0, 'left', angle: mild);
      runTo(5000);
      expect(times(), [0, 600], reason: '600은 마지막 호출 뒤 1초 안');
      expect(stops().single, containsPair('why', 'stale'));
    });

    test('타이머로 울린 vib 줄에만 src=timer', () async {
      await alertAt(0, 'left', angle: mild);
      await alertAt(272, 'left', angle: mild);
      await alertAt(544, 'left', angle: mild);
      runTo(600);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final vib = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'vib')
          .toList();
      expect(vib.map((m) => m['src']), [null, 'timer']);
      expect(vib.last['lvl'], 0);
      expect(vib.last['gap'], 600);
    });
  });

  // T167 A: 이탈 상태에서 평활각 a가 이미 중앙 쪽이면 진동을 쉰다(vib.skip).
  group('T167 A 이미 중앙 쪽으로 돌았으면 진동 쉬기', () {
    final t0 = DateTime(2026, 11, 6, 13);
    late _FakeSched sched;
    late FeedbackService s;
    setUp(() {
      EventLog.instance.clearForTest();
      sched = _FakeSched(t0);
      s = FeedbackService()
        ..clock = (() => sched.now)
        ..timerFactory = sched.create;
    });
    tearDown(() async => s.dispose());

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();
    Future<void> at(int ms, String cls,
        {double? c, double? a, bool atEdge = false, String? steer}) async {
      sched.advanceTo(t0.add(Duration(milliseconds: ms)));
      await s.alert(cls, 0.9,
          angleDegrees: c,
          smoothedAngleDegrees: a,
          atEdge: atEdge,
          edgeSteerClass: steer);
    }

    test('T174: 끝 규칙을 껐으면 alert 줄에 edgeOff, 아니면 없음', () async {
      await s.alert('front', 0.9, angleDegrees: 3, edgeOff: 'entry');
      sched.advanceTo(t0.add(const Duration(seconds: 1)));
      await s.alert('left', 0.9, angleDegrees: 15, edgeOff: 'state');
      sched.advanceTo(t0.add(const Duration(seconds: 2)));
      await s.alert('left', 0.9, angleDegrees: 15);
      final a = lines('alert');
      expect(a[0]['edgeOff'], 'entry');
      expect(a[0]['edge'], isFalse);
      expect(a[1]['edgeOff'], 'state');
      expect(a[2].containsKey('edgeOff'), isFalse);
    });

    test('판정표: left a <= 0, right a >= 0이면 true, a 없으면 false', () {
      expect(FeedbackService.isTurnedToCentre('left', -1), isTrue);
      expect(FeedbackService.isTurnedToCentre('left', 0), isTrue);
      expect(FeedbackService.isTurnedToCentre('left', 12), isFalse);
      expect(FeedbackService.isTurnedToCentre('right', 1), isTrue);
      expect(FeedbackService.isTurnedToCentre('right', -12), isFalse);
      expect(FeedbackService.isTurnedToCentre('left', null), isFalse);
      expect(FeedbackService.isTurnedToCentre('front', -5), isFalse);
    });

    test('left 상태, a −1 → 진동 없음(vib.skip), 음성은 그대로', () async {
      // 끝 보정으로 c 19(왼쪽 끝 이탈 상태), 평활각은 이미 중앙 쪽.
      await at(0, 'left', c: 19, a: -1);
      expect(lines('vib'), isEmpty);
      final skip = lines('vib.skip').single;
      expect(skip['kind'], 'left');
      expect(skip['a'], -1);
      expect(skip['why'], 'turned');
      final alert = lines('alert').single;
      expect(alert['vib'], isFalse);
      expect(alert['vibSkip'], 'turned');
      expect(alert['msg'], isNotNull, reason: '음성은 그대로');
    });

    test('left 상태, a +12 → 진동', () async {
      await at(0, 'left', c: 12, a: 12);
      expect(lines('vib').single['kind'], 'left');
      expect(lines('vib.skip'), isEmpty);
    });

    test('right 상태: a +1 → 쉼, a −12 → 진동', () async {
      await at(0, 'right', c: -19, a: 1);
      expect(lines('vib'), isEmpty);
      expect(lines('vib.skip').single['kind'], 'right');
      final s2 = FeedbackService()..clock = (() => sched.now);
      EventLog.instance.clearForTest();
      await s2.alert('right', 0.9, angleDegrees: -12, smoothedAngleDegrees: -12);
      expect(lines('vib').single['kind'], 'right');
      await s2.dispose();
    });

    test('a 없음 → 지금처럼 진동', () async {
      await at(0, 'left', c: 20);
      expect(lines('vib').single['kind'], 'left');
    });

    test('반복 타이머도 a가 중앙 쪽이면 쉬고(src=timer), 다시 바깥쪽이면 낸다', () async {
      await at(0, 'left', c: 12, a: 12); // 진동(0ms)
      await at(272, 'left', c: 12, a: -1);
      await at(544, 'left', c: 12, a: -1);
      sched.advanceTo(t0.add(const Duration(milliseconds: 650)));
      await Future<void>.delayed(Duration.zero);
      expect(lines('vib'), hasLength(1));
      expect(lines('vib.skip').single['src'], 'timer');
      await at(816, 'left', c: 12, a: 12);
      await at(1088, 'left', c: 12, a: 12);
      sched.advanceTo(t0.add(const Duration(milliseconds: 1250)));
      await Future<void>.delayed(Duration.zero);
      final vib = lines('vib');
      expect(vib, hasLength(2));
      expect(vib.last['src'], 'timer');
    });

    test('끝 "이미 틀었음"(front + 끝) 진동은 대상이 아니다 — a가 중앙 쪽이어도 낸다',
        () async {
      // 왼쪽 끝에서 이탈 → 중앙 쪽으로 돌아 front + 끝.
      await at(0, 'left', c: 25, a: 5, atEdge: true, steer: 'left');
      await at(700, 'front', c: 0, a: -20, atEdge: true, steer: 'left');
      final skips = lines('vib.skip');
      expect(skips, isEmpty);
      expect(lines('alert').last['vibAs'], 'left');
    });
  });

  // T194 A: 정지 중 같은 쪽 좌우 진동은 첫 1번만(vib.skip why=still).
  // T194 B(사용자 승인 2026-11-23): 좌/우 → front는 front가 1.0초 이어져야 복귀.
  group('T194 B 빠른 회전 거짓 직진 막기', () {
    final t0 = DateTime(2026, 11, 22, 19);
    late _FakeSched sched;
    late FeedbackService s;
    late int played;
    setUp(() {
      EventLog.instance.clearForTest();
      sched = _FakeSched(t0);
      played = 0;
      s = FeedbackService()
        ..clock = (() => sched.now)
        ..timerFactory = sched.create
        ..chimePlayer = () async => played++;
    });
    tearDown(() async {
      s.isSpeaking.value = false;
      await s.dispose();
    });

    Future<void> alertAt(int ms, String cls, {double? angle}) async {
      sched.advanceTo(t0.add(Duration(milliseconds: ms)));
      await s.alert(cls, 0.9, angleDegrees: angle);
      await Future<void>.delayed(Duration.zero);
    }

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    test('(a) 좌 → front 0.4초 → 우: 복귀 진동·딩·직진하세요 없음, 이탈 유지', () async {
      await alertAt(0, 'left', angle: 15);
      for (var ms = 200; ms <= 600; ms += 200) {
        await alertAt(ms, 'front', angle: 0);
      }
      await alertAt(700, 'right', angle: -15);
      expect(lines('vib').where((m) => m['kind'] == 'recover'), isEmpty);
      expect(played, 0);
      expect(lines('chime'), isEmpty);
      expect(lines('say').where((m) => m['text'] == '방향 맞아요'), isEmpty);
      expect(lines('alert').where((m) => m['vibHold'] == 'front'), hasLength(3));
      // 반대쪽 이탈은 바로 진동(방향이 바뀜).
      expect(lines('vib').last['kind'], 'right');
      expect(s.vibrationPolicy.lastClass, 'right');
    });

    test('(a) 같은 쪽으로 돌아와도 복귀 없음 — 이탈 묶음 유지(재경고 음성 없음)', () async {
      await alertAt(0, 'left', angle: 15);
      await alertAt(300, 'front', angle: 0);
      await alertAt(700, 'left', angle: 15);
      expect(lines('vib').where((m) => m['kind'] == 'recover'), isEmpty);
      expect(lines('alert').last['msg'], isNull, reason: '같은 이탈');
    });

    test('(b) front 1.0초 이상이면 복귀 진동·딩 1번(그 전엔 없음)', () async {
      await alertAt(0, 'left', angle: 15);
      s.isSpeaking.value = false;
      for (var ms = 200; ms <= 1000; ms += 200) {
        await alertAt(ms, 'front', angle: 0);
      }
      expect(lines('vib').where((m) => m['kind'] == 'recover'), isEmpty,
          reason: 'front 0.8초');
      await alertAt(1200, 'front', angle: 0); // front 1.0초
      await alertAt(1400, 'front', angle: 0);
      expect(lines('vib').where((m) => m['kind'] == 'recover'), hasLength(1));
      expect(played, 1);
      expect(s.vibrationPolicy.lastClass, 'front');
      expect(lines('say.defer').map((m) => m['text']), contains('방향 맞아요'));
    });

    test('(b) front 1.0초가 되는 프레임이 없으면(판정 끊김) 다음 front 프레임에서 복귀',
        () async {
      await alertAt(0, 'left', angle: 15);
      await alertAt(300, 'front', angle: 0);
      await alertAt(2000, 'front', angle: 0);
      expect(lines('vib').where((m) => m['kind'] == 'recover'), hasLength(1));
    });

    test('처음 진입(이탈 없던 front)은 지금처럼 복귀 진동 없음', () async {
      await alertAt(0, 'front', angle: 0);
      await alertAt(1500, 'front', angle: 0);
      expect(lines('vib'), isEmpty);
      expect(lines('alert').where((m) => m['vibHold'] != null), isEmpty);
    });

    test('끝 이미 틀었음(front + 끝 + 중앙 쪽)은 보류 대상 아님 — 중앙 쪽 진동 그대로',
        () async {
      await alertAt(0, 'left', angle: 15);
      sched.advanceTo(t0.add(const Duration(milliseconds: 700)));
      await s.alert('front', 0.9,
          angleDegrees: 0, atEdge: true, edgeSteerClass: 'left');
      expect(lines('alert').last['vibAs'], 'left');
      expect(lines('alert').last['vibHold'], isNull);
    });
  });

  group('T194 A 정지 중 좌우 진동 줄이기', () {
    final t0 = DateTime(2026, 11, 22, 19);
    late _FakeSched sched;
    late FeedbackService s;
    setUp(() {
      EventLog.instance.clearForTest();
      sched = _FakeSched(t0);
      s = FeedbackService()
        ..clock = (() => sched.now)
        ..timerFactory = sched.create;
    });
    tearDown(() async => s.dispose());

    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    void stand(int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, at(ms));
      }
    }

    void walk(int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(
            0, 0, ((ms - fromMs) ~/ 66).isEven ? 12.0 : 7.6, at(ms));
      }
    }

    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    test('판정표', () {
      stand(0, 5000);
      expect(s.isStillAt(at(5000)), isTrue);
      final n = at(5000);
      expect(s.stillVibSkip('left', 0, false, n), isFalse, reason: '첫 1번');
      expect(s.stillVibSkip('left', 0, false, n), isTrue, reason: '같은 쪽');
      expect(s.stillVibSkip('left', 2, false, n), isFalse, reason: '단계 올라감');
      expect(s.stillVibSkip('left', 1, false, n), isTrue, reason: '단계 내려감');
      expect(s.stillVibSkip('left', 0, true, n), isFalse, reason: '끝');
      expect(s.stillVibSkip('right', 0, false, n), isFalse, reason: '반대쪽');
      expect(s.stillVibSkip('right', 0, false, n), isTrue);
      expect(s.stillVibSkip('left', 0, false, n), isFalse, reason: '다시 반대쪽');
      walk(5066, 8000);
      expect(s.isStillAt(at(8000)), isFalse);
      expect(s.stillVibSkip('left', 0, false, at(8000)), isFalse, reason: '걷는 중');
      expect(s.stillVibSkip('left', 0, false, at(8000)), isFalse);
      stand(8066, 14000);
      expect(s.isStillAt(at(14000)), isTrue);
      expect(s.stillVibSkip('left', 0, false, at(14000)), isFalse,
          reason: '새 정지 구간은 다시 첫 1번');
    });

    test('정지 중 같은 쪽 반복(판정·타이머)은 첫 1번만, vib.skip why=still', () async {
      stand(0, 5000);
      for (var ms = 5000; ms <= 8000; ms += 272) {
        stand(ms - 200, ms);
        sched.advanceTo(at(ms));
        await s.alert('left', 0.9, angleDegrees: 12, smoothedAngleDegrees: 12);
        await Future<void>.delayed(Duration.zero);
      }
      expect(lines('vib').where((v) => v['kind'] == 'left'), hasLength(1));
      final skips = lines('vib.skip');
      expect(skips, isNotEmpty);
      expect(skips.every((k) => k['why'] == 'still' && k['kind'] == 'left'),
          isTrue);
      // 같은 방향 반복은 대부분 타이머가 울린다(T142) — 타이머 쪽도 막혀야 한다.
      expect(skips.any((k) => k['src'] == 'timer'), isTrue);
    });

    test('걷는 중 같은 쪽 반복은 지금처럼 낸다', () async {
      for (var ms = 0; ms <= 3000; ms += 272) {
        walk(ms - 200 < 0 ? 0 : ms - 200, ms);
        sched.advanceTo(at(ms));
        await s.alert('left', 0.9, angleDegrees: 12, smoothedAngleDegrees: 12);
      }
      expect(lines('vib').where((v) => v['kind'] == 'left').length,
          greaterThan(1));
      expect(lines('vib.skip'), isEmpty);
    });

    test('정지 중 끝(edge) 이탈 진동은 줄이지 않는다', () async {
      stand(0, 5000);
      for (var ms = 5000; ms <= 8000; ms += 272) {
        stand(ms - 200, ms);
        sched.advanceTo(at(ms));
        await s.alert('left', 0.9,
            angleDegrees: 25,
            smoothedAngleDegrees: 25,
            atEdge: true,
            edgeSteerClass: 'left');
      }
      expect(lines('vib').where((v) => v['kind'] == 'left').length,
          greaterThan(1));
      expect(lines('vib.skip'), isEmpty);
    });
  });

  // T139: 이탈에서 직진으로 돌아온 순간 '딩'(복귀 확인 진동은 그대로).
  group('복귀 확인음 (T139)', () {
    List<Map<String, dynamic>> chimes() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'chime')
        .toList();

    test('이탈 → 직진 1초면 딩 1번(why=recover, ok=true)', () async {
      EventLog.instance.clearForTest();
      var now = DateTime(2026, 11, 23, 12);
      final s = FeedbackService()..clock = (() => now);
      var played = 0;
      s.chimePlayer = () async => played++;
      await s.alert('left', 0.9, angleDegrees: mild);
      s.isSpeaking.value = false;
      await s.alert('front', 0.9);
      expect(played, 0, reason: 'T194 B: front 1초 전에는 없음');
      now = now.add(FeedbackService.recoveryHold);
      await s.alert('front', 0.9);
      await Future<void>.delayed(Duration.zero);
      expect(played, 1);
      // T194 B: 같은 프레임에 '방향 맞아요'가 나가 딩은 음성 뒤로 보류될 수 있다(T147).
      expect(chimes().last, containsPair('ok', true));
      expect(chimes().last['why'], 'recover');
      // 복귀 확인 진동도 그대로 나간다.
      expect(s.vibrationPolicy.lastClass, 'front');
      await s.dispose();
    });

    // T147: TTS 중 복귀는 건너뛰지 않고 보류 → 음성이 끝났을 때 아직 직진이면 울린다.
    group('TTS 중 복귀 보류 (T147)', () {
      final t0 = DateTime(2026, 10, 28, 12);
      final t1 = t0.add(FeedbackService.recoveryHold);
      late _FakeSched sched;
      late FeedbackService s;
      late int played;
      late int gen;
      var disposed = false;
      setUp(() async {
        EventLog.instance.clearForTest();
        sched = _FakeSched(t0);
        played = 0;
        disposed = false;
        s = FeedbackService()
          ..clock = (() => sched.now)
          ..timerFactory = sched.create
          ..chimePlayer = () async => played++;
        await s.alert('right', 0.9, angleDegrees: -mild);
        // 이탈 경고를 말하는 중 — 새 세대라 앞 발화의 늦은 끝은 isSpeaking을 못 끈다.
        gen = s.beginSpeechGeneration();
        sched.advanceTo(t0.add(const Duration(milliseconds: 300)));
        await s.alert('front', 0.9);
        // T194 B: 복귀(딩)는 front가 1초 이어진 뒤 — 아래 시각은 모두 t1 기준.
        sched.advanceTo(t1.add(const Duration(milliseconds: 300)));
        await s.alert('front', 0.9);
        await Future<void>.delayed(Duration.zero);
      });
      tearDown(() async {
        if (disposed) return;
        s.isSpeaking.value = false;
        await s.dispose();
      });

      test('TTS 중 복귀 → 바로는 안 울리고 defer=tts', () {
        expect(played, 0);
        expect(chimes().single, containsPair('defer', 'tts'));
        expect(chimes().single['why'], 'recover');
      });

      test('TTS 중 복귀 → TTS 끝 → 아직 직진이면 울림(ok, after=tts, dt)', () async {
        sched.advanceTo(t1.add(const Duration(milliseconds: 820)));
        await s.alert('front', 0.9);
        s.finishSpeechGeneration(gen);
        await Future<void>.delayed(Duration.zero);
        expect(played, 1);
        expect(chimes().map((m) => m['defer'] ?? m['ok']), ['tts', true]);
        expect(chimes().last, containsPair('after', 'tts'));
        expect(chimes().last['dt'], 520);
        // 한 번 울린 뒤에는 다음 TTS 끝에 또 울리지 않는다.
        s.isSpeaking.value = true;
        s.isSpeaking.value = false;
        await Future<void>.delayed(Duration.zero);
        expect(played, 1);
      });

      for (final cls in ['left', 'right']) {
        test('TTS 중 다시 이탈($cls) → 취소(drop=redeviated), TTS가 끝나도 안 울림',
            () async {
          sched.advanceTo(t1.add(const Duration(milliseconds: 600)));
          await s.alert(cls, 0.9, angleDegrees: cls == 'left' ? mild : -mild);
          s.finishSpeechGeneration(gen);
          await Future<void>.delayed(Duration.zero);
          expect(played, 0);
          expect(chimes().last, containsPair('drop', 'redeviated'));
          expect(chimes().last['dt'], 300);
          expect(chimes(), hasLength(2));
        });
      }

      test('TTS 중 이미 틀었음(끝, 중앙 쪽 진동)도 재이탈로 취소', () async {
        sched.advanceTo(t1.add(const Duration(milliseconds: 600)));
        await s.alert('front', 0.9,
            angleDegrees: 0, atEdge: true, edgeSteerClass: 'left');
        s.finishSpeechGeneration(gen);
        await Future<void>.delayed(Duration.zero);
        expect(played, 0);
        expect(chimes().last, containsPair('drop', 'redeviated'));
      });

      test('T164 (d): 버려진 효과음(drop) → 재이탈 확인 창 없음', () async {
        sched.advanceTo(t1.add(const Duration(milliseconds: 2300)));
        expect(chimes().last, containsPair('drop', 'timeout'));
        expect(s.recoveryRecheck.remainingMs(sched.now), isNull);
        expect(s.recoveryRecheck.isActive(sched.now, edgeSide: 0), isFalse);
      });

      test('T164: 보류 뒤 실제로 울리면(ok) 그 시각부터 8초 창', () async {
        sched.advanceTo(t1.add(const Duration(milliseconds: 820)));
        await s.alert('front', 0.9);
        s.finishSpeechGeneration(gen);
        await Future<void>.delayed(Duration.zero);
        expect(played, 1);
        expect(s.recoveryRecheck.remainingMs(sched.now), 8000);
        sched.advanceTo(t1.add(const Duration(milliseconds: 3820)));
        expect(s.recoveryRecheck.isActive(sched.now, edgeSide: 0), isTrue);
        expect(s.recoveryRecheck.remainingMs(sched.now), 5000);
      });

      test('상한(2초) 초과 → 취소(drop=timeout), 뒤늦게 TTS가 끝나도 안 울림',
          () async {
        sched.advanceTo(t1.add(const Duration(milliseconds: 2300)));
        expect(chimes().last, containsPair('drop', 'timeout'));
        expect(chimes().last['dt'], FeedbackService.chimeDeferMax.inMilliseconds);
        s.finishSpeechGeneration(gen);
        await Future<void>.delayed(Duration.zero);
        expect(played, 0);
        expect(chimes(), hasLength(2));
      });

      test('TTS 끝날 때 직진이 아니면(none) 취소(drop=state, to=none)', () async {
        sched.advanceTo(t1.add(const Duration(milliseconds: 600)));
        await s.alert('none', 0.9);
        s.finishSpeechGeneration(gen);
        await Future<void>.delayed(Duration.zero);
        expect(played, 0);
        expect(chimes().last, containsPair('drop', 'state'));
        expect(chimes().last['to'], 'none');
      });

      test('dispose()는 보류를 버리고 타이머를 멈춘다', () async {
        await s.dispose();
        disposed = true;
        sched.advanceTo(t1.add(const Duration(seconds: 5)));
        expect(chimes(), hasLength(1), reason: 'defer 줄만');
      });
    });

    test('T164: 울린 효과음이 창을 열고, alert 줄에 rcWin, 횡단보도를 벗어나면 닫힘',
        () async {
      EventLog.instance.clearForTest();
      var now = DateTime(2026, 11, 5, 12);
      final s = FeedbackService()
        ..clock = (() => now)
        ..chimePlayer = () async {};
      await s.alert('left', 0.9, angleDegrees: mild);
      s.isSpeaking.value = false;
      expect(s.recoveryRecheck.remainingMs(now), isNull);
      now = now.add(const Duration(milliseconds: 500));
      await s.alert('front', 0.9);
      now = now.add(FeedbackService.recoveryHold); // T194 B
      await s.alert('front', 0.9);
      await Future<void>.delayed(Duration.zero);
      expect(chimes().last, containsPair('ok', true));
      now = now.add(const Duration(milliseconds: 1000));
      await s.alert('front', 0.9);
      final alerts = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'alert')
          .toList();
      expect(alerts.first['rcWin'], isNull);
      expect(alerts.last['rcWin'], 7000);
      await s.alert('crossed', 0.9);
      expect(s.recoveryRecheck.remainingMs(now), isNull);
      await s.dispose();
    });

    test('이탈 없이 직진이 이어지면 딩 없음', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      var played = 0;
      s.chimePlayer = () async => played++;
      await s.alert('front', 0.9);
      await s.alert('front', 0.9);
      await Future<void>.delayed(Duration.zero);
      expect(played, 0);
      expect(chimes(), isEmpty);
      await s.dispose();
    });

    test('같은 방향 이탈이 이어지는 동안엔 딩 없음, 직진으로 돌아오면 1번만', () async {
      EventLog.instance.clearForTest();
      var now = DateTime(2026, 11, 23, 12);
      final s = FeedbackService()..clock = (() => now);
      var played = 0;
      s.chimePlayer = () async => played++;
      await s.alert('left', 0.9, angleDegrees: mild);
      await s.alert('left', 0.9, angleDegrees: mild);
      s.isSpeaking.value = false;
      await s.alert('front', 0.9);
      now = now.add(FeedbackService.recoveryHold);
      await s.alert('front', 0.9);
      now = now.add(const Duration(milliseconds: 500));
      await s.alert('front', 0.9);
      await Future<void>.delayed(Duration.zero);
      expect(played, 1);
      await s.dispose();
    });

    test('ToneGenerator를 못 만들면(PlatformException) 멈추지 않고 fail=코드', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      s.chimePlayer =
          () async => throw PlatformException(code: 'tone_unavailable');
      await s.playRecoverChime();
      expect(chimes().single, containsPair('ok', false));
      expect(chimes().single['fail'], 'tone_unavailable');
      await s.dispose();
    });

    test('기본 재생기: 채널이 없으면(테스트 호스트) fail=no_channel', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.playRecoverChime();
      expect(chimes().single, containsPair('ok', false));
      expect(chimes().single['fail'], 'no_channel');
      await s.dispose();
    });

    test('기본 재생기: 채널 응답이 오류면 fail=코드, 성공이면 ok=true', () async {
      const channel = MethodChannel('io.github.ssong2332.walkguide/chime');
      final messenger = TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'play');
        if (calls == 1) throw PlatformException(code: 'start_failed');
        return null;
      });
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.playRecoverChime();
      await s.playRecoverChime();
      expect(chimes().map((m) => m['fail'] ?? m['ok']), ['start_failed', true]);
      messenger.setMockMethodCallHandler(channel, null);
      await s.dispose();
    });
  });

  // T136(사용자 승인 A안): 좌우 진동이 같아 서 있는 동안 방향을 모른다 —
  // 서 있음이 풀리는 순간 이탈이 이어지면 방향 경고를 한 번 말한다.
  group('걸음을 뗄 때 방향 한 번 (T136)', () {
    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();
    List<Object?> alertMsgs() => lines('alert').map((m) => m['msg']).toList();

    // alert()는 DateTime.now()로 판정하므로 가속도 표본도 지금 시각 기준으로 넣는다.
    void stand(FeedbackService s, DateTime base, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, 9.81, base.add(Duration(milliseconds: ms)));
      }
    }

    void walk(FeedbackService s, DateTime base, int fromMs, int toMs) {
      for (var ms = fromMs; ms <= toMs; ms += 66) {
        s.addAccelerometer(0, 0, ms % 132 == 0 ? 12.0 : 7.6,
            base.add(Duration(milliseconds: ms)));
      }
    }

    test('이탈 중 서 있다 걸음을 떼면 6초 묶음 안이어도 한 번 말한다(why=still_off)',
        () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      final base = DateTime.now();
      stand(s, base, -3000, 0);
      expect(s.stillness.isStill, isTrue);
      // T207 ②: 서 있는 동안은 첫 경고도 말하지 않는다.
      await s.alert('left', 0.9, angleDegrees: mild);
      await s.alert('left', 0.9, angleDegrees: mild);
      walk(s, base, 66, 1000); // 서 있음이 풀림
      expect(s.stillness.isStill, isFalse);
      await s.alert('left', 0.9, angleDegrees: mild); // 걸음 뗌 — 첫 경고로 말함
      await s.alert('left', 0.9, angleDegrees: mild); // 묶임
      expect(alertMsgs(), [null, null, leftMild, null]);
      await s.dispose();
    });

    test('서 있음이 풀렸을 때 이탈 중이 아니었으면(front) 말하지 않는다', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      final base = DateTime.now();
      stand(s, base, -3000, 0);
      await s.alert('left', 0.9, angleDegrees: mild); // T207: 서 있어 말 안 함
      await s.alert('front', 0.9);
      walk(s, base, 66, 1000);
      await s.alert('left', 0.9, angleDegrees: mild); // 걸음 — 첫 경고
      expect(alertMsgs(), [null, null, leftMild]);
      expect(lines('say.force'), isEmpty);
      await s.dispose();
    });

    test('서 있음이 풀린 뒤 첫 판정이 front면 표시를 비운다 — 다음 이탈은 묶음 그대로',
        () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      final base = DateTime.now();
      stand(s, base, -3000, 0);
      await s.alert('left', 0.9, angleDegrees: mild); // T207: 서 있어 말 안 함
      walk(s, base, 66, 1000);
      await s.alert('front', 0.9);
      await s.alert('left', 0.9, angleDegrees: mild); // 걸음 — 첫 경고
      expect(alertMsgs(), [null, null, leftMild]);
      expect(lines('say.force'), isEmpty);
      await s.dispose();
    });

    test('서 있음이 걸리는 순간(still on)에는 말하지 않는다', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      final base = DateTime.now();
      walk(s, base, -3000, -2000);
      await s.alert('left', 0.9, angleDegrees: mild);
      stand(s, base, -1934, 2000); // 서 있음으로 바뀜
      expect(s.stillness.isStill, isTrue);
      await s.alert('left', 0.9, angleDegrees: mild);
      expect(alertMsgs(), [leftMild, null]);
      expect(lines('say.force'), isEmpty);
      await s.dispose();
    });
  });

  // T118 보완(리뷰 3-a): 일찍 해제 뒤 '건넜습니다' 창 =
  // hold 시작 + 10초와 해제 + 5초 중 늦은 쪽.
  group('일찍 해제 뒤 건넘 안내 창 (T118 보완)', () {
    final t0 = DateTime(2026, 10, 20, 12, 0, 0);
    Duration sec(num v) => Duration(milliseconds: (v * 1000).round());
    String? crossedAt(num releaseS, num crossedS) {
      final s = FeedbackService()
        ..noteHoldReleasedByGround(t0.add(sec(releaseS)), holdStartedAt: t0);
      return s.decidePhaseMessage('none', 'crossed', t0.add(sec(crossedS)));
    }

    test('hold 시작 창은 CrossingHold 유지 시간과 같은 10초', () {
      expect(FeedbackService.holdStartCrossedWindow, CrossingHold.holdDuration);
    });

    test('3초에 일찍 풀려도 hold 시작 10초 안의 crossed는 안내 (회귀 복원)', () {
      expect(crossedAt(3, 9), '다 건넜어요.', reason: '해제 + 5초(8초)는 지났다');
      expect(crossedAt(3, 10), '다 건넜어요.');
      expect(crossedAt(3, 10.5), isNull);
    });

    test('늦게 풀리면 해제 + 5초가 더 길다 (A2 그대로)', () {
      expect(crossedAt(8, 12.5), '다 건넜어요.');
      expect(crossedAt(8, 13.5), isNull);
    });

    test('늦은 쪽을 고른다', () {
      expect(FeedbackService.groundReleaseCrossedUntil(t0.add(sec(3)), t0),
          t0.add(sec(10)));
      expect(FeedbackService.groundReleaseCrossedUntil(t0.add(sec(8)), t0),
          t0.add(sec(13)));
      expect(FeedbackService.groundReleaseCrossedUntil(t0.add(sec(3)), null),
          t0.add(sec(8)));
    });
  });

  // T120(사용자 확정 2026-10-20): 같은 방향 이탈 재경고 6초 묶음.
  // 단계 = 가장자리 2 > 즉시 1 > 보통 0. 마지막으로 '말한' 단계와 비교한다.
  // 시각을 인자로 받는 순수 판정이라 타이머가 없다 — 가짜 시계 대신 시각을 직접 준다.
  group('같은 방향 이탈 묶음 (T120)', () {
    const leftEdge = '3시 쪽으로, 가장자리';
    const rightEdge = '9시 쪽으로, 가장자리';
    final t0 = DateTime(2026, 10, 20, 12, 0, 0);
    Duration ms(int v) => Duration(milliseconds: v);

    List<Map<String, dynamic>> bundled() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'say.cancel' && m['why'] == 'same_dir')
        .toList();

    test('단계(T162): 보정각 |c|로 — 강 2(35~) > 보통 0, 중간 없음', () {
      expect(FeedbackService.deviationLevel(10), 0);
      expect(FeedbackService.deviationLevel(34.9), 0);
      expect(FeedbackService.deviationLevel(-35), 2);
      expect(FeedbackService.deviationLevel(32, previous: 2), 2);
      expect(FeedbackService.deviationLevel(31.9, previous: 2), 0);
      expect(FeedbackService.deviationLevel(null), 0);
      expect(FeedbackService.sameDirectionBundle, const Duration(seconds: 6));
    });

    test('행1: 6초 안 같은 단계는 생략 (3초 재경고 없음)', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      for (final at in [1000, 3000, 4500, 5999]) {
        expect(s.decideMessage('left', mild, t0.add(ms(at))), isNull,
            reason: '${at}ms');
      }
    });

    test('행1: 6초 안 내려감(가장자리 -> 보통, 가장자리 -> 즉시, 즉시 -> 보통)은 생략',
        () {
      // T146: 단계는 보정각 c — 끝 + 35 = 큰 이탈(2), 25 = 중간(1).
      final s = FeedbackService();
      expect(s.decideMessage('left', 35, t0, atEdge: true), leftEdge);
      expect(s.decideMessage('left', mild, t0.add(ms(500))), isNull);
      expect(s.decideMessage('left', 25, t0.add(ms(1000))), isNull);

      final s2 = FeedbackService();
      expect(s2.decideMessage('right', -severe, t0), rightSevere);
      // T146: 래치 없이 바로 약함으로 내려가도 묶음 안이다.
      expect(s2.decideMessage('right', -mild, t0.add(ms(500))), isNull);
      expect(s2.decideMessage('right', -mild, t0.add(ms(2600))), isNull);
      expect(s2.isSevere, isFalse);
    });

    test('행1: 가장자리 -> 보통 -> 가장자리 떨림은 한 번만 (10/19 L4867~L4903)', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', 20, t0, atEdge: true), leftEdge);
      expect(s.decideMessage('left', mild, t0.add(ms(500))), isNull);
      expect(s.decideMessage('left', 20, t0.add(ms(2600)), atEdge: true),
          isNull,
          reason: '마지막으로 말한 단계(가장자리)와 같다 — 직전 프레임(보통)과 비교하지 않는다');
    });

    test('행1: 생략은 say.cancel(why=same_dir)로 남기고, 같은 문장은 3초에 1번만', () {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      s.decideMessage('left', 20, t0, atEdge: true); // 말함
      s.decideMessage('left', 20, t0.add(ms(200)), atEdge: true); // 종전에도 침묵
      s.decideMessage('left', mild, t0.add(ms(500))); // 문장 바뀜 -> 기록
      s.decideMessage('left', mild, t0.add(ms(700))); // 같은 문장 3초 안 -> 기록 안 함
      s.decideMessage('left', mild, t0.add(ms(3500))); // 3초 지남 -> 기록
      final lines = bundled();
      expect(lines.map((m) => m['text']), [leftMild, leftMild]);
    });

    test('행2: 같은 방향 단계 상승은 6초와 무관하게 바로 (보통 -> 즉시 -> 가장자리)',
        () {
      // T160: 보통(10) -> 강(T162: 36, '즉시'). 즉시 -> 끝 + 강(40)은 같은 단계라 묶인다.
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      expect(s.decideMessage('left', 36, t0.add(ms(300))), leftSevere);
      expect(s.decideMessage('left', 40, t0.add(ms(600)), atEdge: true),
          isNull,
          reason: 'T160: 둘 다 단계 2');

      final s2 = FeedbackService();
      expect(s2.decideMessage('right', -mild, t0), rightMild);
      expect(s2.decideMessage('right', -35, t0.add(ms(100)), atEdge: true),
          rightEdge,
          reason: '보통 -> 가장자리');
    });

    test('행3: 방향이 바뀌면 바로 (왼 -> 오 -> 왼, 6초 안)', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      expect(s.decideMessage('right', -mild, t0.add(ms(500))), rightMild);
      expect(s.decideMessage('left', mild, t0.add(ms(1000))), leftMild);
    });

    test('행4: front가 1.0초 이상 이어진 회복 뒤 다시 이탈하면 바로', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      expect(s.decideMessage('front', 0, t0.add(ms(1000))), isNull);
      expect(s.decideMessage('front', 0, t0.add(ms(2000))), isNull); // 1.0초
      expect(s.decideMessage('left', mild, t0.add(ms(2200))), leftMild);
      expect(FeedbackService.recoveryHold, const Duration(milliseconds: 1000));
    });

    test('행4: 0.7초보다 짧은 front 깜빡임은 같은 이탈 — 묶음 유지', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      expect(s.decideMessage('front', 0, t0.add(ms(1000))), isNull);
      expect(s.decideMessage('front', 0, t0.add(ms(1600))), isNull); // 0.6초
      expect(s.decideMessage('left', mild, t0.add(ms(1800))), isNull);
      // 다음 깜빡임은 처음부터 다시 잰다(앞 깜빡임과 합치지 않는다).
      expect(s.decideMessage('front', 0, t0.add(ms(2000))), isNull);
      expect(s.decideMessage('front', 0, t0.add(ms(2500))), isNull);
      expect(s.decideMessage('left', mild, t0.add(ms(2700))), isNull);
    });

    test('행4: none·approach·crossed는 회복이 아니다 — 묶음 유지', () {
      for (final cls in ['none', 'approach', 'crossed']) {
        final s = FeedbackService();
        expect(s.decideMessage('left', mild, t0), leftMild);
        expect(s.decideMessage(cls, 0, t0.add(ms(1000))), isNull);
        expect(s.decideMessage(cls, 0, t0.add(ms(3000))), isNull);
        expect(s.decideMessage('left', mild, t0.add(ms(3200))), isNull,
            reason: cls);
      }
    });

    test('행4: front 사이에 none이 끼면 front 시간을 이어 세지 않는다', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      expect(s.decideMessage('front', 0, t0.add(ms(1000))), isNull);
      expect(s.decideMessage('none', 0, t0.add(ms(1400))), isNull);
      expect(s.decideMessage('front', 0, t0.add(ms(1800))), isNull);
      expect(s.decideMessage('left', mild, t0.add(ms(2000))), isNull);
    });

    test('행5: 같은 방향 이탈이 이어지면 6초마다 재경고', () {
      final s = FeedbackService();
      final fired = <int>[];
      for (var at = 0; at <= 13000; at += 170) {
        if (s.decideMessage('left', mild, t0.add(ms(at))) != null) {
          fired.add(at);
        }
      }
      expect(fired, [0, 6120, 12240], reason: '판정 간격 0.17초 — 6초가 지난 첫 판정');
    });

    test('진동은 그대로: 묶여 음성이 없는 프레임에도 방향 진동(T139 보통 0.6초 박자)', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), isNotNull);
      expect(s.vibrationPolicy.decidePattern('left', t0, 500), isNotNull);
      final t3 = t0.add(const Duration(seconds: 3));
      expect(s.decideMessage('left', mild, t3), isNull);
      expect(s.vibrationPolicy.decidePattern('left', t3, 500), isNotNull);
    });

    test('alert(): 묶인 프레임은 msg 없이 기록되고 생략 사유가 남는다', () async {
      EventLog.instance.clearForTest();
      final s = FeedbackService();
      await s.alert('left', 0.9, angleDegrees: 20, atEdge: true);
      await s.alert('left', 0.9, angleDegrees: mild);
      final alerts = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((m) => m['ev'] == 'alert')
          .toList();
      expect(alerts.map((m) => m['msg']), [leftEdge, null]);
      expect(alerts.first['vib'], isTrue);
      expect(bundled().single['text'], leftMild);
    });
  });

  // T121(사용자 승인 2026-10-21): 이탈 경고가 들리지 않던 문제(F1+F2).
  // 가짜 TTS는 flutter_tts-4.2.5 안드로이드 동작을 흉내 낸다 — 재생 중에 온 speak는
  // 재생 없이 곧바로 0을 돌려주고(FlutterTtsPlugin.kt:304-309), stop은 재생 중인
  // speak의 결과를 0으로 끝낸다(:379-382). stop 왕복에 [stopLatency]가 걸린다.
  group('삼켜진 이탈 경고 (T121)', () {
    final ko = AppStrings.of(AppLanguage.ko);

    List<Map<String, dynamic>> logged(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();

    _FakeTts install() {
      final fake = _FakeTts();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ttsChannel, fake.handle);
      return fake;
    }

    /// 진입 직전 상태(approach)를 안내 없이 만든다: front -> approach는 침묵.
    /// T236: 이 묶음은 진입(P1)과 이탈(P0)이 따로 경쟁하는 종전 규칙(T121·T130~T132)을
    /// 시험한다 — 결합 문장은 끈다(결합은 'T236 진입+이탈 결합 문장' 묶음).
    Future<void> toApproach(FeedbackService s) async {
      s.combineEntryDirection = false;
      await s.alert('front', 0.9);
      await s.alert('approach', 0.9);
    }

    // T236(Astra R9, 사용자 시험 승인 2026-12-17): 진입 + 보통 이탈은 한 문장.
    testWidgets('T236: 진입 + 보통 이탈은 "진입. 2시 쪽으로" 한 번', (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      expect(s.combineEntryDirection, isTrue, reason: '시험 기간 기본 켬');
      await s.alert('front', 0.9);
      await s.alert('approach', 0.9);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 150));
      final combined = ko.enteredWithDirection(leftMild);
      expect(combined, '진입. $leftMild');
      expect(fake.speaking, combined);
      expect(logged('say.combine'), hasLength(1));
      expect(
          logged('say').where((m) => m['text'] == ko.enteredCrosswalkMessage),
          isEmpty,
          reason: '진입 안내를 따로 내지 않는다');
      expect(s.audioPolicy.pendingMessage, isNull);
      await tester.pump(const Duration(seconds: 5));
      expect(fake.played, [combined]);
      await _disposeIn(tester, s);
    });

    test('T236: 강한 이탈·가장자리·진입 아님은 합치지 않는다', () {
      final s = FeedbackService();
      expect(s.combinedEntryMessage(ko.enteredCrosswalkMessage, leftSevere),
          isNull);
      expect(
          s.combinedEntryMessage(ko.enteredCrosswalkMessage, ko.leftEdgeMessage),
          isNull);
      expect(s.combinedEntryMessage(ko.crossedCrosswalkMessage, leftMild),
          isNull);
      expect(s.combinedEntryMessage(ko.enteredCrosswalkMessage, null), isNull);
      expect(s.combinedEntryMessage(ko.enteredCrosswalkMessage, rightMild),
          '진입. $rightMild');
    });

    testWidgets('① 진입과 이탈이 같은 프레임에 나면 이탈 경고가 재생된다', (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild); // 진입(P1) + 이탈(P0)
      await tester.pump(const Duration(milliseconds: 150)); // stop 왕복 뒤
      expect(fake.speaking, leftMild, reason: '들리는 것은 이탈 경고');
      expect(fake.played, [leftMild]);
      expect(fake.ignored, isEmpty, reason: '플러그인이 삼킨 speak가 없어야 한다');
      final entry = logged('say')
          .where((m) => m['text'] == ko.enteredCrosswalkMessage)
          .single;
      expect(entry['act'], 'queue', reason: '진입은 기존 대기 규칙');
      expect(entry['why'], 'wait_p0');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    // T192: stop이 throw해도 finally가 돌아 재생 중 상태가 풀리고 다음 안내가 나간다.
    testWidgets('T192: TTS stop이 throw해도 다음 이탈 경고가 재생된다', (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      fake.stopThrows = 1;
      await s.alert('front', 0.9); // 진입 안내 — stop이 throw
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.played, isEmpty);
      expect(logged('say.end').single['res'], 'error');
      expect(s.isSpeaking.value, isFalse, reason: '재생 중 상태가 남으면 안 된다');
      expect(s.audioPolicy.activePriority, isNull);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.played, [leftMild]);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    // T130 A: 대기 중인 진입 안내는 상한 3초, 횡단보도 위를 벗어나면 취소.
    testWidgets('T130: 이탈 경고 뒤에서 대기하는 진입 안내의 상한은 3초', (tester) async {
      EventLog.instance.clearForTest();
      install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild);
      expect(s.audioPolicy.pendingMessage, ko.enteredCrosswalkMessage);
      expect(s.audioPolicy.pendingMaxWait, AudioPolicy.entryMaxPendingWait);
      expect(AudioPolicy.entryMaxPendingWait, const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    for (final to in ['crossed', 'none', 'approach']) {
      testWidgets('T130: 대기 중인 진입 안내는 $to로 바뀌면 취소(say.cancel why=state)',
          (tester) async {
        EventLog.instance.clearForTest();
        install();
        final s = FeedbackService();
        await toApproach(s);
        await s.alert('left', 0.9, angleDegrees: mild);
        expect(s.audioPolicy.pendingMessage, ko.enteredCrosswalkMessage);
        await s.alert(to, 0.9);
        expect(s.audioPolicy.pendingMessage, isNot(ko.enteredCrosswalkMessage));
        final cancel = logged('say.cancel')
            .where((m) => m['text'] == ko.enteredCrosswalkMessage)
            .single;
        expect(cancel['why'], 'state');
        await tester.pump(const Duration(seconds: 5));
        final spoke = logged('say.end')
            .where((m) => m['text'] == ko.enteredCrosswalkMessage);
        expect(spoke, isEmpty, reason: '취소한 진입 안내는 재생되지 않는다');
        await _disposeIn(tester, s);
      });
    }

    testWidgets('T130: 위(front/left/right)에 머무는 동안은 진입 안내를 취소하지 않는다',
        (tester) async {
      EventLog.instance.clearForTest();
      install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild);
      await s.alert('front', 0.9);
      expect(s.audioPolicy.pendingMessage, ko.enteredCrosswalkMessage);
      expect(logged('say.cancel'), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    test('T130: 진입 안내가 아닌 대기 항목은 상태가 바뀌어도 취소하지 않는다', () {
      final s = FeedbackService();
      s.audioPolicy.putPending(
          FeedbackPriority.p1, ko.crossedCrosswalkMessage, DateTime(2026));
      expect(s.cancelPendingEntryOnState('none'), isFalse);
      expect(s.audioPolicy.pendingMessage, ko.crossedCrosswalkMessage);
    });

    testWidgets('② 이탈 경고끼리 64ms 간격이면 나중 것이 재생된다', (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 64)); // 앞 stop이 끝나기 전
      await s.alert('left', 0.9, angleDegrees: 35, atEdge: true); // 단계 상승
      await tester.pump(const Duration(milliseconds: 200));
      // T124: 앞 경고가 아직 재생 중(정책 기준)이라 빠른 상승 문장이 나간다.
      const rapidEdge = '즉시 3시 쪽으로, 가장자리';
      expect(fake.speaking, rapidEdge);
      expect(fake.played, [rapidEdge], reason: '앞 요청은 speak를 보내지 않는다');
      expect(fake.ignored, isEmpty);
      final ends = logged('say.end');
      expect(ends.single['text'], leftMild);
      expect(ends.single['res'], 'superseded', reason: '건너뛴 것은 say.end에 남긴다');
      await tester.pump(const Duration(seconds: 2));
      expect(logged('say.end').last['text'], rapidEdge);
      expect(logged('say.end').last['res'], 'done');
      await _disposeIn(tester, s);
    });

    testWidgets('③ 정책이 아는 재생 중 상태가 실제 재생과 같다', (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild); // 진입 + 이탈
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, leftMild);
      expect(s.audioPolicy.activePriority, FeedbackPriority.p0);
      expect(s.audioPolicy.activeMessage, leftMild);
      // 이탈 경고가 끝나면 둘 다 조용하다(전에는 진입이 재생 중인데 정책은 조용하다고 봤다).
      // T131: 이제는 대기하던 진입 안내를 바로 끼워 넣는다 — 정책과 실제 재생 모두 진입 안내.
      await tester.pump(const Duration(milliseconds: 1000));
      expect(fake.speaking, isNull, reason: '진입 안내의 stop 왕복 중');
      expect(s.audioPolicy.activePriority, FeedbackPriority.p1);
      expect(s.audioPolicy.activeMessage, ko.enteredCrosswalkMessage);
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, ko.enteredCrosswalkMessage);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    // T131(사용자 선택 c): 대기 중인 진입 안내를 첫 P0가 끝난 직후 끼워 넣는다.
    testWidgets('T131: 첫 이탈 경고가 끝나면 최소 간격 없이 진입 안내를 끼워 넣는다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild); // 진입(대기) + 이탈(P0)
      await tester.pump(const Duration(milliseconds: 1250)); // P0 끝 1100 + stop 100
      expect(fake.speaking, ko.enteredCrosswalkMessage,
          reason: '1.5초 간격을 기다리지 않는다');
      final says = logged('say')
          .where((m) => m['text'] == ko.enteredCrosswalkMessage)
          .toList();
      expect(says.map((m) => m['why']), ['wait_p0', 'after_p0']);
      expect(says.last['act'], 'speakNow');
      await tester.pump(const Duration(seconds: 5));
      expect(fake.played, [leftMild, ko.enteredCrosswalkMessage]);
      await _disposeIn(tester, s);
    });

    testWidgets('T131: 끼운 진입 안내 재생 중의 이탈 경고는 끊지 않고 끝난 뒤 나간다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1300)); // 진입 안내 재생 중
      await s.alert('right', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fake.speaking, ko.enteredCrosswalkMessage, reason: '끊지 않는다');
      expect(logged('say.defer').single, containsPair('why', 'insert'));
      expect(logged('say.defer').single['text'], rightMild);
      // 진입 안내 끝(1200 + 1000) -> stop 100 -> 이탈 경고.
      await tester.pump(const Duration(milliseconds: 1000));
      expect(fake.speaking, rightMild);
      expect(fake.played, [leftMild, ko.enteredCrosswalkMessage, rightMild]);
      expect(fake.ignored, isEmpty);
      expect(logged('say.end')
          .where((m) => m['text'] == ko.enteredCrosswalkMessage)
          .single['res'], 'done');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T131: 기다리는 사이 상태가 바뀌면 그 경고는 말하지 않는다(why=state)',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1300));
      await s.alert('right', 0.9, angleDegrees: mild); // 기다림
      await s.alert('front', 0.9); // 회복 — 보류(700ms) 중
      await tester.pump(const Duration(milliseconds: 1100)); // 진입 안내 끝
      expect(fake.played, isNot(contains(rightMild)));
      final cancel =
          logged('say.cancel').where((m) => m['text'] == rightMild).single;
      expect(cancel['why'], 'state');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T131: 기다리는 경고는 최신 1개만 — 앞의 것은 superseded',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1300));
      await s.alert('right', 0.9, angleDegrees: mild);
      await s.alert('left', 0.9, angleDegrees: mild);
      expect(
          logged('say.cancel')
              .where((m) => m['text'] == rightMild)
              .single['why'],
          'superseded');
      await tester.pump(const Duration(milliseconds: 1100));
      expect(fake.speaking, leftMild);
      expect(fake.played.where((t) => t == rightMild), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T131: 처음 요청부터 3초가 지났으면 끼워 넣지 않는다(max_wait)',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      s.audioPolicy.putPending(FeedbackPriority.p1, ko.enteredCrosswalkMessage,
          DateTime.now().subtract(const Duration(milliseconds: 3500)),
          maxWait: AudioPolicy.entryMaxPendingWait);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1300));
      expect(fake.played, [leftMild]);
      expect(
          logged('say.ttl')
              .where((m) => m['text'] == ko.enteredCrosswalkMessage)
              .single['why'],
          'max_wait');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    // T132 ①(A): P0가 P0에 끊기는 순간 대기 중인 진입 안내를 끼운다.
    testWidgets('T132: P0가 P0를 끊는 순간 진입 안내를 먼저 말하고 끊으려던 P0는 기다린다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild); // 진입(대기) + 이탈(P0)
      await tester.pump(const Duration(milliseconds: 500)); // 이탈 경고 재생 중
      await s.alert('left', 0.9, angleDegrees: 40); // 단계 상승 — 빠른 상승 문장
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, ko.enteredCrosswalkMessage);
      final says = logged('say')
          .where((m) => m['text'] == ko.enteredCrosswalkMessage)
          .toList();
      expect(says.map((m) => m['why']), ['wait_p0', 'p0_cut']);
      expect(logged('say.end').firstWhere((m) => m['text'] == leftMild)['res'],
          'cut');
      final held = logged('say.defer').single;
      expect(held['why'], 'insert');
      expect(held['text'], ko.leftSevereRapidMessage);
      // 진입 안내 끝(600 + 100 + 1000) -> stop 100 -> 기다린 P0.
      await tester.pump(const Duration(milliseconds: 1100));
      expect(fake.speaking, ko.leftSevereRapidMessage);
      expect(fake.played,
          [leftMild, ko.enteredCrosswalkMessage, ko.leftSevereRapidMessage]);
      expect(
          logged('say.end')
              .where((m) => m['text'] == ko.enteredCrosswalkMessage)
              .single['res'],
          'done');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T132: 차도 경고가 P0를 끊을 때는 끼우지 않는다', (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 500));
      // T191: surfaceAlert는 차도를 3초 보류하고 위(left)면 취소한다 — 차도(danger)
      // 끊기 규칙은 보류가 끝나 말하는 단계(sayRoad)로 확인한다.
      await s.sayRoad(ko.surfaceRoadMessage, 125);
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, ko.surfaceRoadMessage);
      expect(logged('say').where((m) => m['why'] == 'p0_cut'), isEmpty);
      expect(s.audioPolicy.pendingMessage, ko.enteredCrosswalkMessage);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('감사 12/06 3번: 차도 경고에 밀린 이탈 경고는 같은 방향 묶음을 잡지 않는다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await s.sayRoad(ko.surfaceRoadMessage, 125);
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, ko.surfaceRoadMessage);
      await s.alert('left', 0.9, angleDegrees: mild); // 차도 재생 중 — 밀림
      expect(
          logged('say').where((m) => m['text'] == leftMild).single['why'],
          'busy_p0');
      await tester.pump(const Duration(milliseconds: 1500)); // 차도 끝
      expect(fake.speaking, isNull);
      await s.alert('left', 0.9, angleDegrees: mild); // 6초 안, 같은 방향
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, leftMild, reason: '말하지 않은 경고로 묶지 않는다');
      expect(logged('say.cancel').where((m) => m['why'] == 'same_dir'), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T132: 처음 요청부터 3초가 지났으면 끊는 순간에도 끼우지 않는다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 500));
      s.audioPolicy.putPending(FeedbackPriority.p1, ko.enteredCrosswalkMessage,
          DateTime.now().subtract(const Duration(milliseconds: 3500)),
          maxWait: AudioPolicy.entryMaxPendingWait);
      await s.alert('right', 0.9, angleDegrees: -mild); // 방향 바뀜 — 끊음
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, rightMild);
      expect(logged('say').where((m) => m['why'] == 'p0_cut'), isEmpty);
      expect(logged('say.defer'), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    // T132 ②: 바로 재생된(why=ok) 진입 안내도 끼운 진입 안내와 같은 보호.
    testWidgets('T132: 바로 재생된 진입 안내 재생 중의 이탈 경고는 끊지 않고 끝난 뒤 나간다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('front', 0.9); // 진입만 — 바로 재생
      expect(
          logged('say')
              .where((m) => m['text'] == ko.enteredCrosswalkMessage)
              .single['why'],
          'ok');
      await tester.pump(const Duration(milliseconds: 300)); // 진입 재생 중
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fake.speaking, ko.enteredCrosswalkMessage, reason: '끊지 않는다');
      expect(logged('say.defer').single, containsPair('why', 'insert'));
      // 진입 끝(100 + 1000) -> stop 100 -> 이탈 경고.
      await tester.pump(const Duration(milliseconds: 850));
      expect(fake.speaking, leftMild);
      expect(fake.played, [ko.enteredCrosswalkMessage, leftMild]);
      expect(
          logged('say.end')
              .where((m) => m['text'] == ko.enteredCrosswalkMessage)
              .single['res'],
          'done');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T132: 바로 재생된 진입 안내도 차도 경고는 바로 끊는다(res=cut)',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await toApproach(s);
      await s.alert('front', 0.9);
      await tester.pump(const Duration(milliseconds: 300));
      // T191: 위(front)에서는 surfaceAlert 차도가 취소된다 — 말하는 단계로 확인한다.
      await s.sayRoad(ko.surfaceRoadMessage, 125);
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, ko.surfaceRoadMessage);
      expect(logged('say.defer'), isEmpty);
      expect(
          logged('say.end')
              .where((m) => m['text'] == ko.enteredCrosswalkMessage)
              .single['res'],
          'cut');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T132: 다른 안내에 끊긴 발화는 say.end res=cut, 끝까지 간 것은 done',
        (tester) async {
      EventLog.instance.clearForTest();
      install();
      final s = FeedbackService();
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 500));
      await s.alert('right', 0.9, angleDegrees: -mild); // 방향 바뀜 — P0가 P0를 끊음
      await tester.pump(const Duration(seconds: 3));
      final ends = logged('say.end');
      expect(ends.firstWhere((m) => m['text'] == leftMild)['res'], 'cut');
      expect(ends.firstWhere((m) => m['text'] == rightMild)['res'], 'done');
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    testWidgets('T131: 진입·건넘 안내가 아닌 대기 P1은 끼워 넣지 않는다(1.5초 간격 그대로)',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      s.audioPolicy.putPending(
          FeedbackPriority.p1, ko.approachAheadMessage, DateTime.now());
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1300));
      expect(fake.speaking, isNull, reason: 'P0 끝 1100 뒤 간격 대기');
      // (간격 1.5초는 실제 시계로 재므로 가짜 시간으로는 꺼내는 순간까지 볼 수 없다.)
      expect(s.audioPolicy.pendingMessage, ko.approachAheadMessage);
      expect(logged('say').where((m) => m['why'] == 'after_p0'), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });

    // T247: 12/24 18:08:19 '건넜습니다'가 0.05초 만에 차량 경고에 끊겨 다시 나오지 않았다.
    testWidgets('T247: 차량 경고에 끊긴 건넘 안내는 경고가 끝나면 다시 말한다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      final crossed = ko.crossedCrosswalkMessage;
      s.audioPolicy.putPending(FeedbackPriority.p1, crossed, DateTime.now());
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1250)); // P0 끝 1100 + stop 100
      expect(fake.speaking, crossed);
      unawaited(s.vehicleAlert(VehicleKind.car, 11));
      await tester.pump(const Duration(milliseconds: 150));
      expect(fake.speaking, vehicleMessage(VehicleKind.car, 11, AppLanguage.ko),
          reason: '차량 경고는 바로 나간다');
      expect(s.audioPolicy.pendingMessage, crossed);
      expect(logged('say').last, containsPair('why', 'cut_danger'));
      await tester.pump(const Duration(milliseconds: 1150)); // 경고 끝 + stop 100
      expect(fake.speaking, crossed);
      await tester.pump(const Duration(seconds: 5));
      expect(fake.played.where((t) => t == crossed), hasLength(2));
      await _disposeIn(tester, s);
    });

    // T245: 12/24 12:59:40 차량 경고가 끝난 지 1.4초에 진입 -> 0.2초 뒤 방향 안내가 앞질렀다.
    testWidgets('T245: 차량 경고가 막 끝났어도 진입 안내가 방향 안내보다 먼저 나온다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await s.alert('front', 0.9);
      await s.alert('approach', 0.9);
      final now = DateTime.now();
      s.audioPolicy.markStarted(FeedbackPriority.p0,
          rank: P0Rank.danger, message: '차량 1시 접근');
      s.audioPolicy.markFinished(FeedbackPriority.p0,
          now.subtract(const Duration(seconds: 3)), now);
      await s.alert('front', 0.9); // 진입, 각도 아직 없음(T243)
      await tester.pump(const Duration(milliseconds: 200));
      await s.alert('left', 0.9, angleDegrees: mild); // 각도가 나와 방향이 정해짐
      await tester.pump(const Duration(milliseconds: 100));
      expect(fake.speaking, ko.enteredCrosswalkMessage);
      expect(logged('say.defer').single, containsPair('text', leftMild));
      await tester.pump(const Duration(seconds: 5));
      expect(fake.played, [ko.enteredCrosswalkMessage, leftMild]);
      await _disposeIn(tester, s);
    });

    // T259: 12/28 시뮬 10:09:37 "앞에 횡단보도" 뒤에서 기다리던 진입 안내가 버려졌다.
    testWidgets('T259: "앞에 횡단보도"가 끝나면 대기하던 진입 안내가 간격 없이 바로 나온다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      await s.alert('approach', 0.9); // "앞에 횡단보도" 재생
      await tester.pump(const Duration(milliseconds: 300));
      await s.alert('front', 0.9); // 진입 — 끊지 않고 기다린다
      expect(fake.speaking, ko.approachAheadMessage);
      expect(s.audioPolicy.pendingMessage, ko.enteredCrosswalkMessage);
      await tester.pump(const Duration(milliseconds: 950)); // 앞말 끝 1100 + stop 100
      expect(fake.speaking, ko.enteredCrosswalkMessage,
          reason: '1.5초 간격을 기다리지 않는다');
      expect(
          logged('say')
              .where((m) => m['text'] == ko.enteredCrosswalkMessage)
              .map((m) => m['why']),
          ['wait_p1', 'after_p0']);
      await tester.pump(const Duration(seconds: 5));
      expect(fake.played, [ko.approachAheadMessage, ko.enteredCrosswalkMessage]);
      expect(logged('say.ttl'), isEmpty);
      await _disposeIn(tester, s);
    });

    // T235: 12/14 17:07:36 '건넜습니다'가 차량 안내 뒤 간격을 기다리다 7.8초 늦었다.
    testWidgets('T235: 대기 중인 건넘 안내는 P0가 끝나면 간격 없이 바로 끼워 넣는다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = install();
      final s = FeedbackService();
      s.audioPolicy.putPending(
          FeedbackPriority.p1, ko.crossedCrosswalkMessage, DateTime.now());
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 1250)); // P0 끝 1100 + stop 100
      expect(fake.speaking, ko.crossedCrosswalkMessage,
          reason: '1.5초 간격을 기다리지 않는다');
      final says = logged('say')
          .where((m) => m['text'] == ko.crossedCrosswalkMessage)
          .toList();
      expect(says.single['why'], 'after_p0');
      // 끼운 건넘 안내 재생 중의 이탈 경고는 끊지 않고 기다린다(T131과 같은 보호).
      await s.alert('right', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fake.speaking, ko.crossedCrosswalkMessage, reason: '끊지 않는다');
      expect(logged('say.defer').single, containsPair('why', 'insert'));
      await tester.pump(const Duration(seconds: 5));
      await _disposeIn(tester, s);
    });
  });

  // T124(사용자 확정 2026-10-21): 빠른 상승 — 앞 이탈 경고가 아직 재생 중일 때
  // 같은 방향 단계가 오르면 짧은 문장을 사용자 속도 × 1.2로 말한다(T3·M1).
  group('빠른 상승 (T124)', () {
    final t0 = DateTime(2026, 10, 21, 18, 0, 0);
    Duration ms(int v) => Duration(milliseconds: v);
    const leftEdge = '3시 쪽으로, 가장자리';

    /// 정책이 '이탈 경고 재생 중'으로 보게 한다(실제 재생은 alert 테스트에서).
    void playing(FeedbackService s, String message,
            {P0Rank rank = P0Rank.deviation}) =>
        s.audioPolicy
            .markStarted(FeedbackPriority.p0, rank: rank, message: message);

    test('T3: 앞 이탈 경고 재생 중 + 단계 상승 -> 짧은 문장', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      playing(s, leftMild);
      expect(s.decideMessage('left', 35, t0.add(ms(271)), atEdge: true),
          '즉시 3시 쪽으로, 가장자리');
      expect(s.lastDecisionRapid, isTrue);

      final s2 = FeedbackService();
      expect(s2.decideMessage('left', mild, t0), leftMild);
      playing(s2, leftMild);
      expect(s2.decideMessage('left', severe, t0.add(ms(225))), '즉시 3시 쪽으로');
    });

    test('왼쪽으로 가야 할 때(right 이탈)는 "왼쪽"', () {
      final s = FeedbackService();
      expect(s.decideMessage('right', -mild, t0), rightMild);
      playing(s, rightMild);
      expect(s.decideMessage('right', -35, t0.add(ms(300)), atEdge: true),
          '즉시 9시 쪽으로, 가장자리');
      final s2 = FeedbackService();
      expect(s2.decideMessage('right', -mild, t0), rightMild);
      playing(s2, rightMild);
      expect(s2.decideMessage('right', -severe, t0.add(ms(300))), '즉시 9시 쪽으로');
    });

    test('T160: 즉시 -> 가장자리는 같은 단계(2)라 재생 중이어도 상승이 아니다', () {
      // T146에서는 중간(25) -> 끝 + 큰 이탈(35) 상승이었다. T160은 단계 1이 없다.
      final s = FeedbackService();
      expect(s.decideMessage('left', 36, t0), leftSevere); // T162: 강 경계 35
      playing(s, leftSevere);
      expect(s.decideMessage('left', 40, t0.add(ms(500)), atEdge: true),
          isNull);
      expect(s.lastDecisionRapid, isFalse);
    });

    test('앞 경고가 끝난 뒤의 상승은 지금 문장 그대로', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      // 재생 중 아님(정책 재생 상태 없음)
      expect(s.decideMessage('left', 35, t0.add(ms(1700)), atEdge: true),
          leftEdge);
      expect(s.lastDecisionRapid, isFalse);
    });

    test('재생 중인 것이 회복 안내(P0-3)면 빠른 상승이 아니다', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      playing(s, '방향 맞아요', rank: P0Rank.recovery);
      expect(s.decideMessage('left', severe, t0.add(ms(300))), leftSevere);
      expect(s.lastDecisionRapid, isFalse);
    });

    test('방향이 바뀌거나 처음 경고면 재생 중이어도 지금 문장 그대로', () {
      final s = FeedbackService();
      expect(s.decideMessage('left', mild, t0), leftMild);
      playing(s, leftMild);
      expect(s.decideMessage('right', -severe, t0.add(ms(300))), rightSevere);
      expect(s.lastDecisionRapid, isFalse);

      final s2 = FeedbackService();
      playing(s2, leftMild);
      expect(s2.decideMessage('left', 20, t0, atEdge: true), leftEdge,
          reason: '비교할 앞 경고가 없다');
    });

    test('속도: 사용자 설정 × 1.2, 상한 1.0', () {
      expect(FeedbackService.rapidRate(0.5), closeTo(0.6, 1e-9));
      expect(FeedbackService.rapidRate(0.1), closeTo(0.12, 1e-9));
      expect(FeedbackService.rapidRate(0.9), 1.0);
      expect(FeedbackService.rapidRate(1.0), 1.0);
    });

    testWidgets('alert(): 빠른 상승은 1.2배로 말하고 다음 발화에서 원래 속도로 돌아간다',
        (tester) async {
      EventLog.instance.clearForTest();
      final fake = _FakeTts();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ttsChannel, fake.handle);
      final s = FeedbackService();
      await s.alert('left', 0.9, angleDegrees: mild);
      await tester.pump(const Duration(milliseconds: 300)); // 재생 중
      expect(fake.speaking, leftMild);
      await s.alert('left', 0.9, angleDegrees: 35, atEdge: true); // 빠른 상승
      await tester.pump(const Duration(milliseconds: 200));
      expect(fake.speaking, '즉시 3시 쪽으로, 가장자리');
      await tester.pump(const Duration(seconds: 2)); // 끝까지
      await s.alert('right', 0.9, angleDegrees: -mild); // 다음 발화
      await tester.pump(const Duration(milliseconds: 200));
      expect(fake.speaking, rightMild);
      expect(fake.rates, [closeTo(0.6, 1e-9), 0.5],
          reason: '빠른 상승 전에 0.6, 다음 발화 전에 0.5로 복귀');
      expect(fake.played, [leftMild, '즉시 3시 쪽으로, 가장자리', rightMild]);

      final lines = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .toList();
      final say = lines.where((m) => m['ev'] == 'say').toList();
      expect(say.map((m) => m['rate']), [null, closeTo(0.6, 1e-9), null]);
      final ends = lines.where((m) => m['ev'] == 'say.end').toList();
      final rapidEnd = ends.firstWhere((m) => m['text'] == '즉시 3시 쪽으로, 가장자리');
      expect(rapidEnd['rate'], closeTo(0.6, 1e-9));
      expect(rapidEnd['rateMs'], isA<int>());
      await tester.pump(const Duration(seconds: 2));
      final restoreEnd = EventLog.instance.earlyLines
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .lastWhere((m) => m['ev'] == 'say.end' && m['text'] == rightMild);
      expect(restoreEnd['rate'], 0.5);
      expect(restoreEnd['rateMs'], isA<int>());
      final first = ends.firstWhere((m) => m['text'] == leftMild);
      expect(first.containsKey('rate'), isFalse, reason: '속도를 안 바꾼 발화는 기록 그대로');
      await _disposeIn(tester, s);
    });
  });

  // T191(사용자 선택 (가), 2026-11-12): '차도 주의'를 3초 보류하고, 그사이
  // approach·위가 되면 취소한다(11/12 `logs/crosswalk log 2bccfa2.txt`).
  group('T191 차도 보류', () {
    const road = '차도 주의';
    final base = DateTime(2026, 11, 12, 13, 55, 23, 600);
    DateTime at(int ms) => base.add(Duration(milliseconds: ms));
    List<Map<String, dynamic>> lines(String ev) => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == ev)
        .toList();
    Iterable<Map<String, dynamic>> roadSays() =>
        lines('say').where((m) => m['text'] == road);

    late _FakeSched sched;
    late FeedbackService s;
    setUp(() {
      EventLog.instance.clearForTest();
      sched = _FakeSched(at(0));
      s = FeedbackService()
        ..clock = (() => sched.now)
        ..timerFactory = sched.create;
    });
    tearDown(() => s.dispose());

    test('기본값은 3초', () {
      expect(FeedbackService.roadDeferHold, const Duration(seconds: 3));
    });

    test('판정표: approach·위만 취소, none·crossed·hold는 아님', () {
      for (final c in ['approach', 'front', 'left', 'right']) {
        expect(FeedbackService.cancelsHeldRoad(c), isTrue, reason: c);
      }
      for (final c in ['none', 'crossed', 'hold', '']) {
        expect(FeedbackService.cancelsHeldRoad(c), isFalse, reason: c);
      }
    });

    test('바로 말하지 않고, 3초 동안 횡단보도가 안 나오면 말하고 진동한다', () async {
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.road]);
      expect(roadSays(), isEmpty);
      expect(lines('vib'), isEmpty);
      expect(lines('say.defer').single,
          allOf(containsPair('text', road), containsPair('why', 'road_wait')));
      expect(s.holdsRoad, isTrue);
      sched.advanceTo(at(2999));
      await pumpEventQueue();
      expect(roadSays(), isEmpty);
      sched.advanceTo(at(3000));
      await pumpEventQueue();
      expect(roadSays().single,
          allOf(containsPair('p', 0), containsPair('act', 'speakNow')));
      expect(lines('vib').single['kind'], 'road');
      expect(lines('say.cancel'), isEmpty);
      expect(s.holdsRoad, isFalse);
    });

    test('G: 설정 화면에 들어가 pauseGuidance면 보류 중인 차도를 말하지 않는다', () async {
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.road]);
      expect(s.holdsRoad, isTrue);
      sched.advanceTo(at(1000));
      await s.pauseGuidance();
      expect(s.holdsRoad, isFalse);
      expect(s.audioPolicy.pendingMessage, isNull);
      sched.advanceTo(at(6000));
      await pumpEventQueue();
      expect(roadSays(), isEmpty);
      expect(lines('vib').where((m) => m['kind'] == 'road'), isEmpty);
    });

    test('13:55:23.6 순서: 2.3초 뒤 approach면 취소하고 앞에 횡단보도만 남는다', () async {
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.road]);
      sched.advanceTo(at(2313));
      await s.alert('approach', 0.9);
      expect(
          lines('say.cancel').single,
          allOf(containsPair('text', road),
              containsPair('why', 'road_before_cw'),
              containsPair('to', 'approach'),
              containsPair('dt', 2313)));
      sched.advanceTo(at(6000));
      await pumpEventQueue();
      expect(roadSays(), isEmpty);
      expect(lines('vib').where((m) => m['kind'] == 'road'), isEmpty);
      expect(lines('say').map((m) => m['text']), contains('앞에 횡단보도'));
    });

    test('none에서 바로 위(진입)가 되어도 취소한다', () async {
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.road]);
      sched.advanceTo(at(2011));
      await s.alert('right', 0.9, angleDegrees: -10);
      expect(lines('say.cancel').single,
          allOf(containsPair('why', 'road_before_cw'), containsPair('to', 'right')));
      sched.advanceTo(at(6000));
      await pumpEventQueue();
      expect(roadSays(), isEmpty);
    });

    test('none·crossed는 취소하지 않는다', () async {
      await s.alert('crossed', 0.9);
      await s.surfaceAlert([SurfaceEvent.road]);
      sched.advanceTo(at(1000));
      await s.alert('none', 0.9);
      sched.advanceTo(at(3000));
      await pumpEventQueue();
      expect(roadSays(), hasLength(1));
      expect(lines('say.cancel'), isEmpty);
    });

    test('보류 중 또 차도가 오면 먼저 것의 시각을 지킨다(road_dup)', () async {
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.road]);
      sched.advanceTo(at(1000));
      await s.surfaceAlert([SurfaceEvent.road]);
      expect(lines('say.defer').map((m) => m['why']), ['road_wait', 'road_dup']);
      sched.advanceTo(at(3000));
      await pumpEventQueue();
      expect(roadSays(), hasLength(1));
      sched.advanceTo(at(6000));
      await pumpEventQueue();
      expect(roadSays(), hasLength(1), reason: '두 번째는 따로 예약하지 않는다');
    });

    test('차도와 선형 블록 위가 함께 나면 지금은 진동 없음, 3초 뒤 차도 진동만', () async {
      await s.alert('none', 0.9);
      await s.surfaceAlert([SurfaceEvent.road, SurfaceEvent.linearOn]);
      expect(lines('vib'), isEmpty);
      sched.advanceTo(at(3000));
      await pumpEventQueue();
      expect(lines('vib').map((m) => m['kind']), ['road']);
    });

    test('11/12 기록 12건 재생: 앞선 차도 6건 중 3건 취소, 진짜 차도는 3초 늦게', () async {
      // `logs/crosswalk log 2bccfa2.txt`: surf.ev road -> 다음 approach·위 state까지(ms).
      // null = 다음 횡단보도 상태까지 8초 넘음(R3 35.1s, R4 8.0s, R6 49.2s,
      // R9 33.1s, R10 13.0s, R11 48.1s).
      const gaps = <String, int?>{
        'R1': 5184, 'R2': 2011, 'R3': null, 'R4': 7991, 'R5': 2313,
        'R6': null, 'R7': 2361, 'R8': 3707, 'R9': null, 'R10': 13000,
        'R11': null, 'R12': 3738,
      };
      final cancelled = <String>[];
      final spokenAfter = <String, int>{};
      for (final e in gaps.entries) {
        EventLog.instance.clearForTest();
        final sc = _FakeSched(at(0));
        final f = FeedbackService()
          ..clock = (() => sc.now)
          ..timerFactory = sc.create;
        await f.alert('none', 0.9);
        await f.surfaceAlert([SurfaceEvent.road]);
        final g = e.value;
        if (g != null && g < 8000) {
          sc.advanceTo(at(g - 1));
          await pumpEventQueue();
          if (roadSays().isNotEmpty) spokenAfter[e.key] = 3000;
          sc.advanceTo(at(g));
          await f.alert('approach', 0.9);
        }
        sc.advanceTo(at(8000));
        await pumpEventQueue();
        if (lines('say.cancel').any((m) => m['why'] == 'road_before_cw')) {
          cancelled.add(e.key);
        } else {
          expect(roadSays(), hasLength(1), reason: e.key);
          spokenAfter[e.key] = 3000;
        }
        await f.dispose();
      }
      expect(cancelled, ['R2', 'R5', 'R7']);
      expect(spokenAfter.keys, hasLength(9));
    });

    group('T202 보류 끝 순간 분류기 원값', () {
      test('끝 순간 원값이 front면 앱 판정이 none이어도 취소(road_raw_on), 진동 없음', () async {
        await s.alert('none', 0.9);
        await s.surfaceAlert([SurfaceEvent.road]);
        sched.advanceTo(at(2900));
        s.noteClassifierBest('front');
        await s.alert('none', 0.9); // cw 게이트가 none으로 내린 상황
        expect(s.holdsRoad, isTrue, reason: '보류 중에는 원값으로 취소하지 않는다');
        sched.advanceTo(at(3000));
        await pumpEventQueue();
        expect(roadSays(), isEmpty);
        expect(lines('vib').where((m) => m['kind'] == 'road'), isEmpty);
        expect(
            lines('say.cancel').single,
            allOf(containsPair('text', road), containsPair('why', 'road_raw_on'),
                containsPair('to', 'front'), containsPair('dt', 3000)));
        expect(s.holdsRoad, isFalse);
      });

      test('left·right도 취소한다', () async {
        for (final c in ['left', 'right']) {
          EventLog.instance.clearForTest();
          final sc = _FakeSched(at(0));
          final f = FeedbackService()
            ..clock = (() => sc.now)
            ..timerFactory = sc.create;
          await f.alert('none', 0.9);
          await f.surfaceAlert([SurfaceEvent.road]);
          f.noteClassifierBest(c);
          sc.advanceTo(at(3000));
          await pumpEventQueue();
          expect(roadSays(), isEmpty, reason: c);
          expect(lines('say.cancel').single['why'], 'road_raw_on', reason: c);
          await f.dispose();
        }
      });

      test('보류 중 원값 front였다가 끝 순간 none이면 말한다 (11/11·11/22 진짜 차도 모양)', () async {
        await s.alert('none', 0.9);
        await s.surfaceAlert([SurfaceEvent.road]);
        sched.advanceTo(at(1000));
        s.noteClassifierBest('front');
        await s.alert('none', 0.9);
        sched.advanceTo(at(2000));
        s.noteClassifierBest('none');
        await s.alert('none', 0.9);
        sched.advanceTo(at(3000));
        await pumpEventQueue();
        expect(roadSays(), hasLength(1));
        expect(lines('vib').single['kind'], 'road');
        expect(lines('say.cancel'), isEmpty);
      });

      test('원값이 approach·crossed·없음이면 T191 그대로 말한다', () async {
        for (final c in ['approach', 'crossed', null]) {
          EventLog.instance.clearForTest();
          final sc = _FakeSched(at(0));
          final f = FeedbackService()
            ..clock = (() => sc.now)
            ..timerFactory = sc.create;
          await f.alert('none', 0.9);
          await f.surfaceAlert([SurfaceEvent.road]);
          f.noteClassifierBest(c);
          sc.advanceTo(at(3000));
          await pumpEventQueue();
          expect(roadSays(), hasLength(1), reason: '$c');
          expect(lines('say.cancel'), isEmpty, reason: '$c');
          await f.dispose();
        }
      });

      test('앱 판정 취소(road_before_cw)가 먼저다', () async {
        await s.alert('none', 0.9);
        await s.surfaceAlert([SurfaceEvent.road]);
        sched.advanceTo(at(1500));
        s.noteClassifierBest('front');
        await s.alert('front', 0.9);
        expect(lines('say.cancel').single['why'], 'road_before_cw');
        sched.advanceTo(at(3000));
        await pumpEventQueue();
        expect(lines('say.cancel'), hasLength(1));
        expect(roadSays(), isEmpty);
      });
    });
  });

  // T207 ①(사용자 승인 2026-11-25): 11/25 실기기 — 검색 목록 2번이 P1 예산을 다 써
  // '앞에 횡단보도'가 budget으로 버려졌다(train/field_1125/report.md 2절).
  group('무음 예산 예외 (T207 ①)', () {
    List<Map<String, dynamic>> says() => EventLog.instance.earlyLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['ev'] == 'say')
        .toList();

    // T236(Astra R3): 목적지 낭독(supersedes)이 진입·건넘을 끊거나 대기 슬롯에서 밀어내지 않는다.
    test('T236: 목적지 낭독은 재생 중·대기 중인 진입·건넘 안내를 끊지 않는다', () async {
      EventLog.instance.clearForTest();
      final ko = AppStrings.of(AppLanguage.ko);
      final s = FeedbackService();
      s.audioPolicy.markStarted(FeedbackPriority.p1,
          message: ko.enteredCrosswalkMessage);
      await s.announceRoute('2번 시청 300미터',
          userRequested: true, supersedes: true);
      final say = says().where((m) => m['text'] == '2번 시청 300미터').single;
      expect(say['act'], 'queue', reason: '진입 안내 재생 중이면 기다린다');
      expect(s.audioPolicy.activeMessage, ko.enteredCrosswalkMessage);

      final s2 = FeedbackService();
      s2.audioPolicy.markStarted(FeedbackPriority.p0);
      s2.audioPolicy.putPending(
          FeedbackPriority.p1, ko.crossedCrosswalkMessage, DateTime.now());
      await s2.announceRoute('3번 역 100미터', userRequested: true, supersedes: true);
      expect(s2.audioPolicy.pendingMessage, ko.crossedCrosswalkMessage,
          reason: '대기 중인 건넘 안내를 밀어내지 않는다');
    });

    testWidgets('예산이 가득해도 앞에 횡단보도·진입·건넜습니다·검색 목록은 말한다',
        (tester) async {
      EventLog.instance.clearForTest();
      final ko = AppStrings.of(AppLanguage.ko);
      final s = FeedbackService();
      // 다른 P1 안내로 예산을 채운다(끝난 지 2초 — 최소 간격 밖).
      final now = DateTime.now();
      s.audioPolicy.markStarted(FeedbackPriority.p1);
      s.audioPolicy.markFinished(FeedbackPriority.p1,
          now.subtract(const Duration(seconds: 25)),
          now.subtract(const Duration(seconds: 2)));
      await s.announceRoute('후문까지 650미터');
      await s.announceRoute('1번 평택대학교 660미터', userRequested: true);
      await s.alert('none', 0.9);
      await s.alert('approach', 0.9);
      await s.alert('front', 0.9);
      await s.alert('crossed', 0.9);
      final got = {for (final m in says()) m['text']: m['why']};
      expect(
          got.keys,
          containsAll([
            '1번 평택대학교 660미터',
            ko.approachAheadMessage,
            ko.enteredCrosswalkMessage,
            ko.crossedCrosswalkMessage,
          ]));
      expect(got['후문까지 650미터'], 'budget');
      expect(got['1번 평택대학교 660미터'], isNot('budget'));
      expect(got[ko.approachAheadMessage], isNot('budget'));
      expect(got[ko.enteredCrosswalkMessage], isNot('budget'));
      expect(got[ko.crossedCrosswalkMessage], isNot('budget'));
      await _disposeIn(tester, s);
    });
  });
}

/// T121: 대기 꺼내기 타이머를 정리한다. 최소 간격은 실제 시각으로 재므로 가짜 시계에서는
/// 대기가 다시 예약된다(위 (g) 주석) — 테스트 끝에 남은 타이머를 dispose로 끈다.
Future<void> _disposeIn(WidgetTester tester, FeedbackService s) async {
  unawaited(s.dispose());
  await tester.pump(const Duration(seconds: 1));
}

/// T121: flutter_tts-4.2.5 안드로이드(QUEUE_FLUSH + awaitSpeakCompletion)를 흉내 낸 가짜.
class _FakeTts {
  _FakeTts();

  static const stopLatency = Duration(milliseconds: 100);
  static const utterance = Duration(milliseconds: 1000);

  String? speaking;
  final played = <String>[];
  // T124: setSpeechRate로 받은 속도(순서대로).
  final rates = <double>[];
  final ignored = <String>[];
  int stopThrows = 0;
  Completer<int>? _pending;
  Timer? _done;

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'stop':
        // T192: 엔진 오류 흉내 — 남은 횟수만큼 stop이 throw한다.
        if (stopThrows > 0) {
          stopThrows--;
          throw PlatformException(code: 'stop', message: 'fake stop error');
        }
        // 플랫폼은 stop을 받는 즉시 적용하고, 응답만 늦게 돌아온다.
        _finish(0);
        await Future<void>.delayed(stopLatency);
        return 1;
      case 'speak':
        final args = call.arguments;
        final text = args is Map ? args['text'] as String : args as String;
        if (speaking != null) {
          ignored.add(text);
          return 0;
        }
        speaking = text;
        played.add(text);
        final c = Completer<int>();
        _pending = c;
        _done = Timer(utterance, () => _finish(1));
        return c.future;
      case 'setSpeechRate':
        rates.add((call.arguments as num).toDouble());
        return 1;
      default:
        return 1;
    }
  }

  void _finish(int value) {
    _done?.cancel();
    _done = null;
    final c = _pending;
    _pending = null;
    speaking = null;
    if (c != null && !c.isCompleted) c.complete(value);
  }
}
