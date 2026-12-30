import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:crosswalk_app/screens/camera_screen.dart';
import 'package:crosswalk_app/sim/frame_server.dart';
import 'package:crosswalk_app/sim/sim_preview.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// T271: 게임 카메라 그림을 앱 화면에.
void main() {
  // 8x4 원본: 왼쪽 반은 밝고 오른쪽 반은 어둡다. 맨 아래 두 줄은 빨강(V 큼).
  CameraImage frame() {
    const w = 8, h = 4;
    final b = Uint8List(w * h * 3 ~/ 2)..fillRange(w * h, w * h * 3 ~/ 2, 128);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        b[y * w + x] = x < w / 2 ? 100 : 20;
      }
    }
    b.fillRange(w * h + 8 + 4, w * h + 16, 200); // V 평면 아랫줄
    return SimFrame(0, w, h, b).toCameraImage();
  }

  test('배포 기본값은 null', () => expect(CameraScreen.debugPreview, isNull));

  test('시계 방향 90도로 세우고 반으로 줄인다', () {
    final p = simPreviewPixels(frame());
    expect((p.width, p.height), (2, 4));
    List<int> at(int x, int y) => p.rgba.sublist((y * 2 + x) * 4, (y * 2 + x) * 4 + 4);
    // 원본 왼쪽(밝음)이 위로, 원본 아래(빨강)가 왼쪽으로 온다.
    expect(at(1, 0), [100, 100, 100, 255]);
    expect(at(1, 3), [20, 20, 20, 255]);
    expect(at(0, 0)[0], 201);
    expect(at(0, 0)[2], 100);
  });

  testWidgets('프레임이 오면 그림이 나온다', (t) async {
    final c = StreamController<CameraImage>.broadcast();
    await t.pumpWidget(SimPreview(() => c.stream));
    expect(t.widget<RawImage>(find.byType(RawImage)).image, isNull);
    c.add(frame());
    // 그림 풀기는 실제 비동기라 시험 시계와 번갈아 돌린다.
    for (var i = 0; i < 20; i++) {
      await t.pump();
      if (t.widget<RawImage>(find.byType(RawImage)).image != null) break;
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    final image = t.widget<RawImage>(find.byType(RawImage)).image!;
    expect((image.width, image.height), (2, 4));
    await t.pumpWidget(const SizedBox());
    await t.runAsync(c.close);
  });
}
