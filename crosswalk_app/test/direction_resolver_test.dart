import 'package:crosswalk_app/services/crossing_hold.dart';
import 'package:crosswalk_app/services/direction_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

// T87: 방향은 각도 모델이 정한다. 근거(누수 없는 CV, front/left/right 445장):
// 분류기 84.5% vs 각도만(|a|<15 → front) 94.4%.
void main() {
  const t = DirectionResolver.deviationAngleDegrees;

  group('DirectionResolver.resolve (T87 판정표)', () {
    test('none/approach는 각도와 무관하게 그대로', () {
      for (final label in ['none', 'approach']) {
        for (final a in <double?>[null, 40, -40, 0]) {
          expect(DirectionResolver.resolve(label, a), label,
              reason: '$label/$a');
        }
      }
    });

    test('횡단보도 위인데 각도가 없으면 분류기 방향 그대로', () {
      for (final label in ['front', 'left', 'right']) {
        expect(DirectionResolver.resolve(label, null), label, reason: label);
      }
    });

    test('|각도| < 10 이면(직전 이탈 아님) 분류기가 뭐라 했든 front', () {
      // 실기기 #29: 직진인데 "오른쪽으로 틀어짐", 각도 2 -> front.
      // T103: 기준 15 -> 12. T160: 12 -> 8.5(T159 CV 문턱). T162: 8.5 -> 10.
      expect(t, 10.0);
      for (final label in ['front', 'left', 'right']) {
        for (final a in <double>[0, 2, -2, 6.9, -6.9, 9.9, -9.9]) {
          expect(DirectionResolver.resolve(label, a), 'front',
              reason: '$label/$a');
        }
      }
    });

    test('각도 >= +10 이면 left(오른쪽으로 가라), <= -10 이면 right', () {
      for (final label in ['front', 'left', 'right']) {
        expect(DirectionResolver.resolve(label, t), 'left', reason: label);
        expect(DirectionResolver.resolve(label, 40), 'left', reason: label);
        expect(DirectionResolver.resolve(label, -t), 'right', reason: label);
        expect(DirectionResolver.resolve(label, -40), 'right', reason: label);
      }
    });

    test('실기기 #14: 분류기 right인데 각도 +40 -> left', () {
      expect(DirectionResolver.resolve('right', 40), 'left');
    });

    test('실기기 #11/#24: 분류기 front인데 각도 +18/+22 -> left', () {
      expect(DirectionResolver.resolve('front', 18), 'left');
      expect(DirectionResolver.resolve('front', 22), 'left');
    });
  });

  test('isOnCrosswalk', () {
    for (final l in ['front', 'left', 'right']) {
      expect(DirectionResolver.isOnCrosswalk(l), isTrue);
    }
    for (final l in ['none', 'approach', 'nocall', 'error']) {
      expect(DirectionResolver.isOnCrosswalk(l), isFalse);
    }
  });

  // T98: 끝이면 각도와 무관하게 중앙 쪽으로 (사용자 최종 목표, 2026-09-19).
  // T146: 끝 규칙(T98/T100/T137/T143의 ±20 고정·'이미 틀었음' 12~25·상한 25/21)을
  // 보정각 c = 각도 ± 20으로 바꿨다. 단계도 |c|로 정한다.
  group('DirectionResolver T146 끝 판정 떨림 방지 (B: 들어갈 때 1.0 / 나올 때 0.8)', () {
    test('상수: 나올 때 0.8 < 들어갈 때 1.0', () {
      expect(DirectionResolver.edgePosition, 1.0);
      expect(DirectionResolver.edgeExitPosition, 0.8);
    });

    test('끝이 아니었으면 |p| >= 1.0부터 끝', () {
      expect(DirectionResolver.edgeSide(null), 0);
      expect(DirectionResolver.edgeSide(0), 0);
      expect(DirectionResolver.edgeSide(-0.99), 0);
      expect(DirectionResolver.edgeSide(0.99), 0);
      expect(DirectionResolver.edgeSide(-1.0), -1);
      expect(DirectionResolver.edgeSide(1.0), 1);
      expect(DirectionResolver.edgeSide(-2), -1);
    });

    test('이미 끝이면 |p| >= 0.8인 동안 유지, 밑으로 오면 끝 아님', () {
      expect(DirectionResolver.edgeSide(-0.85, previousSide: -1), -1);
      expect(DirectionResolver.edgeSide(-0.8, previousSide: -1), -1);
      expect(DirectionResolver.edgeSide(-0.79, previousSide: -1), 0);
      expect(DirectionResolver.edgeSide(0.9, previousSide: 1), 1);
      expect(DirectionResolver.edgeSide(0.79, previousSide: 1), 0);
      // 반대쪽 끝의 유지 기준은 이어받지 않는다.
      expect(DirectionResolver.edgeSide(0.9, previousSide: -1), 0);
      expect(DirectionResolver.edgeSide(null, previousSide: -1), 0);
    });

    test('pos 0.9 근처 흔들림(10/28 서 있음 −1.04±0.24)에서 끝이 유지된다', () {
      var side = 0;
      final seq = <double>[-1.05, -0.92, -0.88, -1.1, -0.95, -0.83, -0.9, -1.2];
      final out = <int>[];
      for (final p in seq) {
        side = DirectionResolver.edgeSide(p, previousSide: side);
        out.add(side);
      }
      expect(out, everyElement(-1));
      // 종전(1.0 하나)이었다면 5번 끝을 벗어났다.
      expect(seq.where((p) => p > -1.0).length, 5);
    });
  });

  group('DirectionResolver T146 보정각 c (A)', () {
    const s = DirectionResolver.edgeSteerDegrees;
    test('끝이면 중앙 쪽으로 20° 옮긴다: 왼쪽 끝 a+20, 오른쪽 끝 a−20', () {
      expect(s, 20.0);
      expect(DirectionResolver.correctedAngle(5, 0), 5);
      expect(DirectionResolver.correctedAngle(null, 0), isNull);
      expect(DirectionResolver.correctedAngle(5, -1), 25);
      expect(DirectionResolver.correctedAngle(-5, 1), -25);
      expect(DirectionResolver.correctedAngle(null, -1), s);
      expect(DirectionResolver.correctedAngle(null, 1), -s);
    });

    test('왼쪽 끝: 직진·바깥쪽은 left(오른쪽으로), 중앙 쪽 8~32°는 front(이미 틀었음)', () {
      String r(double? a, [String? prev]) =>
          DirectionResolver.resolve('front', a, edgeSide: -1, previous: prev);
      expect(r(null), 'left');
      expect(r(0), 'left'); // c = 20
      expect(r(30), 'left'); // 바깥쪽
      expect(r(-7.9), 'left'); // c = 12.1
      expect(r(-8.1), 'front'); // c = 11.9 — 이미 틀었음
      expect(r(-25), 'front'); // 종전 상한 25도 여기서는 front
      expect(r(-31.9), 'front'); // c = -11.9
      expect(r(-32.1), 'right'); // c = -12.1 — 지나치게 돎(종전 25.1부터)
    });

    test('오른쪽 끝은 좌우 대칭', () {
      String r(double? a) =>
          DirectionResolver.resolve('left', a, edgeSide: 1, previous: 'front');
      expect(r(null), 'right');
      expect(r(0), 'right');
      expect(r(8.1), 'front');
      expect(r(31.9), 'front');
      expect(r(32.1), 'left');
    });

    test('끝에서도 T103 떨림 방지(진입 12 / 유지 9)가 c에 걸린다', () {
      // 왼쪽 끝 left 유지: c >= 9 (a >= -11)
      expect(
          DirectionResolver.resolve('left', -10.9,
              edgeSide: -1, previous: 'left'),
          'left');
      expect(
          DirectionResolver.resolve('left', -11.1,
              edgeSide: -1, previous: 'left'),
          'front');
      // 이미 틀었음(front)에서 반대 방향은 c <= -12 (a <= -32)부터
      expect(
          DirectionResolver.resolve('front', -30,
              edgeSide: -1, previous: 'front'),
          'front');
    });

    test('isEdge: 끝 + 중앙 쪽 이탈·front는 끝 문구, 반대 방향은 일반 문구', () {
      expect(DirectionResolver.isEdge('left', -1), isTrue);
      expect(DirectionResolver.isEdge('front', -1), isTrue);
      expect(DirectionResolver.isEdge('right', -1), isFalse);
      expect(DirectionResolver.isEdge('right', 1), isTrue);
      expect(DirectionResolver.isEdge('front', 1), isTrue);
      expect(DirectionResolver.isEdge('left', 1), isFalse);
      expect(DirectionResolver.isEdge('left', 0), isFalse);
      expect(DirectionResolver.isEdge('front', 0), isFalse);
      expect(DirectionResolver.isEdge('none', -1), isFalse);
    });

    test('edgeSteerClass: 왼쪽 끝 left, 오른쪽 끝 right, 그 외 null', () {
      expect(DirectionResolver.edgeSteerClass(-1), 'left');
      expect(DirectionResolver.edgeSteerClass(1), 'right');
      expect(DirectionResolver.edgeSteerClass(0), isNull);
    });

    test('none/approach에는 끝 보정을 적용하지 않는다', () {
      for (final label in ['none', 'approach']) {
        expect(DirectionResolver.resolve(label, 0, edgeSide: -1), label);
        expect(DirectionResolver.resolve(label, null, edgeSide: 1), label);
      }
    });
  });

  // T146 ②: 끝 보정을 |p| 0.5→1.0에서 0→20° 선형(끝 판정과 무관).
  group('DirectionResolver T146 끝 보정 경사 (|p| 0.5→1.0)', () {
    test('상수: 0.5부터 커져 1.0에서 20', () {
      expect(DirectionResolver.edgeRampStartPosition, 0.5);
    });

    test('pos 0.9에서 보정각은 중간값(16°), 0.75에서 10°', () {
      expect(DirectionResolver.edgeShiftDegrees(-0.9, -1), closeTo(16, 1e-9));
      expect(DirectionResolver.edgeShiftDegrees(0.9, 1), closeTo(-16, 1e-9));
      expect(DirectionResolver.edgeShiftDegrees(-0.75, 0), closeTo(10, 1e-9));
      expect(DirectionResolver.correctedAngle(-15, -1, position: -0.9),
          closeTo(1, 1e-9));
    });

    test('|p| <= 0.5는 0, >= 1.0은 20, 위치가 없으면 끝 판정으로 ±20/0', () {
      expect(DirectionResolver.edgeShiftDegrees(0, 0), 0);
      expect(DirectionResolver.edgeShiftDegrees(-0.5, 0), 0);
      expect(DirectionResolver.edgeShiftDegrees(-1.0, -1), 20);
      expect(DirectionResolver.edgeShiftDegrees(1.7, 1), -20);
      expect(DirectionResolver.edgeShiftDegrees(null, -1), 20);
      expect(DirectionResolver.edgeShiftDegrees(null, 0), 0);
    });

    test('이미 틀었음(중앙 쪽 15°)인 채 끝 경계(0.8)를 넘어도 반대 방향 R0가 안 나온다', () {
      // 왼쪽 끝 −1.1에서 중앙 쪽으로 15° 틀고(a = −15) 중앙 쪽으로 걸어간다.
      // T160: 끝을 벗어나면 문턱이 8.5라 −0.62(c = −10.2)에서는 right가 나온다
      // (종전 12면 front) — 그래서 −0.7까지만 본다. 아래 별도 확인.
      var side = 0;
      var label = 'front';
      final out = <String>[];
      for (final p in <double>[-1.1, -0.95, -0.85, -0.79, -0.7]) {
        side = DirectionResolver.edgeSide(p, previousSide: side);
        label = DirectionResolver.resolve('front', -15,
            edgeSide: side, position: p, previous: label);
        out.add(label);
      }
      expect(out, everyElement('front'));
      // 계단(위치 없이 끝 판정만)이면 끝을 벗어나는 −0.79에서 바로 right(왼쪽으로)였다.
      expect(DirectionResolver.resolve('front', -15, edgeSide: 0), 'right');
      // T160: 끝 아님 + c = −10.2(<= −8.5)면 right.
      expect(
          DirectionResolver.resolve('front', -15,
              edgeSide: 0, position: -0.62, previous: 'front'),
          'right');
    });

    test('중앙 가까이(0.5 이하)까지 그 각도로 오면 그때 직진 쪽 안내(right)', () {
      expect(
          DirectionResolver.resolve('front', -15,
              edgeSide: 0, position: -0.5, previous: 'front'),
          'right');
    });
  });

  group('DirectionResolver.deviationLevel (T162: 약 0 / 강 2, 경계 35, 내려갈 때 32)', () {
    int lv(double? c, [int? prev]) =>
        DirectionResolver.deviationLevel(c, previous: prev);

    test('상수: 35 / 35 / 떨림 방지 3', () {
      expect(DirectionResolver.level1Degrees, 35.0);
      expect(DirectionResolver.level2Degrees, 35.0);
      expect(DirectionResolver.levelHysteresisDegrees, 3.0);
    });

    test('올라갈 때는 35에서 바로 2(강)', () {
      expect(lv(null), 0);
      expect(lv(10), 0);
      expect(lv(29), 0); // T160에서는 강
      expect(lv(34.9), 0);
      expect(lv(35), 2);
      expect(lv(-35), 2);
      expect(lv(-45), 2);
      expect(lv(36, 0), 2);
    });

    test('단계 1은 나오지 않는다(어떤 각도·직전 단계에서도)', () {
      for (var c = -60.0; c <= 60.0; c += 0.5) {
        for (final prev in <int?>[null, 0, 2]) {
          expect(lv(c, prev), isNot(1), reason: 'c=$c prev=$prev');
        }
      }
    });

    test('내려갈 때는 32 밑으로 와야 2 → 0으로 바로', () {
      expect(lv(32, 2), 2);
      expect(lv(-32, 2), 2);
      expect(lv(31.9, 2), 0);
      expect(lv(31.9, 0), 0);
      expect(lv(10, 2), 0);
    });

    // 사용자 기대: 크게 이탈한 뒤 직진 쪽으로 돌면 박자가 느려진다(T160: 2 → 0).
    test('큰 이탈 → 직진 쪽으로 돌면 2→0→직진으로 내려간다', () {
      int? prev;
      String label = 'left';
      final levels = <int>[];
      final labels = <String>[];
      for (final a in <double>[40, 36, 33, 30, 16, 10, 7.5, 6.5]) {
        label = DirectionResolver.resolve('left', a, previous: label);
        labels.add(label);
        if (label == 'left') {
          prev = DirectionResolver.deviationLevel(a, previous: prev);
          levels.add(prev);
        }
      }
      expect(levels, [2, 2, 2, 0, 0, 0, 0]); // 33 >= 32라 2 유지, 7.5 >= 7 유지
      expect(labels.last, 'front');
    });

    test('끝에서 중앙 쪽으로 돌면 2→0→이미 틀었음으로 내려간다 (D8·D10 유형, T160)', () {
      // 왼쪽 끝, 바깥쪽 +20°에서 중앙 쪽으로 −13°까지 돈다.
      int? prev;
      String label = 'front';
      final trace = <String>[];
      for (final a in <double>[20, 13, 8, 2, -2, -6, -10, -13]) {
        label = DirectionResolver.resolve('left', a,
            edgeSide: -1, previous: label);
        final c = DirectionResolver.correctedAngle(a, -1);
        if (label == 'left') {
          prev = DirectionResolver.deviationLevel(c, previous: prev);
          trace.add('L$prev');
        } else {
          prev = null;
          trace.add(DirectionResolver.isEdge(label, -1) ? 'TL' : label);
        }
      }
      // c 40, 33(>=32), 28, 22, 18, 14, 10, 7 — T162 경계 35/32.
      expect(trace, ['L2', 'L2', 'L0', 'L0', 'L0', 'L0', 'L0', 'TL']);
    });

    test('강 경계(35) 근처에서 ±3° 흔들려도 단계가 깜빡이지 않는다', () {
      // T160: 경계가 하나라 떨림 방지가 없으면 0/2가 번갈아 나온다. T162: 35/32.
      final cs = <double>[36, 34, 33.2, 35.6, 32.5, 34.8, 36.4, 33.9, 32.1, 35.2];
      int? prev;
      final levels = <int>[];
      for (final c in cs) {
        prev = DirectionResolver.deviationLevel(c, previous: prev);
        levels.add(prev);
      }
      expect(levels, everyElement(2));
      // 떨림 방지 없이(직전 단계 없이) 매번 정하면 6번 바뀐다.
      final naive = cs.map((c) => DirectionResolver.deviationLevel(c)).toList();
      var changes = 0;
      for (var i = 1; i < naive.length; i++) {
        if (naive[i] != naive[i - 1]) changes++;
      }
      expect(changes, 6);
    });

    test('서 있지 않은 아래쪽 시작(18)에서는 20을 넘을 때까지 0을 유지', () {
      int? prev;
      final levels = <int>[];
      for (final c in <double>[18, 19.5, 18.8, 19.9]) {
        prev = DirectionResolver.deviationLevel(c, previous: prev);
        levels.add(prev);
      }
      expect(levels, everyElement(0));
    });
  });

  group('DirectionResolver T164 L1: 단계 각 = min(|평활각|, |c|), 방향은 c', () {
    int lv(double? c, [int? prev]) =>
        DirectionResolver.deviationLevel(c, previous: prev);

    test('(a) 평활각 25, 왼쪽 끝 보정으로 c 45 → 단계 0, 방향은 c 부호(left)', () {
      final c = DirectionResolver.correctedAngle(25, -1, position: -1.2)!;
      expect(c, 45);
      expect(DirectionResolver.resolve('front', 25, edgeSide: -1, position: -1.2),
          'left');
      final s = DirectionResolver.stageAngle(25, c)!;
      expect(s, 25);
      expect(lv(s), 0);
      // 종전(|c|)이면 강이었다.
      expect(lv(c), 2);
    });

    test('(a) 부호는 c를 따른다 — 평활각 −8, 끝 보정 +20 → c +12, 단계 각 +8', () {
      final c = DirectionResolver.correctedAngle(-8, -1, position: -1.2)!;
      expect(c, 12);
      expect(DirectionResolver.stageAngle(-8, c), 8);
      // 오른쪽 끝 대칭
      expect(DirectionResolver.stageAngle(8, -12), -8);
    });

    test('(b) 평활각 38, c 38(보정 없음) → 단계 2', () {
      final c = DirectionResolver.correctedAngle(38, 0, position: 0.2)!;
      expect(c, 38);
      expect(DirectionResolver.stageAngle(38, c), 38);
      expect(lv(DirectionResolver.stageAngle(38, c)), 2);
      expect(lv(DirectionResolver.stageAngle(-38, -38)), 2);
    });

    test('(c) 평활각 38, 보정이 반대라 c 20 → 단계 0 (보정은 내리기만)', () {
      final c = DirectionResolver.correctedAngle(38, 0, position: 0.95)!;
      expect(c, closeTo(20, 1e-9));
      final s = DirectionResolver.stageAngle(38, c)!;
      expect(s, closeTo(20, 1e-9));
      expect(lv(s), 0);
    });

    test('(d) 하강 32 유지: 강 뒤 단계 각 33이면 2, 31이면 0', () {
      var prev = lv(DirectionResolver.stageAngle(38, 40));
      expect(prev, 2);
      prev = lv(DirectionResolver.stageAngle(33, 45), prev);
      expect(prev, 2);
      prev = lv(DirectionResolver.stageAngle(31, 45), prev);
      expect(prev, 0);
      // 다시 오를 때는 35
      expect(lv(DirectionResolver.stageAngle(34, 45), prev), 0);
      expect(lv(DirectionResolver.stageAngle(35, 45), prev), 2);
    });

    test('c 없음 → null, 평활각 없음·c 0(서 있음 미룸) → c 그대로', () {
      expect(DirectionResolver.stageAngle(25, null), isNull);
      expect(DirectionResolver.stageAngle(null, 40), 40);
      expect(DirectionResolver.stageAngle(30, 0.0), 0.0);
    });
  });

  group('T164 2단계: 복귀 효과음 뒤 재이탈 확인 (8초, |평활각| 20)', () {
    final tr = DateTime(2026, 11, 5, 12);
    DateTime at(int ms) => tr.add(Duration(milliseconds: ms));

    test('상수: 8초 / 20°', () {
      expect(DirectionResolver.recoveryRecheckWindow, const Duration(seconds: 8));
      expect(DirectionResolver.recoveryEnterDegrees, 20.0);
    });

    test('(a) 효과음 뒤 3초, a 12·c 22 → front 유지', () {
      final w = RecoveryRecheck()..onChime(tr);
      final rc = w.isActive(at(3000), edgeSide: 0);
      expect(rc, isTrue);
      // 위치 보정 +10(p −0.75) → c 22. 창 밖이면 left였다.
      expect(DirectionResolver.correctedAngle(12, 0, position: -0.75), 22);
      expect(
          DirectionResolver.resolve('front', 12,
              position: -0.75, previous: 'front'),
          'left');
      expect(
          DirectionResolver.resolve('front', 12,
              position: -0.75, previous: 'front', recheck: rc),
          'front');
    });

    test('(b) 효과음 뒤 3초, a 24 → 이탈 진입 (부호 = a)', () {
      final w = RecoveryRecheck()..onChime(tr);
      final rc = w.isActive(at(3000), edgeSide: 0);
      expect(DirectionResolver.resolve('front', 24, previous: 'front', recheck: rc),
          'left');
      expect(DirectionResolver.resolve('front', -24, previous: 'front', recheck: rc),
          'right');
      // 위치 보정이 반대여도(c = 24 − 10 = 14) a로 판정
      expect(
          DirectionResolver.resolve('front', 24,
              position: 0.75, previous: 'front', recheck: rc),
          'left');
      expect(DirectionResolver.resolve('front', 19.9, previous: 'front', recheck: rc),
          'front');
      expect(DirectionResolver.resolve('front', null, previous: 'front', recheck: rc),
          'front');
    });

    test('(c) 효과음 뒤 9초, a 12 → 지금 규칙대로 이탈', () {
      final w = RecoveryRecheck()..onChime(tr);
      final rc = w.isActive(at(9000), edgeSide: 0);
      expect(rc, isFalse);
      expect(DirectionResolver.resolve('front', 12, previous: 'front', recheck: rc),
          'left');
      // 8초 정각에 닫힌다
      final w2 = RecoveryRecheck()..onChime(tr);
      expect(w2.isActive(at(7999), edgeSide: 0), isTrue);
      expect(w2.isActive(at(8000), edgeSide: 0), isFalse);
    });

    test('(d) 효과음을 부르지 않으면(drop) 창 없음', () {
      final w = RecoveryRecheck();
      expect(w.isActive(at(1000), edgeSide: 0), isFalse);
      expect(w.remainingMs(at(1000)), isNull);
    });

    test('(e) 창 안에서 끝 진입 → 창 닫힘(끝이 풀려도 다시 열리지 않음)', () {
      final w = RecoveryRecheck()..onChime(tr);
      expect(w.isActive(at(1000), edgeSide: 0), isTrue);
      expect(w.isActive(at(2000), edgeSide: -1), isFalse);
      expect(w.isActive(at(3000), edgeSide: 0), isFalse);
      expect(w.remainingMs(at(3000)), isNull);
    });

    test('창 안에서 끝이면 resolve도 지금 규칙(끝 12/9, c)', () {
      // recheck가 true로 넘어와도 edgeSide != 0이면 무시 — a 10(직진 아님), c 30 → left.
      // (a < 9면 T158 끝 직진 front라 이 확인에 맞지 않는다.)
      expect(
          DirectionResolver.resolve('front', 10,
              edgeSide: -1, position: -1.2, previous: 'front', recheck: true),
          'left');
    });

    test('#3 이탈로 들어간 뒤 유지·복귀는 지금 규칙(c, 유지 7)', () {
      expect(DirectionResolver.resolve('left', 8, previous: 'left', recheck: true),
          'left');
      expect(DirectionResolver.resolve('left', 6, previous: 'left', recheck: true),
          'front');
    });

    test('#6 창 안 새 효과음 → t_r 다시, close() → 닫힘', () {
      final w = RecoveryRecheck()..onChime(tr);
      w.onChime(at(6000));
      expect(w.isActive(at(13000), edgeSide: 0), isTrue);
      expect(w.remainingMs(at(13000)), 1000);
      w.close();
      expect(w.isActive(at(13100), edgeSide: 0), isFalse);
    });
  });

  group('DirectionResolver T160 B: 끝에서는 종전 12 / 9 (32° · 8~32° · 11°)', () {
    String r(double a, {String? prev, int side = -1}) =>
        DirectionResolver.resolve('left', a,
            edgeSide: side, previous: prev ?? 'front');

    test('상수: 끝 진입 12 / 유지 9, 끝 아님 10 / 7 (T162)', () {
      expect(DirectionResolver.edgeDeviationAngleDegrees, 12.0);
      expect(DirectionResolver.edgeRecoverAngleDegrees, 9.0);
      expect(DirectionResolver.deviationAngleDegrees, 10.0);
      expect(DirectionResolver.recoverAngleDegrees, 7.0);
    });

    test('반대 방향 안내는 중앙 쪽 32°부터 (왼쪽 끝 a <= −32)', () {
      expect(r(-31.9), 'front');
      expect(r(-32), 'right');
      expect(r(31.9, side: 1), 'front');
      expect(r(32, side: 1), 'left');
    });

    test('이미 틀었음은 중앙 쪽 8~32° (직전 front)', () {
      expect(r(-7.9), 'left'); // c = 12.1
      expect(r(-8.1), 'front'); // c = 11.9
      expect(r(-20), 'front');
      expect(r(-31.9), 'front');
      expect(r(8.1, side: 1), 'front');
      expect(r(7.9, side: 1), 'right');
    });

    test('끝 유도(left)에서 이미 틀었음으로 넘어가는 지점은 중앙 쪽 11°', () {
      expect(r(-10.9, prev: 'left'), 'left'); // c = 9.1 >= 9
      expect(r(-11.1, prev: 'left'), 'front'); // c = 8.9
      expect(r(10.9, prev: 'right', side: 1), 'right');
      expect(r(11.1, prev: 'right', side: 1), 'front');
    });

    test('끝이 아니면 10 / 7 (같은 c라도 결과가 다르다)', () {
      expect(DirectionResolver.resolve('front', 10, previous: 'front'), 'left');
      expect(DirectionResolver.resolve('left', 7.5, previous: 'left'), 'left');
      expect(DirectionResolver.resolve('left', -10, edgeSide: -1), 'front');
    });
  });

  group('DirectionResolver T158 끝 직진 ((a2)+(e))', () {
    String r(double? a, int side, double? p, [String? prev]) =>
        DirectionResolver.resolve('front', a,
            edgeSide: side, position: p, previous: prev);
    int lv(double? a, int side, double? p, [int? prev]) =>
        DirectionResolver.deviationLevel(
            DirectionResolver.levelAngle(a, side, position: p),
            previous: prev);

    test('상수: 직진 9°, 깊은 끝 1.5', () {
      expect(DirectionResolver.edgeStraightDegrees, 9.0);
      expect(DirectionResolver.deepEdgePosition, 1.5);
    });

    test('1행: 끝 + |p| < 1.5 + 직진 → front(+ 끝)', () {
      expect(r(0, -1, -1.2), 'front'); // 종전 c = 20 → left
      expect(r(8.9, -1, -1.2), 'front');
      expect(r(-8.9, -1, -1.2), 'front');
      expect(r(0, -1, -1.2, 'left'), 'front'); // 직전 left여도
      expect(r(0, -1, -0.9, 'left'), 'front'); // 끝 유지 구간(0.8~1.0)
      expect(DirectionResolver.isEdge('front', -1), isTrue);
      expect(DirectionResolver.levelAngle(0, -1, position: -1.2), 20);
    });

    test('2행: 끝 + |p| >= 1.5 + 직진 → 중앙 쪽 명령, 단계 0 고정', () {
      expect(r(0, -1, -1.8), 'left');
      expect(r(8.9, -1, -2.0), 'left'); // c = 28.9 → 종전 단계 1(T160 경계 29 바로 밑)
      expect(DirectionResolver.isEdge('left', -1), isTrue);
      expect(lv(0, -1, -1.8), 0);
      expect(lv(8.9, -1, -2.0), 0);
      expect(lv(8.9, -1, -2.0, 2), 0); // 이전 단계 2여도 0
      expect(DirectionResolver.levelAngle(8.9, -1, position: -2.0), 12.0);
    });

    test('3행: 끝 + 직진 아님 → T146 그대로', () {
      expect(r(9, -1, -1.2), 'left'); // 바깥쪽 9° (c = 29)
      expect(lv(9, -1, -1.2), 0); // c = 29 → T160 강, T162 약(35 밑)
      expect(lv(16, -1, -1.2), 2); // c = 36 → 강
      expect(lv(15, -1, -1.8), 2); // 깊은 끝도 직진 아니면 단계 그대로 (c = 35)
      expect(r(-9, -1, -1.2), 'front'); // 중앙 쪽 9° (c = 11, 이미 틀었음)
      expect(r(-40, -1, -1.2), 'right'); // 지나치게 돎
      expect(r(null, -1, -1.2), 'left'); // 각도 없음 = 직진 아님
      expect(lv(null, -1, -1.8), 0); // c = 20 (T160: 29 밑이라 약)
    });

    test('끝 + 각도 없음 = 직진 아님 → T146 그대로(중앙 쪽 명령)', () {
      for (final p in <double>[-0.9, -1.2, -1.49, -1.5, -2.0]) {
        expect(r(null, -1, p), 'left', reason: 'p=$p');
        expect(DirectionResolver.levelAngle(null, -1, position: p),
            DirectionResolver.correctedAngle(null, -1, position: p),
            reason: 'p=$p');
      }
      expect(r(null, 1, 1.2), 'right');
      expect(r(null, 1, 1.8), 'right');
      expect(DirectionResolver.isEdgeStraight(null, -1), isFalse);
    });

    test('4행: 끝 아님 → 그대로', () {
      expect(r(0, 0, -0.7), 'front');
      expect(r(12, 0, -0.3), 'left');
      expect(DirectionResolver.levelAngle(5, 0, position: -0.7),
          DirectionResolver.correctedAngle(5, 0, position: -0.7));
    });

    test('|p| 1.49 / 1.5 경계', () {
      expect(r(0, -1, -1.49), 'front');
      expect(r(0, -1, -1.5), 'left');
      expect(lv(0, -1, -1.5), 0);
      expect(r(0, 1, 1.49), 'front');
      expect(r(0, 1, 1.5), 'right');
      expect(lv(0, 1, 1.5), 0);
    });

    test('좌우 대칭', () {
      for (final (a, p) in <(double, double)>[
        (0, 1.2), (5, 1.2), (8.9, 1.49), (0, 1.5), (5, 1.8), (8.9, 2.0),
        (9, 1.2), (15, 1.8), (-40, 1.2),
      ]) {
        final lr = r(a, -1, -p);
        final rr = r(-a, 1, p);
        final mirror = {'left': 'right', 'right': 'left', 'front': 'front'};
        expect(rr, mirror[lr], reason: 'a=$a p=$p');
        expect(DirectionResolver.levelAngle(-a, 1, position: p),
            -DirectionResolver.levelAngle(a, -1, position: -p)!,
            reason: 'a=$a p=$p');
      }
    });
  });

  group('StillOppositeDelay (T146 C: 서 있을 때 반대 방향 1.5초)', () {
    final t0 = DateTime(2026, 10, 28, 16, 52, 41);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

    test('상수: 1.5초, 서 있을 때 평활 0.3', () {
      expect(DirectionResolver.stillOppositeHold,
          const Duration(milliseconds: 1500));
      expect(DirectionResolver.stillSmoothingFactor, 0.3);
    });

    test('서 있으면 반대 방향은 1.5초 이어져야 바뀐다 (그 전에는 직전 상태)', () {
      final d = StillOppositeDelay();
      expect(d.apply('left', previous: 'front', still: true, now: t0).label,
          'left');
      var r = d.apply('right', previous: 'left', still: true, now: at(300));
      expect(r.held, isTrue);
      expect(r.label, 'left');
      r = d.apply('right', previous: 'left', still: true, now: at(1700));
      expect(r.held, isTrue);
      r = d.apply('right', previous: 'left', still: true, now: at(1800));
      expect(r.held, isFalse);
      expect(r.label, 'right');
    });

    test('걷는 중이면 반대 방향도 바로 바뀐다', () {
      final d = StillOppositeDelay();
      d.apply('left', previous: 'front', still: false, now: t0);
      final r = d.apply('right', previous: 'left', still: false, now: at(100));
      expect(r.held, isFalse);
      expect(r.label, 'right');
    });

    test('16:52 재현: 서서 left ↔ right가 1초 안에 번갈아 나오면 반대 안내가 나가지 않는다', () {
      final d = StillOppositeDelay();
      var prev = 'front';
      final out = <String>[];
      final seq = ['left', 'right', 'left', 'right', 'front', 'right', 'left'];
      for (var i = 0; i < seq.length; i++) {
        final r = d.apply(seq[i], previous: prev, still: true, now: at(i * 400));
        prev = r.label;
        out.add(r.label);
      }
      expect(out, ['left', 'left', 'left', 'left', 'front', 'front', 'left']);
    });

    test('front·같은 방향이 끼면 이어짐 시계를 처음부터', () {
      final d = StillOppositeDelay();
      d.apply('left', previous: 'front', still: true, now: t0);
      d.apply('right', previous: 'left', still: true, now: at(100));
      d.apply('front', previous: 'left', still: true, now: at(1000));
      final r = d.apply('right', previous: 'front', still: true, now: at(1700));
      expect(r.held, isTrue, reason: '1.6초 전 시작이지만 front에서 끊겼다');
      expect(r.label, 'front');
    });

    test('위를 벗어나면 기억을 지운다 — 다음 이탈은 첫 이탈', () {
      final d = StillOppositeDelay();
      d.apply('left', previous: 'front', still: true, now: t0);
      d.apply('none', previous: 'left', still: true, now: at(100));
      final r = d.apply('right', previous: 'none', still: true, now: at(200));
      expect(r.held, isFalse);
    });
  });

  // T162 ②(오케스트레이터 확정 A): 후보를 지우거나 시계를 시작·연장하는 것은 angle 경로만.
  group('StillOppositeDelay T162 ②: angle 경로만 센다', () {
    final t0 = DateTime(2026, 10, 30, 14, 8, 11);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    ({String label, bool held}) angle(StillOppositeDelay d, String r, int ms,
            [String prev = 'left']) =>
        d.apply(r, previous: prev, still: true, now: at(ms), fromAngle: true);
    ({String label, bool held}) other(StillOppositeDelay d, String r, int ms,
            [String prev = 'left']) =>
        d.apply(r, previous: prev, still: true, now: at(ms), fromAngle: false);

    StillOppositeDelay leftFirst() {
      final d = StillOppositeDelay();
      d.apply('left', previous: 'front', still: true, now: at(-3000));
      return d;
    }

    test('angle 경로: front가 후보를 지운다(종전과 같음)', () {
      final d = leftFirst();
      expect(angle(d, 'right', 0).held, isTrue);
      expect(angle(d, 'front', 700).held, isFalse);
      expect(angle(d, 'right', 1000).held, isTrue);
      expect(angle(d, 'right', 1600).held, isTrue, reason: '1000부터 다시 잼');
      expect(angle(d, 'right', 2500).label, 'right');
    });

    test('분류기 경로: front가 와도 후보를 지우지 않는다 — 14:08:11 재현', () {
      // 10/30: angle 경로는 right(c −30), 분류기 경로는 위치 보정으로 c −2 → front.
      final d = leftFirst();
      expect(angle(d, 'right', 0).held, isTrue);
      expect(other(d, 'front', 200).label, 'front');
      expect(angle(d, 'right', 600).held, isTrue);
      expect(other(d, 'front', 900).label, 'front');
      expect(angle(d, 'right', 1200).held, isTrue);
      final r = angle(d, 'right', 1500);
      expect(r.held, isFalse, reason: '0부터 1.5초 — 종전에는 front마다 처음부터');
      expect(r.label, 'right');
    });

    test('위치 경로: front가 와도 후보를 지우지 않는다', () {
      final d = leftFirst();
      expect(angle(d, 'right', 0).held, isTrue);
      expect(other(d, 'front', 400).label, 'front');
      expect(angle(d, 'right', 1500).label, 'right');
    });

    test('분류기·위치 경로의 반대 판정은 막기만 하고 시계를 시작하지 않는다', () {
      final d = leftFirst();
      var r = other(d, 'right', 0);
      expect(r.held, isTrue);
      expect(r.label, 'left');
      r = other(d, 'right', 2000);
      expect(r.held, isTrue, reason: '분류기·위치 경로만으로는 1.5초가 차지 않는다');
      expect(angle(d, 'right', 2100).held, isTrue, reason: 'angle 경로가 2100부터 잼');
      expect(angle(d, 'right', 3600).label, 'right');
    });

    test('분류기·위치 경로의 같은 방향·걷는 중 판정도 후보를 지우지 않는다', () {
      final d = leftFirst();
      expect(angle(d, 'right', 0).held, isTrue);
      expect(other(d, 'left', 300).label, 'left');
      expect(
          d
              .apply('left',
                  previous: 'left',
                  still: false,
                  now: at(600),
                  fromAngle: false)
              .held,
          isFalse);
      // 걷는 중 left가 마지막 방향이 됐지만 후보(right, 0부터)는 그대로.
      expect(angle(d, 'right', 1500).label, 'right');
    });

    test('angle 후보가 1.5초를 넘었으면 분류기 경로 반대 판정도 바꾼다', () {
      final d = leftFirst();
      expect(angle(d, 'right', 0).held, isTrue);
      final r = other(d, 'right', 1500);
      expect(r.held, isFalse);
      expect(r.label, 'right');
    });

    test('위를 벗어나면 어느 경로든 기억을 지운다', () {
      final d = leftFirst();
      angle(d, 'right', 0);
      other(d, 'none', 100);
      expect(other(d, 'right', 200, 'none').held, isFalse);
    });
  });

  group('DirectionResolver 경계 떨림 방지 (T103, T162: 들어갈 때 10 / 유지 7)', () {
    const r = DirectionResolver.recoverAngleDegrees;
    test('상수: 유지 7도 < 진입 10도 (간격 3)', () {
      expect(r, 7.0);
      expect(DirectionResolver.deviationAngleDegrees - r, 3.0);
    });

    test('이미 left면 +7 이상인 동안 left 유지, 밑으로 내려가면 front', () {
      for (final a in <double>[7, 8.5, 9.9]) {
        expect(DirectionResolver.resolve('left', a, previous: 'left'), 'left',
            reason: '$a');
      }
      expect(DirectionResolver.resolve('left', 6.9, previous: 'left'),
          'front');
    });

    test('이미 right면 -7 이하인 동안 right 유지', () {
      expect(DirectionResolver.resolve('right', -8.5, previous: 'right'),
          'right');
      expect(DirectionResolver.resolve('right', -6.9, previous: 'right'),
          'front');
    });

    test('직전이 front면 7~10은 front (들어갈 때는 10)', () {
      expect(DirectionResolver.resolve('front', 8.5, previous: 'front'),
          'front');
      expect(DirectionResolver.resolve('front', -8.5, previous: 'front'),
          'front');
      expect(DirectionResolver.resolve('front', 10, previous: 'front'),
          'left');
    });

    test('반대 방향으로 기준을 넘으면 바로 바뀐다', () {
      expect(DirectionResolver.resolve('left', -12, previous: 'left'),
          'right');
    });

    test('T146: 끝 보정 뒤 떨림 방지를 건다', () {
      // 왼쪽 끝 + 중앙 쪽으로 12° 틂 -> c = 8. 직전이 right여도 front.
      expect(
          DirectionResolver.resolve('right', -12,
              edgeSide: -1, previous: 'right'),
          'front');
    });
  });

  // T130 D: 끝↔각도가 1초 안에 반대로 뒤집히면 직전 상태 유지.
  group('EdgeAngleFlipGuard (T130)', () {
    final t0 = DateTime(2026, 10, 24, 19, 28, 22);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

    test('첫 경고는 그대로', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      final d = g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      expect(d.label, 'left');
      expect(d.held, isFalse);
    });

    test('19:28 재현: 각도 left 뒤 0.25초에 끝 right → 막고 직전 상태(front) 유지', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 21, now: t0);
      g.apply('front', previous: 'left', angleDegrees: 6, now: at(1295));
      final d = g.apply('right',
          previous: 'front', position: 1.01, angleDegrees: 6, now: at(1550));
      expect(d.held, isTrue);
      expect(d.label, 'front');
      expect(d.from, 'left');
      expect(d.source, 'edge');
      expect(d.sinceMs, 255);
    });

    test('반대 방향 직접 전환(left → right)도 막으면 left 유지', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      final d = g.apply('right',
          previous: 'left', position: 1.2, angleDegrees: 5, now: at(500));
      expect(d.held, isTrue);
      expect(d.label, 'left');
    });

    test('1초가 지나면 뒤집는다', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      g.apply('front', previous: 'left', angleDegrees: 5, now: at(200));
      final d = g.apply('right',
          previous: 'front', position: 1.2, angleDegrees: 5, now: at(1200));
      expect(d.held, isFalse);
      expect(d.label, 'right');
    });

    test('같은 출처(각도→각도)의 반대 전환은 그대로 (실제로 급히 튼 경우)', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      final d =
          g.apply('right', previous: 'left', angleDegrees: -20, now: at(300));
      expect(d.held, isFalse);
      expect(d.label, 'right');
    });

    test('같은 방향 경고는 출처가 바뀌어도 그대로', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('right', previous: 'front', angleDegrees: -20, now: t0);
      final d = g.apply('right',
          previous: 'right', position: 1.3, angleDegrees: 5, now: at(300));
      expect(d.held, isFalse);
      expect(d.label, 'right');
    });

    test('막은 판정은 기억을 갱신하지 않는다 — 1초 넘게 이어지지 않음', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      expect(
          g
              .apply('right',
                  previous: 'left', position: 1.2, angleDegrees: 5, now: at(600))
              .held,
          isTrue);
      expect(
          g
              .apply('right',
                  previous: 'left', position: 1.2, angleDegrees: 5, now: at(1000))
              .held,
          isFalse);
    });

    test('위를 벗어나면(none/approach/crossed) 기억을 지운다 — 다음 경고는 첫 경고', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      expect(g.apply('none', previous: 'left', now: at(100)).label, 'none');
      final d = g.apply('right',
          previous: 'front', position: 1.2, angleDegrees: 5, now: at(300));
      expect(d.held, isFalse);
    });

    test('직전 상태가 위가 아니면 막지 않는다', () {
      final g = EdgeAngleFlipGuard(enabled: true);
      g.apply('left', previous: 'front', angleDegrees: 20, now: t0);
      final d = g.apply('right',
          previous: 'hold', position: 1.2, angleDegrees: 5, now: at(300));
      expect(d.held, isFalse);
    });

    // T132 ③: 기본으로 꺼져 있다 — 같은 19:28 재현도 막지 않는다.
    test('T132: 기본값은 꺼짐 — 막지 않고 받은 판정 그대로', () {
      expect(EdgeAngleFlipGuard.enabledByDefault, isFalse);
      final g = EdgeAngleFlipGuard();
      expect(g.enabled, isFalse);
      g.apply('left', previous: 'front', angleDegrees: 21, now: t0);
      g.apply('front', previous: 'left', angleDegrees: 6, now: at(1295));
      final d = g.apply('right',
          previous: 'front', position: 1.01, angleDegrees: 6, now: at(1550));
      expect(d.held, isFalse);
      expect(d.label, 'right');
    });
  });

  // T174: 끝 규칙은 상태가 front/left/right/hold이고 진입 1.5초 뒤에만.
  group('T174 횡단보도 진입 직후·밖에서는 끝 판정 안 하기', () {
    final t0 = DateTime(2026, 11, 6, 14);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    // 실제 흐름: approach → front 전이를 CrossingHold가 기록한다(onSince).
    CrossingHold entered() =>
        CrossingHold()..apply('approach', 'front', t0);
    final side = DirectionResolver.edgeSide(-1.3); // 왼쪽 끝(|p| 1.3)

    test('전제: |p| 1.3은 끝(−1), 진입 시각은 approach → front 프레임', () {
      expect(side, -1);
      expect(entered().onSince, t0);
    });

    test('진입 1.0초 뒤 |p| 1.3 → 끝 아님(entry), 일반 문턱 10으로 판정', () {
      final h = entered();
      final g = DirectionResolver.gateEdgeSide(side,
          state: 'front', onSince: h.onSince, now: at(1000));
      expect(g.side, 0);
      expect(g.off, 'entry');
      expect(DirectionResolver.isEdge('front', g.side), isFalse);
      expect(DirectionResolver.edgeSteerClass(g.side), isNull);
      // a −5: 위치 보정 경사는 그대로(+20) → c 15 >= 10 → 각도 경로로 left.
      expect(
          DirectionResolver.resolve('front', -5,
              edgeSide: g.side, position: -1.3, previous: 'front'),
          'left');
      // a −11: c 9 < 10 → front(끝이었으면 T158 끝 직진 front, 문턱 12).
      expect(
          DirectionResolver.resolve('front', -11,
              edgeSide: g.side, position: -1.3, previous: 'front'),
          'front');
    });

    test('진입 2.0초 뒤 |p| 1.3 → 끝', () {
      final h = entered();
      final g = DirectionResolver.gateEdgeSide(side,
          state: 'front', onSince: h.onSince, now: at(2000));
      expect(g.side, -1);
      expect(g.off, isNull);
      expect(DirectionResolver.isEdge('front', g.side), isTrue);
    });

    test('경계: 1.499초 → 끝 아님, 1.5초 → 끝', () {
      expect(
          DirectionResolver.gateEdgeSide(side,
                  state: 'left', onSince: t0, now: at(1499))
              .side,
          0);
      expect(
          DirectionResolver.gateEdgeSide(side,
                  state: 'left', onSince: t0, now: at(1500))
              .side,
          -1);
    });

    test('상태 approach에서 |p| 1.3 → 끝 아님(state)', () {
      final g = DirectionResolver.gateEdgeSide(side,
          state: 'approach', onSince: t0, now: at(5000));
      expect(g.side, 0);
      expect(g.off, 'state');
    });

    test('crossed 뒤 → 끝 아님(state), 다시 위로 오면 진입 시각을 새로 잡음', () {
      final h = entered();
      // T242: crossed는 3초 붙잡았다가 낸다.
      expect(h.apply('front', 'crossed', at(7000)), CrossingHold.holdLabel);
      expect(h.apply(CrossingHold.holdLabel, 'crossed', at(10000)), 'crossed');
      expect(h.onSince, isNull);
      final g = DirectionResolver.gateEdgeSide(side,
          state: 'crossed', onSince: h.onSince, now: at(11000));
      expect(g.side, 0);
      expect(g.off, 'state');
      h.apply('crossed', 'front', at(12000));
      expect(h.onSince, at(12000));
      expect(
          DirectionResolver.gateEdgeSide(side,
                  state: 'front', onSince: h.onSince, now: at(13000))
              .off,
          'entry');
    });

    test('hold 상태는 끝 규칙 유지, hold → front는 진입 시각을 그대로 둠', () {
      final h = entered();
      expect(h.apply('front', 'none', at(3000)), CrossingHold.holdLabel);
      expect(
          DirectionResolver.gateEdgeSide(side,
                  state: CrossingHold.holdLabel,
                  onSince: h.onSince,
                  now: at(3000))
              .side,
          -1);
      expect(h.apply(CrossingHold.holdLabel, 'front', at(4000)), 'front');
      expect(h.onSince, t0);
    });

    test('진입 시각이 없으면(앱 시작 직후) 끝 아님(entry), 끝이 아니면 off 없음', () {
      expect(
          DirectionResolver.gateEdgeSide(side,
                  state: 'front', onSince: null, now: at(9000))
              .off,
          'entry');
      final g = DirectionResolver.gateEdgeSide(0,
          state: 'approach', onSince: null, now: at(0));
      expect(g.side, 0);
      expect(g.off, isNull);
    });
  });

  // T176: 끝 규칙을 끈 동안(진입 1.5초 안·상태 밖) 위치 보정(0~±20)도 끈다.
  group('T176 진입 직후 끝 차단 동안 위치 보정도 끄기', () {
    final t0 = DateTime(2026, 11, 8, 15);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    CrossingHold entered() =>
        CrossingHold()..apply('approach', 'front', t0);

    /// camera_screen과 같은 순서: 끝 판정 → 차단 → 보정 위치 → resolve.
    String run(double p, double a, int ms,
        {String state = 'front', String previous = 'front'}) {
      final g = DirectionResolver.gateEdgeSide(DirectionResolver.edgeSide(p),
          state: state, onSince: entered().onSince, now: at(ms));
      return DirectionResolver.resolve('front', a,
          edgeSide: g.side,
          position: DirectionResolver.shiftPosition(p, g.off),
          previous: previous);
    }

    test('shiftPosition 표: off 없으면 위치 그대로, entry/state면 null', () {
      expect(DirectionResolver.shiftPosition(-1.3, null), -1.3);
      expect(DirectionResolver.shiftPosition(-1.3, 'entry'), isNull);
      expect(DirectionResolver.shiftPosition(1.1, 'state'), isNull);
      expect(DirectionResolver.shiftPosition(null, null), isNull);
    });

    test('진입 1.0초 안 |p| >= 1, |a| < 10 → 이탈 아님(front)', () {
      // 종전(T174): c = a ± 20 → 이탈. T176: c = a.
      for (final p in [-1.0, -1.3, -2.0, 1.0, 1.3, 2.0]) {
        for (final a in [-9.0, -5.0, 0.0, 5.0, 9.0]) {
          expect(run(p, a, 1000), 'front', reason: 'p=$p a=$a');
        }
      }
    });

    test('진입 1.0초 안 보정각·단계각도 a 그대로', () {
      final g = DirectionResolver.gateEdgeSide(DirectionResolver.edgeSide(-1.3),
          state: 'front', onSince: t0, now: at(1000));
      expect(g.off, 'entry');
      final pos = DirectionResolver.shiftPosition(-1.3, g.off);
      expect(DirectionResolver.correctedAngle(-5, g.side, position: pos), -5);
      expect(DirectionResolver.levelAngle(-5, g.side, position: pos), -5);
    });

    test('진입 1.0초 안이라도 |a| >= 10이면 각도만으로 이탈(종전 일반 문턱)', () {
      expect(run(-1.3, 12, 1000), 'left');
      expect(run(1.3, -12, 1000), 'right');
    });

    test('상태 밖(state)도 보정 없음', () {
      final g = DirectionResolver.gateEdgeSide(DirectionResolver.edgeSide(-1.3),
          state: 'approach', onSince: t0, now: at(5000));
      expect(g.off, 'state');
      expect(
          DirectionResolver.correctedAngle(-5, g.side,
              position: DirectionResolver.shiftPosition(-1.3, g.off)),
          -5);
    });

    test('1.5초 뒤 같은 입력 → 종전 동작(끝 규칙·보정 그대로)', () {
      for (final p in [-1.3, 1.3]) {
        for (final a in [-9.0, -5.0, 0.0, 5.0, 9.0]) {
          final g = DirectionResolver.gateEdgeSide(
              DirectionResolver.edgeSide(p),
              state: 'front',
              onSince: t0,
              now: at(2000));
          expect(g.off, isNull);
          final before = DirectionResolver.resolve('front', a,
              edgeSide: g.side, position: p, previous: 'front');
          expect(run(p, a, 2000), before, reason: 'p=$p a=$a');
        }
      }
      // 예: 왼쪽 끝 a +9 → 끝 직진 아님(|a| >= 9), c 29 >= 12 → left(끝 안내).
      // 같은 입력이 진입 1.0초 안이면 c 9 < 10 → front.
      expect(run(-1.3, 9, 2000), 'left');
      expect(run(-1.3, 9, 1000), 'front');
    });

    test('끝 아님(|p| 0.5~1.0 경사)은 off 없음 → 보정 그대로(이번 변경 밖)', () {
      final g = DirectionResolver.gateEdgeSide(DirectionResolver.edgeSide(-0.9),
          state: 'front', onSince: t0, now: at(1000));
      expect(g.off, isNull);
      expect(DirectionResolver.shiftPosition(-0.9, g.off), -0.9);
    });
  });
}
