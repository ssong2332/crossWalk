// T232: YOLOX 출력 디코드·NMS와 letterbox 전처리(회전·BGR·114 채움) 테스트. ONNX 세션 없이.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/services/vehicle_detector.dart';

/// 가짜 출력 [3549][85] — 전부 0(obj 0)에서 [set]한 행만 값이 있다.
List<List<double>> emptyRows() =>
    List.generate(3549, (_) => List<double>.filled(85, 0));

/// 한 행: 격자 안 오프셋(ox, oy), 상자 크기(w, h — 격자 단위로 log), obj, 클래스와 점수.
void setRow(List<List<double>> rows, int idx, double ox, double oy, double w,
    double h, double obj, int cls, double clsScore) {
  final r = rows[idx];
  r[0] = ox;
  r[1] = oy;
  r[2] = math.log(w);
  r[3] = math.log(h);
  r[4] = obj;
  r[5 + cls] = clsScore;
}

/// YUV420 [CameraImage]. Y = [yAt](센서 x, y), U·V는 고정.
CameraImage yuv(int w, int h, int Function(int x, int y) yAt,
    {int u = 128, int v = 128}) {
  final y = Uint8List(w * h);
  for (var yy = 0; yy < h; yy++) {
    for (var x = 0; x < w; x++) {
      y[yy * w + x] = yAt(x, yy);
    }
  }
  final n = (w ~/ 2) * (h ~/ 2);
  return CameraImage.fromPlatformInterface(CameraImageData(
    format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
    planes: [
      CameraImagePlane(bytes: y, bytesPerRow: w, bytesPerPixel: 1),
      CameraImagePlane(
          bytes: Uint8List(n)..fillRange(0, n, u),
          bytesPerRow: w ~/ 2,
          bytesPerPixel: 1),
      CameraImagePlane(
          bytes: Uint8List(n)..fillRange(0, n, v),
          bytesPerRow: w ~/ 2,
          bytesPerPixel: 1),
    ],
    width: w,
    height: h,
  ));
}

void main() {
  group('decode', () {
    test('stride 16 격자 (gx 3, gy 5) = 행 2704 + 5·26 + 3', () {
      final rows = emptyRows();
      setRow(rows, 2704 + 5 * 26 + 3, 0.5, 0.25, 2, 4, 0.9, 2, 0.8);
      final b = VehicleDetector.decode(rows, 1.0, 416, 416);
      expect(b, hasLength(1));
      // 중심 (0.5+3)·16 = 56, (0.25+5)·16 = 84, 크기 32x64.
      expect(b[0].cls, 2);
      expect(b[0].score, closeTo(0.72, 1e-9));
      expect(b[0].x0, closeTo(40 / 416, 1e-9));
      expect(b[0].y0, closeTo(52 / 416, 1e-9));
      expect(b[0].x1, closeTo(72 / 416, 1e-9));
      expect(b[0].y1, closeTo(116 / 416, 1e-9));
    });

    test('stride 8 첫 행·stride 32 마지막 행(gx 12, gy 12)', () {
      final rows = emptyRows();
      setRow(rows, 0, 0.5, 0.5, 1, 1, 0.9, 5, 0.9); // bus
      setRow(rows, 3548, 0.5, 0.5, 1, 1, 0.9, 3, 0.9); // motorcycle
      final b = VehicleDetector.decode(rows, 1.0, 416, 416);
      final bus = b.firstWhere((x) => x.cls == 5);
      final moto = b.firstWhere((x) => x.cls == 3);
      expect(bus.cx * 416, closeTo(4, 1e-9)); // (0.5+0)·8
      expect(moto.cx * 416, closeTo(400, 1e-9)); // (0.5+12)·32
      expect((moto.y0 + moto.y1) / 2 * 416, closeTo(400, 1e-9));
    });

    test('점수 0.4 미만·쓰지 않는 클래스(사람)는 버림', () {
      final rows = emptyRows();
      setRow(rows, 10, 0.5, 0.5, 2, 2, 0.6, 2, 0.6); // 0.36
      setRow(rows, 20, 0.5, 0.5, 2, 2, 0.9, 0, 0.9); // person
      setRow(rows, 30, 0.5, 0.5, 2, 2, 0.9, 9, 0.9); // traffic light
      expect(VehicleDetector.decode(rows, 1.0, 416, 416), isEmpty);
    });

    test('사람은 people로 따로: 겹친 자전거를 지우지 않고, 사람끼리는 NMS', () {
      final rows = emptyRows();
      final i = 2704 + 10 * 26 + 10; // stride 16
      setRow(rows, i, 0.5, 0.5, 4, 4, 0.9, 1, 0.8); // bicycle 0.72
      setRow(rows, i + 1, -0.5, 0.5, 4, 4, 0.95, 0, 0.95); // 같은 자리 사람
      setRow(rows, i + 2, -1.4, 0.5, 4, 4, 0.9, 0, 0.9); // 겹친 사람
      setRow(rows, 2704, 0.5, 0.5, 2, 2, 0.6, 0, 0.6); // 0.36 버림
      final d = VehicleDetector.decodeAll(rows, 1.0, 416, 416);
      expect(d.vehicles.map((x) => x.cls).toList(), [1]);
      expect(d.people, hasLength(1));
      expect(d.people.single.cls, VehicleDetector.personCls);
      expect(d.people.single.score, closeTo(0.9025, 1e-9));
    });

    test('T251 낮은 장애물 출력 [N,6]: 같은 디코드, 점수 = 있음·종류, NMS', () {
      final rows = List.generate(3549, (_) => List<double>.filled(6, 0));
      final i = 2704 + 10 * 26 + 10; // stride 16
      setRow(rows, i, 0.5, 0.5, 2, 4, 0.9, 0, 0.9); // 0.81
      setRow(rows, i + 1, -0.4, 0.5, 2, 4, 0.8, 0, 0.8); // 겹침 → 지움
      setRow(rows, i + 5, 0.5, 0.5, 2, 4, 0.6, 0, 0.6); // 0.36 버림
      final b = VehicleDetector.decodeObstacles(rows, 1.0, 416, 416).single;
      expect(b.score, closeTo(0.81, 1e-9));
      expect(b.x0, closeTo((10.5 * 16 - 16) / 416, 1e-9));
      expect(b.y1, closeTo((10.5 * 16 + 32) / 416, 1e-9));
    });

    test('NMS: 겹치는 car·truck은 점수 높은 하나, 떨어진 상자는 남김', () {
      final rows = emptyRows();
      final i = 2704 + 10 * 26 + 10; // stride 16
      setRow(rows, i, 0.5, 0.5, 4, 4, 0.9, 2, 0.9); // car 0.81
      setRow(rows, i + 1, 0.0, 0.5, 4, 4, 0.9, 7, 0.7); // truck 0.63, 많이 겹침
      setRow(rows, 2704 + 20 * 26 + 20, 0.5, 0.5, 2, 2, 0.9, 1, 0.85); // bicycle 0.765
      final b = VehicleDetector.decode(rows, 1.0, 416, 416);
      expect(b.map((x) => x.cls).toList(), [2, 1]);
    });

    test('letterbox 비율로 되돌린 뒤 화면 크기로 나눈다', () {
      final rows = emptyRows();
      setRow(rows, 2704 + 5 * 26 + 3, 0.5, 0.25, 2, 4, 0.9, 2, 0.8);
      // r = 416/720, 화면 480x720.
      const r = 416 / 720;
      final b = VehicleDetector.decode(rows, r, 480, 720).single;
      expect(b.x0, closeTo(40 / r / 480, 1e-9));
      expect(b.y1, closeTo(116 / r / 720, 1e-9));
    });
  });

  group('letterbox', () {
    const plane = 416 * 416;

    test('센서 8x4 + 회전 90 → 화면 4x8, 오른쪽을 114로 채움', () {
      final lb = VehicleDetector.letterbox(yuv(8, 4, (x, y) => 50), 90)!;
      expect(lb.width, 4);
      expect(lb.height, 8);
      expect(lb.ratio, 52);
      // 내용 폭 208, 그 오른쪽은 세 채널 모두 114.
      for (final c in [0, 1, 2]) {
        expect(lb.input[c * plane + 100], 50);
        expect(lb.input[c * plane + 300], 114);
        expect(lb.input[c * plane + 415 * 416 + 415], 114);
      }
    });

    test('회전: 센서 x가 화면 y(위→아래)가 된다(시계방향 90)', () {
      // Y = 센서 x·30 → 회전 90이면 화면 행마다 다르고 한 행 안에서는 같다.
      final lb = VehicleDetector.letterbox(yuv(8, 4, (x, y) => x * 30), 90)!;
      final top = lb.input[0];
      expect(lb.input[150], top); // 같은 행
      expect(lb.input[400 * 416], greaterThan(top + 150)); // 아래 행
    });

    test('BGR 순서: V가 크면(붉음) 채널 2(R) > 채널 0(B)', () {
      final lb =
          VehicleDetector.letterbox(yuv(8, 4, (x, y) => 100, v: 200), 90)!;
      expect(lb.input[0], 100); // B = Y + 1.772·(U−128) = Y
      expect(lb.input[2 * plane], closeTo(100 + 1.402 * 72, 1)); // R
    });

    test('yuv420이 아니면 null', () {
      final img = CameraImage.fromPlatformInterface(CameraImageData(
        format: const CameraImageFormat(ImageFormatGroup.bgra8888, raw: 0),
        planes: [
          CameraImagePlane(bytes: Uint8List(16), bytesPerRow: 8, bytesPerPixel: 4)
        ],
        width: 2,
        height: 2,
      ));
      expect(VehicleDetector.letterbox(img, 90), isNull);
    });
  });
}
