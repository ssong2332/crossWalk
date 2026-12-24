import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/services/entry_angle_wait.dart';

// T243: 진입 직후 각도가 없으면 방향을 말하지 않는다(EntryAngleWait 판정표).
void main() {
  final t0 = DateTime(2026, 12, 24, 8, 46, 31);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

  test('진입 직후 각도가 없으면 front, 각도가 나오면 판정 그대로', () {
    for (final from in ['none', 'approach', 'hold']) {
      final w = EntryAngleWait();
      expect(w.apply(from, 'right', at(0), hasAngle: false), 'front');
      expect(w.apply('front', 'right', at(200), hasAngle: false), 'front');
      expect(w.apply('front', 'right', at(400), hasAngle: true), 'right');
      expect(w.apply('right', 'left', at(500), hasAngle: false), 'left');
    }
  });

  test('1초가 지나도 각도가 없으면 분류기 방향을 쓴다', () {
    final w = EntryAngleWait();
    expect(w.apply('none', 'left', at(0), hasAngle: false), 'front');
    expect(w.apply('front', 'left', at(999), hasAngle: false), 'front');
    expect(w.apply('front', 'left', at(1000), hasAngle: false), 'left');
    expect(w.apply('left', 'left', at(1200), hasAngle: false), 'left');
  });

  test('각도가 이미 있으면 기다리지 않는다', () {
    expect(
        EntryAngleWait().apply('approach', 'right', at(0), hasAngle: true),
        'right');
  });

  test('위가 아닌 판정은 그대로, 다시 들어오면 새로 기다린다', () {
    final w = EntryAngleWait();
    expect(w.apply('none', 'right', at(0), hasAngle: false), 'front');
    for (final off in ['none', 'approach', 'crossed']) {
      expect(w.apply('front', off, at(300), hasAngle: false), off);
    }
    expect(w.apply('hold', 'right', at(1500), hasAngle: false), 'front');
  });
}
