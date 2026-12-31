// T253: 횡단 시작 문(CrossingStartGate)과 '건넘' 한 장 증거(CrossingHold).
// 12/26 실기기 기록 구간을 넣어 파이썬 재생(train/t253_fixture.py)과 같은지 확인한다.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/localization/app_strings.dart';
import 'package:crosswalk_app/services/crossing_hold.dart';
import 'package:crosswalk_app/services/crossing_start_gate.dart';
import 'package:crosswalk_app/services/direction_resolver.dart';
import 'package:crosswalk_app/services/feedback_service.dart';
import 'package:crosswalk_app/services/stillness_detector.dart';
import 'package:crosswalk_app/services/vehicle_approach.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hold = CrossingHold.holdLabel;
  final strings = AppStrings.of(AppLanguage.ko);
  final t0 = DateTime(2026, 12, 26, 17, 26);
  DateTime at(num ms) => t0.add(Duration(milliseconds: ms.round()));

  group('판정표', () {
    String gate(String label,
            {String current = 'approach', double score = 1, double? motion = 2}) =>
        CrossingStartGate()
            .apply(label,
                current: current, score: score, motion: motion, now: t0)
            .label;

    test('기준은 위 점수 0.95, 흔들림 1.0(사용자 승인 2026-12-27)', () {
      expect(CrossingStartGate.minScore, 0.95);
      expect(CrossingStartGate.minMotion, 1.0);
    });

    test('T280: 발밑에 횡단보도가 안 보이면 2초까지 기다린다', () {
      String run(List<(int, double, double?)> steps) {
        final g = CrossingStartGate();
        return [
          for (final (ms, score, foot) in steps)
            g.apply('front',
                current: 'approach', score: score, motion: 2, foot: foot,
                now: at(ms)).label == 'front' ? '1' : '0'
        ].join();
      }

      expect(run([(0, 1, .5)]), '1');
      expect(run([(0, 1, null)]), '1', reason: '노면 안내가 꺼짐');
      expect(run([(0, 1, 0), (600, 1, .9)]), '01', reason: '보이면 바로');
      expect(run([(0, 1, 0), (900, 1, 0), (1500, .9, 0), (1800, 1, 0), (2100, 1, 0)]),
          '00001', reason: '모델이 못 알아보는 횡단보도에서 막아 두지 않는다');
      expect(run([(0, 1, 0), (1500, 1, 0), (3000, 1, 0), (4500, 1, 0)]), '0000',
          reason: '1초 넘게 끊기면 처음부터');
    });

    test('둘 다 넘어야 시작, 하나라도 모자라면 approach', () {
      for (final on in ['front', 'left', 'right']) {
        expect(gate(on, score: .95, motion: 1), on);
        expect(gate(on, score: .94), 'approach');
        expect(gate(on, motion: .99), 'approach');
      }
    });

    test('none·crossed 뒤의 위도 같은 문을 지난다', () {
      for (final c in ['none', 'crossed', 'unjudged']) {
        expect(gate('front', current: c, motion: .5), 'approach');
      }
    });

    test('이미 건너는 중(위·hold)이면 멈추거나 점수가 낮아도 그대로', () {
      for (final c in ['front', 'left', 'right', hold]) {
        expect(gate('left', current: c, score: .6, motion: .05), 'left');
      }
    });

    test('위가 아닌 라벨은 그대로', () {
      for (final l in ['none', 'approach', 'crossed']) {
        expect(gate(l, score: 0, motion: 0), l);
      }
    });

    test('흔들림 값이 없으면 점수만 본다', () {
      expect(gate('front', score: .95, motion: null), 'front');
      expect(gate('front', score: .94, motion: null), 'approach');
    });

    test('센서 표본이 1초보다 오래되면 흔들림 값이 없다', () {
      final s = StillnessDetector();
      expect(s.motionAt(t0), isNull);
      for (var i = 0; i < 10; i++) {
        s.add(0, 0, i.isEven ? 12 : 7.6, at(i * 66));
      }
      expect(s.motionAt(at(600)), greaterThan(1));
      expect(s.motionAt(at(9 * 66 + 1001)), isNull);
    });
  });

  test('기록: 막힌 까닭과 값, 막힌 줄은 1초에 한 번, 시작은 바로', () {
    final g = CrossingStartGate();
    Map<String, Object?>? log(int ms, double score, double? motion) => g
        .apply('front',
            current: 'approach', score: score, motion: motion, now: at(ms))
        .log;
    expect(log(0, .7, .4), {
      'act': 'wait', 'why': 'score,motion', 'score': .7, 'mot': .4, 'from': 'front' //
    });
    expect(log(250, .99, .4), isNull);
    expect(log(1000, .99, .4)!['why'], 'motion');
    expect(log(2000, .9, 2)!['why'], 'score');
    expect(log(2250, .99, 2)!['act'], 'start');
    expect(log(2500, .5, null), {
      'act': 'wait', 'why': 'score', 'score': .5, 'mot': null, 'from': 'front' //
    });
  });

  group('T260 되돌리기', () {
    // 0초에 시작한 뒤, (초, 흔들림)마다 물어 되돌린 초를 돌려준다.
    double? undoAt(List<(double, double?)> motions, {String current = 'front'}) {
      final g = CrossingStartGate();
      g.apply('front', current: 'approach', score: 1, motion: 2, now: at(0));
      expect(g.shouldUndo(current: 'approach', motion: 2, now: at(0)), isFalse);
      for (final (s, m) in motions) {
        if (g.shouldUndo(current: current, motion: m, now: at(s * 1000))) {
          return s;
        }
      }
      return null;
    }

    test('0.3 미만이 2초 이어지면 되돌린다(hold에서도)', () {
      const still = [(1.0, .2), (2.0, .1), (2.9, .1), (3.0, .1), (4.0, .1)];
      expect(undoAt(still), 3.0);
      expect(undoAt(still, current: hold), 3.0);
    });

    test('걷는 중·짧은 멈춤·값 없음·15초 뒤에는 되돌리지 않는다', () {
      expect(undoAt([for (var s = 1; s < 15; s++) (s * 1.0, .3)]), isNull);
      expect(undoAt([(1, .1), (2, .1), (2.5, .5), (3, .1), (4, .1)]), isNull);
      expect(undoAt([(1, .1), (2, null), (3, .1), (4, .1)]), isNull);
      expect(undoAt([(14, .1), (15.5, .1), (17, .1), (19, .1)]), isNull);
    });

    test('이미 횡단이 끝났으면 되돌리지 않는다', () {
      expect(undoAt([(1, .1), (2, .1), (4, .1)], current: 'crossed'), isNull);
    });
  });

  group("CrossingHold '건넘' 한 장 증거", () {
    CrossingHold started() {
      final h = CrossingHold();
      h.apply('approach', 'front', at(0));
      expect(h.apply('front', 'none', at(1000)), hold);
      return h;
    }

    test('2장이면 첫 장부터 3초 뒤 crossed', () {
      final h = started();
      h.noteCrossedRaw(.5, at(1500));
      h.noteCrossedRaw(.9, at(2000));
      expect(h.apply(hold, 'none', at(4400)), hold);
      expect(h.apply(hold, 'none', at(4500)), 'crossed');
      expect(h.endedByCrossedRaw, isTrue);
      expect(h.isHolding, isFalse);
      expect(h.onSince, isNull);
      expect(h.apply('crossed', 'none', at(4750)), 'none');
      expect(h.endedByCrossedRaw, isFalse);
    });

    test('1장이거나 0.5 미만이거나 hold 1초보다 전이면 10초 뒤 말없이 끝', () {
      for (final notes in [
        [(1500, .9)],
        [(1500, .49), (2000, .49), (2500, .49)],
        [(-100, .9), (-50, .9), (1500, .9)],
      ]) {
        final h = started();
        for (final (ms, p) in notes) {
          h.noteCrossedRaw(p, at(ms));
        }
        expect(h.apply(hold, 'none', at(10900)), hold, reason: '$notes');
        expect(h.apply(hold, 'none', at(11000)), 'none', reason: '$notes');
      }
    });

    test('증거가 있어도 3초 안에 위가 다시 보이면 계속 횡단', () {
      final h = started();
      h.noteCrossedRaw(.9, at(1100));
      h.noteCrossedRaw(.9, at(1300));
      expect(h.apply(hold, 'left', at(3900)), 'left');
      expect(h.apply('left', 'left', at(4500)), 'left');
    });
  });

  group('안내 연결', () {
    test('연석 대기: 방향 말·횡단 상태 없음, 차량 확인은 켜짐', () {
      final f = FeedbackService();
      final g = CrossingStartGate();
      final v = VehicleMode();
      var state = 'none';
      for (var ms = 0; ms < 60000; ms += 250) {
        final label = g
            .apply(ms % 2000 < 1000 ? 'left' : 'front',
                current: state, score: .99, motion: .7, now: at(ms))
            .label;
        final phase = f.decidePhaseMessage(state, label, at(ms));
        expect(phase, ms == 0 ? strings.approachAheadMessage : isNull);
        expect(f.decideMessage(label, 40, at(ms)), isNull);
        expect(f.decideRecoveryMessage(state, label, at(ms)), isNull);
        state = label;
        v.update(state, at(ms));
        expect(v.active, isTrue);
      }
      expect(state, 'approach');
    });

    test('alert까지 가도 대기는 onCrosswalk가 아니고 진동 박자가 없다', () async {
      final f = FeedbackService();
      await f.alert('approach', .99, angleDegrees: 40);
      expect(f.onCrosswalk, isFalse);
      expect(f.directionTimer.active, isFalse);
    });

    test('횡단 시작 뒤 멈춰도(흔들림 0.1) 방향 안내를 계속한다', () {
      final f = FeedbackService();
      final g = CrossingStartGate();
      final h = CrossingHold();
      String step(String cur, String label, double motion, int ms) => h.apply(
          cur,
          g
              .apply(label,
                  current: cur, score: .99, motion: motion, now: at(ms))
              .label,
          at(ms));
      var state = step('approach', 'front', 1.5, 0);
      expect(state, 'front');
      for (var ms = 250; ms <= 20000; ms += 250) {
        state = step(state, 'left', .1, ms);
        expect(state, 'left');
      }
      expect(f.decideMessage(state, 40, at(20250)), isNotNull);
      // 줄무늬가 잠깐 끊겨 hold였다가 돌아와도 흔들림을 다시 묻지 않는다.
      state = step(state, 'none', .1, 20500);
      expect(state, hold);
      expect(step(state, 'right', .1, 21000), 'right');
    });
  });

  group('12/26 기록 = 파이썬 재생', () {
    final segs = jsonDecode(
        File('test/fixtures/t253_1226.json').readAsStringSync()) as List;
    for (final s in segs.cast<Map<String, dynamic>>()) {
      test('${s['name']} ${s['start']}', () {
        final f = FeedbackService();
        final g = CrossingStartGate();
        final h = CrossingHold();
        var state = 'none', spoken = 'none';
        final entry = <int>[], crossed = <int>[], ahead = <int>[];
        final crossing = <List<int>>[];
        int? on;
        for (final fr in (s['frames'] as List).cast<List>()) {
          final ms = fr[0] as int, now = at(ms);
          final avg = fr[3] as List;
          if (fr[1] == 'crossed') h.noteCrossedBest(now);
          h.noteCrossedRaw((fr[4] as num).toDouble(), now);
          if (fr[2] == 0) continue; // 기준 미달 = 무판정
          final label = g
              .apply(fr[1] as String,
                  current: state,
                  score: (avg[2] + avg[3] + avg[4] as num).toDouble(),
                  motion: (fr[5] as num).toDouble(),
                  now: now)
              .label;
          state = h.apply(state, label, now);
          final busy = state == hold || DirectionResolver.isOnCrosswalk(state);
          if (busy) {
            on ??= ms;
          } else if (on != null) {
            crossing.add([on, ms]);
            on = null;
          }
          if (state == hold) continue; // camera_screen은 hold에서 alert를 안 부름
          final said = f.decidePhaseMessage(spoken, state, now);
          if (said == strings.enteredCrosswalkMessage) entry.add(ms);
          if (said == strings.crossedCrosswalkMessage) crossed.add(ms);
          if (said == strings.approachAheadMessage) ahead.add(ms);
          spoken = state;
        }
        expect(entry, s['entry']);
        expect(crossed, s['crossed']);
        expect(ahead, s['ahead']);
        expect(crossing, s['crossing']);
        expect(on, isNull);
        // 옛 규칙은 연석 대기에서도 진입을 말했다(자료가 문제 장면인지 확인).
        if (s['name'] == 'curb_wait') expect(s['oldEntry'], hasLength(2));
      });
    }
  });
}
