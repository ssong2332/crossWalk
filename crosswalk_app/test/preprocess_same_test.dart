// T273: 전처리를 빠르게 바꾼 뒤에도 모델 입력이 예전과 한 값도 다르지 않은지 확인한다.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:crosswalk_app/services/angle_estimator.dart';
import 'package:crosswalk_app/services/vehicle_detector.dart';
import 'package:flutter_test/flutter_test.dart';

// ---- 기준: 바꾸기 전(16ed184) 구현 그대로 ----
Float32List? oldPreprocess(CameraImage image, int rotationDegrees,
      {double cropRatio = AngleEstimator.cropRatio}) {
    if (image.format.group != ImageFormatGroup.yuv420) return null;
    if (image.planes.length < 3) return null;

    final w = image.width;
    final h = image.height;
    final ds = AngleEstimator.displaySize(rotationDegrees, w, h);
    final dW = ds[0], dH = ds[1];

    final yPlane = image.planes[0].bytes;
    final uPlane = image.planes[1].bytes;
    final vPlane = image.planes[2].bytes;
    final yStride = image.planes[0].bytesPerRow;
    final uvStride = image.planes[1].bytesPerRow;
    final uvPixel = image.planes[1].bytesPerPixel ?? 1;

    // 학습 시야 [cropRatio]만큼 중앙을 잘라 224로 줄인다(1.0이면 화면 전체).
    // 이걸 어긋나게 하면 화각이 달라져 물체가 학습 때와 다른 크기로 보인다.
    final cw = (dW * cropRatio).toInt();
    final ch = (dH * cropRatio).toInt();
    final ox = (dW - cw) ~/ 2;
    final oy = (dH - ch) ~/ 2;

    // 학습(`train_angle.py`)과 동일한 ImageNet 정규화.
    const mean = [0.485, 0.456, 0.406];
    const std = [0.229, 0.224, 0.225];
    const plane = 224 * 224;
    final buf = Float32List(3 * plane);

    for (int dy = 0; dy < 224; dy++) {
      for (int dx = 0; dx < 224; dx++) {
        // kxk 격자를 평균낸다 — 점 하나만 찍어 읽으면(최근접) 1280폭을
        // 224로 줄일 때 줄무늬 텍스처가 앨리어싱으로 뭉개진다. 학습은
        // 평균을 내는 BILINEAR 리사이즈를 썼으므로 여기서도 평균을 내야
        // 입력 분포가 맞는다. 실측(전체 405장): 평균 없이는 16.0도,
        // 3x3 평균이면 13.3도로 학습 전처리 기준(12.3도)에 근접한다.
        double rs = 0, gs = 0, bs = 0;
        int n = 0;
        for (int j = 0; j < 3; j++) {
          final py = oy + ((dy * 3 + j) * ch) ~/ (224 * 3);
          for (int i = 0; i < 3; i++) {
            final px =
                ox + ((dx * 3 + i) * cw) ~/ (224 * 3);
            final s = AngleEstimator.sensorCoord(px, py, rotationDegrees, w, h);
            final sx = s[0], sy = s[1];
            if (sx < 0 || sy < 0 || sx >= w || sy >= h) continue;

            final yIdx = sy * yStride + sx;
            if (yIdx >= yPlane.length) continue;
            final yVal = yPlane[yIdx];
            final uvIdx = (sy ~/ 2) * uvStride + (sx ~/ 2) * uvPixel;
            if (uvIdx >= uPlane.length || uvIdx >= vPlane.length) continue;
            final uVal = uPlane[uvIdx];
            final vVal = vPlane[uvIdx];

            rs += (yVal + 1.402 * (vVal - 128)).clamp(0, 255);
            gs += (yVal - 0.344136 * (uVal - 128) - 0.714136 * (vVal - 128))
                .clamp(0, 255);
            bs += (yVal + 1.772 * (uVal - 128)).clamp(0, 255);
            n++;
          }
        }
        if (n == 0) continue;

        final idx = dy * 224 + dx;
        buf[idx] = (rs / n / 255.0 - mean[0]) / std[0];
        buf[plane + idx] = (gs / n / 255.0 - mean[1]) / std[1];
        buf[2 * plane + idx] = (bs / n / 255.0 - mean[2]) / std[2];
      }
    }
    return buf;
  }

({Float32List input, double ratio, int width, int height})? oldLetterbox(
      CameraImage image, int rotationDegrees) {
    if (image.format.group != ImageFormatGroup.yuv420) return null;
    if (image.planes.length < 3) return null;
    final w = image.width, h = image.height;
    final ds = AngleEstimator.displaySize(rotationDegrees, w, h);
    final dW = ds[0], dH = ds[1];
    final r = math.min(416 / dH, 416 / dW);
    final nw = (dW * r).toInt(), nh = (dH * r).toInt();
    const plane = 416 * 416;
    final buf = Float32List(3 * plane)..fillRange(0, 3 * plane, 114);

    final yPlane = image.planes[0].bytes;
    final uPlane = image.planes[1].bytes;
    final vPlane = image.planes[2].bytes;
    final yStride = image.planes[0].bytesPerRow;
    final uvStride = image.planes[1].bytesPerRow;
    final uvPixel = image.planes[1].bytesPerPixel ?? 1;

    // cv2.resize 좌표 관례: src = (dst + 0.5)·(원본/새 크기) − 0.5.
    final sx = dW / nw, sy = dH / nh;
    for (int oy = 0; oy < nh; oy++) {
      final fy = ((oy + 0.5) * sy - 0.5).clamp(0.0, dH - 1.0).toDouble();
      final y0 = fy.floor(), y1 = math.min(y0 + 1, dH - 1);
      final wy = fy - y0;
      for (int ox = 0; ox < nw; ox++) {
        final fx = ((ox + 0.5) * sx - 0.5).clamp(0.0, dW - 1.0).toDouble();
        final x0 = fx.floor(), x1 = math.min(x0 + 1, dW - 1);
        final wx = fx - x0;
        double ys = 0, us = 0, vs = 0;
        for (int k = 0; k < 4; k++) {
          final px = (k & 1) == 0 ? x0 : x1;
          final py = k < 2 ? y0 : y1;
          final wgt = ((k & 1) == 0 ? 1 - wx : wx) * (k < 2 ? 1 - wy : wy);
          final s = AngleEstimator.sensorCoord(px, py, rotationDegrees, w, h);
          final yIdx = s[1] * yStride + s[0];
          final uvIdx = (s[1] ~/ 2) * uvStride + (s[0] ~/ 2) * uvPixel;
          if (yIdx >= yPlane.length ||
              uvIdx >= uPlane.length ||
              uvIdx >= vPlane.length) {
            continue;
          }
          ys += wgt * yPlane[yIdx];
          us += wgt * uPlane[uvIdx];
          vs += wgt * vPlane[uvIdx];
        }
        final rr = (ys + 1.402 * (vs - 128)).clamp(0, 255);
        final gg = (ys - 0.344136 * (us - 128) - 0.714136 * (vs - 128))
            .clamp(0, 255);
        final bb = (ys + 1.772 * (us - 128)).clamp(0, 255);
        final idx = oy * 416 + ox;
        // PC는 cv2 BGR 그대로 넣는다 — 채널 0 = B, 1 = G, 2 = R.
        buf[idx] = bb.roundToDouble();
        buf[plane + idx] = gg.roundToDouble();
        buf[2 * plane + idx] = rr.roundToDouble();
      }
    }
    return (input: buf, ratio: r, width: dW, height: dH);
  }

// ---- 기준 끝 ----

/// 무작위 화소. [pad]는 줄 끝 여백, [uvPixel] 2는 실제 폰(NV21 계열)의 UV 배치.
CameraImage noise(int w, int h, {int pad = 0, int uvPixel = 1, int cut = 0}) {
  final rnd = math.Random(w * 31 + h + pad + uvPixel);
  Uint8List bytes(int n) =>
      Uint8List.fromList([for (int i = 0; i < n; i++) rnd.nextInt(256)]);
  final ys = w + pad, us = (w ~/ 2) * uvPixel + pad;
  final uvLen = us * (h ~/ 2) - (uvPixel - 1) - cut;
  return CameraImage.fromPlatformInterface(CameraImageData(
    format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
    width: w,
    height: h,
    planes: [
      CameraImagePlane(bytes: bytes(ys * h - cut), bytesPerRow: ys, bytesPerPixel: 1),
      CameraImagePlane(bytes: bytes(uvLen), bytesPerRow: us, bytesPerPixel: uvPixel),
      CameraImagePlane(bytes: bytes(uvLen), bytesPerRow: us, bytesPerPixel: uvPixel),
    ],
  ));
}

void main() {
  final images = {
    '게임 배치': noise(720, 480),
    '폰 배치(여백·UV 간격 2)': noise(640, 480, pad: 32, uvPixel: 2),
    '홀수 크기': noise(321, 243),
    '버퍼가 짧음': noise(640, 480, cut: 700),
  };
  for (final e in images.entries) {
    for (final rot in [0, 90, 180, 270]) {
      test('${e.key}, $rot도: 모델 입력이 예전과 같음', () {
        for (final crop in [AngleEstimator.cropRatio, 1.0]) {
          expect(
              AngleEstimator.preprocessFrame(e.value, rot, cropRatio: crop),
              oldPreprocess(e.value, rot, cropRatio: crop));
        }
        final a = VehicleDetector.letterbox(e.value, rot)!;
        final b = oldLetterbox(e.value, rot)!;
        expect(a.input, b.input);
        expect((a.ratio, a.width, a.height), (b.ratio, b.width, b.height));
      });
    }
  }
}
