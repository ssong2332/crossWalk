// T103: "횡단 중" 유지(CrossingHold) 판정표 테스트.
// 순수 로직이라 플랫폼 채널이 필요 없다. 시간은 인자로 주입한다.
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/services/crossing_hold.dart';

void main() {
  const hold = CrossingHold.holdLabel;
  final t0 = DateTime(2026, 9, 27, 12, 0, 0);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  test('유지 시간은 10초다(사용자 확정)', () {
    expect(CrossingHold.holdDuration, const Duration(seconds: 10));
  });

  test('위 -> none/approach면 hold 시작', () {
    for (final on in ['front', 'left', 'right']) {
      for (final gap in ['none', 'approach']) {
        final h = CrossingHold();
        expect(h.apply(on, gap, t0), hold, reason: '$on -> $gap');
        expect(h.isHolding, isTrue);
      }
    }
  });

  test('hold는 10초 미만 동안 유지, 10초가 되면 해제되고 이번 판정 그대로', () {
    final h = CrossingHold();
    expect(h.apply('front', 'none', at(0)), hold);
    expect(h.apply(hold, 'approach', at(5)), hold);
    expect(h.apply(hold, 'none', at(9)), hold);
    expect(h.apply(hold, 'none', at(10)), 'none');
    expect(h.isHolding, isFalse);
    // 해제된 뒤에는 다시 붙잡지 않는다(직전 상태가 none).
    expect(h.apply('none', 'none', at(11)), 'none');
  });

  test('hold 중 위가 다시 보이면 해제하고 위로 돌아간다', () {
    final h = CrossingHold();
    h.apply('left', 'none', at(0));
    expect(h.apply(hold, 'front', at(3)), 'front');
    expect(h.isHolding, isFalse);
    // 다시 줄무늬가 사라지면 새로 10초를 센다.
    expect(h.apply('front', 'none', at(20)), hold);
    expect(h.apply(hold, 'none', at(29)), hold);
  });

  group('T242: crossed는 3초 붙잡았다가 낸다', () {
    test('위 -> crossed: 3초까지 hold, 그 뒤 판정이 none/approach여도 crossed 한 번', () {
      for (final next in ['crossed', 'none', 'approach']) {
        final h = CrossingHold();
        expect(h.apply('left', 'crossed', at(0)), hold);
        expect(h.apply(hold, next, at(2)), hold);
        expect(h.apply(hold, next, at(3)), 'crossed', reason: next);
        expect(h.isHolding, isFalse);
        expect(h.apply('crossed', next, at(4)), next);
      }
    });

    test('hold 중 crossed도 crossed부터 3초(10초 만료보다 앞선다)', () {
      final h = CrossingHold();
      h.apply('front', 'none', at(0));
      expect(h.apply(hold, 'crossed', at(9)), hold);
      expect(h.apply(hold, 'none', at(11)), hold);
      expect(h.apply(hold, 'none', at(12)), 'crossed');
    });

    test('그사이 위가 보이면 취소하고, 다시 crossed면 새로 3초', () {
      final h = CrossingHold();
      h.apply('front', 'crossed', at(0));
      expect(h.apply(hold, 'front', at(2)), 'front');
      expect(h.apply('front', 'none', at(4)), hold);
      expect(h.apply(hold, 'crossed', at(5)), hold);
      expect(h.apply(hold, 'none', at(7)), hold);
      expect(h.apply(hold, 'none', at(8)), 'crossed');
    });

    test('붙잡는 동안 발밑이 인도여도 일찍 풀지 않는다', () {
      final h = CrossingHold();
      h.apply('front', 'crossed', at(0));
      h.noteGround(1.0);
      h.noteGround(1.0);
      expect(h.apply(hold, 'none', at(1)), hold);
      expect(h.releasedByGround, isFalse);
      expect(h.apply(hold, 'none', at(3)), 'crossed');
      expect(h.releasedByGround, isFalse);
    });

    test('10초 넘게 판정이 없다가 이어지거나 설정에서 돌아오면 늦은 crossed를 내지 않는다', () {
      final h = CrossingHold();
      h.apply('front', 'crossed', at(0));
      expect(h.apply(hold, 'none', at(10)), 'none');
      h.apply('front', 'crossed', at(20));
      expect(h.apply('', 'none', at(24)), 'none');
      expect(h.apply('none', 'none', at(25)), 'none');
    });

    test('위가 아닌 곳에서 온 crossed는 그대로', () {
      expect(CrossingHold().apply('none', 'crossed', t0), 'crossed');
    });
  });

  // T235: 12/14 끝 장면 직후 hold 4곳 — 평균 1등 crossed(기준 미달) 뒤 none.
  group('T235 끝 장면 힌트', () {
    DateTime ms(int m) => t0.add(Duration(milliseconds: m));

    test('창은 1.5초', () {
      expect(CrossingHold.crossedHintWindow, const Duration(milliseconds: 1500));
    });

    test('위 -> none/approach 순간 1.5초 안에 crossed 1등이 있었으면 3초 뒤 crossed', () {
      for (final on in ['front', 'left', 'right']) {
        for (final gap in ['none', 'approach']) {
          final h = CrossingHold();
          h.noteCrossedBest(ms(0));
          expect(h.apply(on, gap, ms(1500)), hold, reason: '$on -> $gap');
          expect(h.endedByCrossedHint, isFalse);
          expect(h.apply(hold, gap, ms(4499)), hold);
          expect(h.apply(hold, gap, ms(4500)), 'crossed', reason: '$on -> $gap');
          expect(h.endedByCrossedHint, isTrue);
          expect(h.isHolding, isFalse);
        }
      }
    });

    test('1.5초가 지난 힌트는 쓰지 않는다(종전대로 hold)', () {
      final h = CrossingHold();
      h.noteCrossedBest(ms(0));
      expect(h.apply('front', 'none', ms(1501)), hold);
      expect(h.endedByCrossedHint, isFalse);
    });

    test('hold 중에는 힌트로 풀지 않는다(hold 시작 순간만)', () {
      final h = CrossingHold();
      expect(h.apply('front', 'none', ms(0)), hold);
      h.noteCrossedBest(ms(500));
      expect(h.apply(hold, 'none', ms(1000)), hold);
      expect(h.endedByCrossedHint, isFalse);
    });

    test('위가 아닌 곳에서 온 none/approach는 힌트가 있어도 그대로', () {
      for (final prev in ['none', 'approach', 'crossed', '']) {
        final h = CrossingHold();
        h.noteCrossedBest(ms(0));
        expect(h.apply(prev, 'none', ms(100)), 'none', reason: prev);
        expect(h.endedByCrossedHint, isFalse);
      }
    });

    test('힌트는 한 번 쓰면 비운다', () {
      final h = CrossingHold();
      h.noteCrossedBest(ms(0));
      expect(h.apply('front', 'none', ms(100)), hold);
      expect(h.apply(hold, 'none', ms(3100)), 'crossed');
      expect(h.apply('front', 'none', ms(3200)), hold);
      expect(h.apply(hold, 'none', ms(6300)), hold);
      expect(h.endedByCrossedHint, isFalse);
    });

    test('기다리는 동안 위가 보이면 취소, 발밑 인도로는 일찍 풀지 않는다', () {
      final h = CrossingHold();
      h.noteCrossedBest(ms(0));
      expect(h.apply('front', 'none', ms(100)), hold);
      h.noteGround(1.0);
      h.noteGround(1.0);
      h.noteGround(1.0);
      expect(h.apply(hold, 'none', ms(1000)), hold);
      expect(h.releasedByGround, isFalse);
      expect(h.apply(hold, 'front', ms(2000)), 'front');
      expect(h.apply('front', 'none', ms(4000)), hold);
      expect(h.apply(hold, 'none', ms(7500)), hold);
      expect(h.endedByCrossedHint, isFalse);
    });

    test('10초 넘게 판정이 끊기면 늦은 crossed를 내지 않는다', () {
      final h = CrossingHold();
      h.noteCrossedBest(ms(0));
      expect(h.apply('front', 'none', ms(100)), hold);
      expect(h.apply(hold, 'none', ms(10100)), 'none');
      expect(h.endedByCrossedHint, isFalse);
    });

    test('위 -> 위는 힌트가 있어도 그대로', () {
      final h = CrossingHold();
      h.noteCrossedBest(ms(0));
      expect(h.apply('front', 'left', ms(100)), 'left');
      expect(h.endedByCrossedHint, isFalse);
    });
  });

  test('위가 아닌 곳(none/approach/crossed)에서 온 none/approach는 붙잡지 않는다', () {
    for (final prev in ['none', 'approach', 'crossed', '']) {
      final h = CrossingHold();
      expect(h.apply(prev, 'none', t0), 'none', reason: prev);
      expect(h.apply(prev, 'approach', t0), 'approach', reason: prev);
    }
  });

  test('위 -> 위는 그대로', () {
    final h = CrossingHold();
    expect(h.apply('front', 'left', t0), 'left');
    expect(h.isHolding, isFalse);
  });

  // T118(A2): 발밑이 인도면 일찍 해제.
  group('발밑이 인도로 2.5초 이어진 뒤 건넘 (T262)', () {
    DateTime ms(int v) => t0.add(Duration(milliseconds: v));

    /// 0.5초마다 노면([foot])과 분류([label])를 넣어, hold가 풀린 (초, 상태)를 돌려준다.
    (double, String)? run(CrossingHold h,
        {required String Function(double s) label,
        required double? Function(double s) foot,
        double raw = 0,
        double until = 14}) {
      var cur = 'front';
      for (var i = 0; i / 2 <= until; i++) {
        final s = i / 2, t = ms(i * 500);
        final f = foot(s);
        if (f != null) {
          h.noteFoot(f, t);
          h.noteGround(f);
        }
        h.noteCrossedRaw(s < 1.5 ? raw : 0, t);
        final next = h.apply(cur, label(s), t);
        if (cur == hold && next != hold) return (s, next);
        cur = next;
      }
      return null;
    }

    String crossed(double s) => s < 1 ? 'crossed' : 'none';

    test('노면 판정이 없거나 이미 2.5초 이어졌으면 종전대로 3초', () {
      expect(run(CrossingHold(), label: crossed, foot: (_) => null), (3.0, 'crossed'));
      expect(run(CrossingHold(), label: crossed, foot: (_) => 1), (3.0, 'crossed'));
      // 노면 판정이 2초 넘게 끊기면 기다리지 않는다.
      expect(run(CrossingHold(), label: crossed, foot: (s) => s < 1 ? 0 : null),
          (3.0, 'crossed'));
    });

    test('천천히: 발밑 인도가 2초에 시작하면 4.5초에', () {
      final h = CrossingHold();
      expect(run(h, label: crossed, foot: (s) => s < 2 ? 0 : 1), (4.5, 'crossed'));
      expect(h.footWaited, const Duration(milliseconds: 1500));
    });

    test('중간에 끊기면 다시 세고, 계속 차도면 10초에 낸다', () {
      expect(run(CrossingHold(), label: crossed, foot: (s) => s == 3 ? 0 : 1),
          (6.0, 'crossed'));
      expect(run(CrossingHold(), label: crossed, foot: (_) => 0), (10.0, 'crossed'));
    });

    test('한 장 증거로 끝낼 때도 기다리고, 10초에 낸다', () {
      final h = CrossingHold();
      expect(run(h, label: (_) => 'none', raw: .9, foot: (s) => s < 4 ? 0 : .5),
          (6.5, 'crossed'));
      expect(h.endedByCrossedRaw, isTrue);
      expect(run(CrossingHold(), label: (_) => 'none', raw: .9, foot: (_) => 0),
          (10.0, 'crossed'));
    });

    test('기다리는 동안 위가 보이면 취소하고, 다음 hold에 남지 않는다', () {
      final h = CrossingHold();
      h.noteFoot(0, at(0));
      h.apply('front', 'crossed', at(0));
      h.noteFoot(0, at(4));
      expect(h.apply(hold, 'none', at(4)), hold);
      expect(h.apply(hold, 'front', at(5)), 'front');
      h.noteFoot(0, at(6));
      expect(h.apply('front', 'none', at(6)), hold);
      expect(h.apply(hold, 'none', at(16)), 'none');
    });

    test('오래 건넌 뒤 발밑 해제도 기다리고, 6초 안 된 것은 종전대로 바로 푼다', () {
      for (final (on, end) in [(8, 2.5), (2, 1.0)]) {
        final h = CrossingHold();
        h.apply('approach', 'front', at(-on));
        final r = run(h, label: (_) => 'none', foot: (_) => 1);
        expect(r, (end, 'none'), reason: '위 $on초');
        expect(h.releasedByGround, isTrue);
      }
    });
  });

  group('발밑이 인도면 일찍 해제 (T118)', () {
    test('기준은 인도+점자블록 50%, 2회 연속', () {
      expect(CrossingHold.groundReleaseRatio, 0.5);
      expect(CrossingHold.groundReleaseFrames, 2);
    });

    test('hold 중 2회 연속 넘으면 다음 판정에서 해제하고 이번 판정 그대로', () {
      final h = CrossingHold();
      expect(h.apply('front', 'none', at(0)), hold);
      h.noteGround(0.96);
      expect(h.apply(hold, 'none', at(1)), hold, reason: '1회는 아직');
      expect(h.releasedByGround, isFalse);
      h.noteGround(1.0);
      expect(h.apply(hold, 'none', at(2)), 'none');
      expect(h.releasedByGround, isTrue);
      expect(h.isHolding, isFalse);
      // 다음 판정에서는 다시 꺼진다.
      expect(h.apply('none', 'none', at(3)), 'none');
      expect(h.releasedByGround, isFalse);
    });

    test('중간에 기준 밑이 끼면 다시 센다 (X형 가운데 아스팔트)', () {
      final h = CrossingHold();
      h.apply('front', 'none', at(0));
      h.noteGround(0.9);
      h.noteGround(0.1);
      h.noteGround(0.9);
      expect(h.apply(hold, 'approach', at(3)), hold);
      expect(h.releasedByGround, isFalse);
    });

    test('hold가 아닐 때 본 인도는 세지 않는다', () {
      final h = CrossingHold();
      h.noteGround(1.0);
      h.noteGround(1.0);
      expect(h.apply('front', 'none', at(0)), hold,
          reason: '횡단보도 위에서 줄무늬가 사라지면 평소처럼 붙잡는다');
      expect(h.releasedByGround, isFalse);
    });

    test('해제 뒤 새 hold는 처음부터 센다', () {
      final h = CrossingHold();
      h.apply('front', 'none', at(0));
      h.noteGround(1.0);
      h.noteGround(1.0);
      expect(h.apply(hold, 'none', at(1)), 'none');
      expect(h.apply('front', 'none', at(5)), hold);
      expect(h.releasedByGround, isFalse);
    });

    test('일찍 해제한 판정에서만 그 hold의 시작 시각을 알려 준다 (T118 보완)', () {
      final h = CrossingHold();
      expect(h.apply('front', 'none', at(0)), hold);
      expect(h.releasedHoldStartedAt, isNull);
      h.noteGround(1.0);
      h.noteGround(1.0);
      expect(h.apply(hold, 'none', at(4)), 'none');
      expect(h.releasedHoldStartedAt, at(0));
      expect(h.apply('none', 'none', at(5)), 'none');
      expect(h.releasedHoldStartedAt, isNull);
    });
  });
}
