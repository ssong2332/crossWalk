import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:meta/meta.dart';
import 'package:onnxruntime/onnxruntime.dart';

import 'angle_estimator.dart';
import 'obstacle_alert.dart';
import 'vehicle_detector.dart';

/// 검출 한 번의 결과와 시간(ms). [preMs] 전처리, [infMs] 모델(다른 isolate), [totalMs] 전체.
class ObstacleDetection {
  const ObstacleDetection(this.boxes, this.preMs, this.infMs, this.totalMs);
  final List<ObstacleBox> boxes;
  final int preMs;
  final int infMs;
  final int totalMs;
}

/// T233: 장애물 검출(T230 1회차 `runs/r1/weights/last.onnx`, ultralytics 8.4.67 yolo11n,
/// 입력 1x3x416x416, 출력 1x14x3549 = cx·cy·w·h(416 입력 픽셀) + 10종 점수, NMS 없음).
/// 모델 파일은 opset 17·IR 8로 다시 뽑은 것(앱 onnxruntime 1.15.1이 opset 20을 못 읽음, T43과 같은 문제).
/// 전처리·후처리는 ultralytics와 같게(`train/obstacle_t230/onnx_vs_pt_t233.py`로 대조,
/// 검증 사진 66장 상자 124/124 일치, 좌표차 0.00 px — rect=False 기준):
/// 똑바로 선 세로 화면을 비율 유지 축소 + **가운데** 114 회색 채움(LetterBox center),
/// RGB, /255, CHW. 학습(rect=False, 마지막 10 epoch는 mosaic 없이 같은 정사각 letterbox)과
/// 같은 입력이다. 디코드: 종류 최대 점수, 종류별 NMS IoU 0.7(ultralytics 기본).
class ObstacleDetector {
  static const assetPath = 'assets/model/obstacle_yolo11n.onnx';
  static const inputSize = VehicleDetector.inputSize;
  static const nmsIoU = 0.7;

  OrtSession? _session;
  bool _busy = false;
  bool _disposed = false;

  bool get isReady => _session != null && !_disposed;
  bool get busy => _busy;

  /// OrtEnv는 분류기가 이미 init했다고 가정한다(VehicleDetector와 같은 정책).
  Future<void> init() async {
    _disposed = false;
    if (_session != null) return;
    final raw = await rootBundle.load(assetPath);
    final bytes = raw.buffer.asUint8List();
    await _verifyIntegrity(bytes);
    _session = OrtSession.fromBuffer(bytes, OrtSessionOptions());
  }

  Future<void> _verifyIntegrity(Uint8List modelBytes) async {
    try {
      final expected = (await rootBundle.loadString('$assetPath.sha256')).trim();
      if (expected.length == 64 &&
          sha256.convert(modelBytes).toString() != expected) {
        throw StateError('장애물 모델 파일이 손상되었거나 변조되었습니다.');
      }
    } on StateError {
      rethrow;
    } catch (_) {
      // 해시 파일 없음 → 개발 환경, 건너뜀 (다른 모델과 같은 정책)
    }
  }

  /// 한 프레임을 검출한다. 준비 전·돌고 있음·형식 다름이면 null(건너뜀).
  /// 전처리는 동기(카메라 버퍼는 콜백이 끝나면 재사용됨), 모델만 다른 isolate(`runAsync`).
  Future<ObstacleDetection?> detect(
      CameraImage image, int rotationDegrees) async {
    final session = _session;
    if (session == null || _busy || _disposed) return null;
    final clock = Stopwatch()..start();
    final lb = letterbox(image, rotationDegrees);
    if (lb == null) return null;
    final preMs = clock.elapsedMilliseconds;
    _busy = true;
    final tensor = OrtValueTensor.createTensorWithDataList(
        lb.input, [1, 3, inputSize, inputSize]);
    final runOptions = OrtRunOptions();
    try {
      final infClock = Stopwatch()..start();
      final outputs =
          await session.runAsync(runOptions, {'images': tensor}) ?? const [];
      final infMs = infClock.elapsedMilliseconds;
      if (outputs.isEmpty) return null;
      final raw = (outputs.first as OrtValueTensor).value as List;
      for (final o in outputs) {
        o?.release();
      }
      final rows = (raw.first as List).cast<List>();
      final boxes = decode(
          rows, lb.ratio, lb.padX, lb.padY, lb.width, lb.height);
      return ObstacleDetection(boxes, preMs, infMs, clock.elapsedMilliseconds);
    } finally {
      tensor.release();
      runOptions.release();
      _busy = false;
      if (_disposed) _releaseSession();
    }
  }

  /// YUV420 프레임을 [rotationDegrees]만큼 돌린(똑바로 선) 화면으로 보고 ultralytics
  /// LetterBox(center)와 같은 416 입력을 만든다: 축소 크기 round(변·r), 여백
  /// top = round(dh − 0.1)·left = round(dw − 0.1), 채움 114, RGB, /255.
  /// [VehicleDetector.letterbox]를 다시 쓰지 않는 까닭: 그쪽은 축소 크기를 버림(toInt)해
  /// 720 세로가 415줄이 된다(416/720·720 = 415.99…). 그 한 줄 차이로 검증 사진 66장
  /// 상자 124개 중 111개만 같았다(좌표차 최대 15 px, 점수차 0.28 — `onnx_vs_pt_t233.py` 대조).
  /// 쌍선형 표본·YUV→RGB 식은 그 함수와 같다(`AngleEstimator.sensorCoord` 재사용).
  @visibleForTesting
  static ({
    Float32List input,
    double ratio,
    int padX,
    int padY,
    int width,
    int height
  })? letterbox(CameraImage image, int rotationDegrees) {
    if (image.format.group != ImageFormatGroup.yuv420) return null;
    if (image.planes.length < 3) return null;
    final w = image.width, h = image.height;
    final ds = AngleEstimator.displaySize(rotationDegrees, w, h);
    final dW = ds[0], dH = ds[1];
    const s = inputSize, plane = s * s;
    final r = math.min(s / dH, s / dW);
    final nw = (dW * r).round(), nh = (dH * r).round();
    final padX = ((s - nw) / 2 - 0.1).round();
    final padY = ((s - nh) / 2 - 0.1).round();
    final buf = Float32List(3 * plane)..fillRange(0, 3 * plane, 114 / 255);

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
          final p = AngleEstimator.sensorCoord(px, py, rotationDegrees, w, h);
          final yIdx = p[1] * yStride + p[0];
          final uvIdx = (p[1] ~/ 2) * uvStride + (p[0] ~/ 2) * uvPixel;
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
        final idx = (oy + padY) * s + ox + padX;
        // 학습 사진은 uint8 — 정수로 반올림한 뒤 /255.
        buf[idx] = rr.roundToDouble() / 255;
        buf[plane + idx] = gg.roundToDouble() / 255;
        buf[2 * plane + idx] = bb.roundToDouble() / 255;
      }
    }
    return (
      input: buf,
      ratio: r,
      padX: padX,
      padY: padY,
      width: dW,
      height: dH
    );
  }

  /// 출력 [14][N]을 상자로(똑바로 선 화면 0~1). [obstacleDrawScore]에 있는 종류만,
  /// 그 기준 이상만 남긴다 — 종류별 NMS라 다른 종류를 먼저 빼도 결과가 같다.
  /// 종류는 10종 전체 최대(ultralytics와 같음 — 예: 기둥 점수가 더 높으면 볼라드로 세지 않음).
  @visibleForTesting
  static List<ObstacleBox> decode(List<List> rows, double ratio, int padX,
      int padY, int width, int height) {
    if (rows.length < 4 + obstacleClassNames.length) return const [];
    final n = rows[0].length;
    final cands = <ObstacleBox>[];
    for (int i = 0; i < n; i++) {
      var best = 0;
      var score = (rows[4][i] as num).toDouble();
      for (int c = 1; c < obstacleClassNames.length; c++) {
        final v = (rows[4 + c][i] as num).toDouble();
        if (v > score) {
          score = v;
          best = c;
        }
      }
      final min = obstacleDrawScore[best];
      if (min == null || score < min) continue;
      final cx = (rows[0][i] as num).toDouble();
      final cy = (rows[1][i] as num).toDouble();
      final bw = (rows[2][i] as num).toDouble();
      final bh = (rows[3][i] as num).toDouble();
      final kx = ratio * width, ky = ratio * height;
      cands.add(ObstacleBox(
          best,
          score,
          (cx - bw / 2 - padX) / kx,
          (cy - bh / 2 - padY) / ky,
          (cx + bw / 2 - padX) / kx,
          (cy + bh / 2 - padY) / ky));
    }
    cands.sort((a, b) => b.score.compareTo(a.score));
    final kept = <ObstacleBox>[];
    for (final c in cands) {
      if (kept.every((k) => k.cls != c.cls || obstacleIoU(k, c) <= nmsIoU)) {
        kept.add(c);
      }
    }
    double cl(double v) => v.clamp(0.0, 1.0);
    return [
      for (final k in kept)
        ObstacleBox(k.cls, k.score, cl(k.x0), cl(k.y0), cl(k.x1), cl(k.y1))
    ];
  }

  void _releaseSession() {
    _session?.release();
    _session = null;
  }

  /// 돌고 있으면 끝난 뒤 해제한다(다른 isolate가 세션을 쓰는 중).
  void dispose() {
    _disposed = true;
    if (!_busy) _releaseSession();
  }
}
