import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crosswalk_app/services/ort_floats.dart';
import 'package:crosswalk_app/services/vehicle_approach.dart';
import 'package:crosswalk_app/services/vehicle_detector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onnxruntime/onnxruntime.dart';

/// T274: 실제 추론 라이브러리의 텐서로 예전 읽기(`value`)와 비교한다.
/// 라이브러리를 못 여는 환경(PATH에 없음)에서는 건너뛴다.
String? _missing() {
  try {
    DynamicLibrary.open(
        Platform.isWindows ? 'onnxruntime.dll' : 'libonnxruntime.so.1.15.1');
    return null;
  } catch (_) {
    return 'onnxruntime 라이브러리 없음';
  }
}

void main() {
  test('ortFloatRows: 예전 value와 값·상자가 같다', () {
    OrtEnv.instance.init();
    final rnd = math.Random(1);
    for (final cols in [85, 6]) {
      final input = Float32List.fromList(
          [for (int i = 0; i < 3549 * cols; i++) rnd.nextDouble()]);
      final t = OrtValueTensor.createTensorWithDataList(input, [1, 3549, cols]);
      final a = Stopwatch()..start();
      final old = ((t.value as List).first as List).cast<List>();
      a.stop();
      final b = Stopwatch()..start();
      final now = ortFloatRows(t, cols);
      b.stop();
      t.release();
      expect(now.length, 3549);
      expect(now, old);
      final x = VehicleDetector.decodeAll(old, 0.5, 480, 720);
      final y = VehicleDetector.decodeAll(now, 0.5, 480, 720);
      String s(VehicleBox v) =>
          '${v.cls} ${v.score} ${v.x0} ${v.y0} ${v.x1} ${v.y1}';
      expect(y.vehicles.map(s), x.vehicles.map(s));
      expect(y.people.map(s), x.people.map(s));
      expect(x.vehicles.length + x.people.length, greaterThan(0));
      // ignore: avoid_print
      print('열 $cols: ${a.elapsedMicroseconds} -> ${b.elapsedMicroseconds}us');
    }
  }, skip: _missing());
}
