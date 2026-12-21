import 'dart:typed_data';

import 'package:crosswalk_app/sim/sim_preview.dart';
import 'package:flutter_test/flutter_test.dart';

/// harness.rgb_to_i420과 같은 식으로 한 색 2x2 I420을 만든다.
Uint8List _i420(int r, int g, int b) {
  int c(double v) => v.round().clamp(0, 255);
  final y = c(0.299 * r + 0.587 * g + 0.114 * b);
  final u = c(-0.168736 * r - 0.331264 * g + 0.5 * b + 128);
  final v = c(0.5 * r - 0.418688 * g - 0.081312 * b + 128);
  return Uint8List.fromList([y, y, y, y, u, v]);
}

void main() {
  test('I420 → RGBA가 PC 변환의 역(색 오차 3 이하)', () {
    for (final rgb in [
      [128, 128, 128],
      [255, 0, 0],
      [0, 200, 40],
      [20, 30, 230],
    ]) {
      final out = i420ToRgba(_i420(rgb[0], rgb[1], rgb[2]), 2, 2);
      expect(out.length, 16);
      for (var p = 0; p < 4; p++) {
        for (var k = 0; k < 3; k++) {
          expect((out[p * 4 + k] - rgb[k]).abs(), lessThanOrEqualTo(3),
              reason: '$rgb 픽셀 $p 채널 $k = ${out[p * 4 + k]}');
        }
        expect(out[p * 4 + 3], 255);
      }
    }
  });
}
