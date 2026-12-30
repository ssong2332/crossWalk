import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:meta/meta.dart';
import 'package:onnxruntime/onnxruntime.dart';

import 'angle_estimator.dart';
import 'vehicle_approach.dart';

/// 검출 한 번의 결과와 시간(ms). [preMs] 전처리, [infMs] 모델(다른 isolate), [totalMs] 전체.
class VehicleDetection {
  const VehicleDetection(this.boxes, this.people, this.obstacles, this.preMs,
      this.infMs, this.totalMs);
  final List<VehicleBox> boxes;

  /// 사람(COCO 0) — 가까운 사람 진동용. 차량 다가옴 판정에는 넣지 않는다.
  final List<VehicleBox> people;

  /// T251: 낮은 장애물(볼라드·라바콘·차선규제봉·돌 등, 한 종류) — 장애물 진동용.
  final List<VehicleBox> obstacles;
  final int preMs;
  final int infMs;
  final int totalMs;
}

/// T232: YOLOX-tiny(COCO 80, 입력 1x3x416x416, Apache-2.0)로 차·오토바이·자전거를 찾는다.
/// 전처리·후처리는 PC 구현(`train/sim/eval_detectors.py` `class Yolox`)을 옮겼다:
/// letterbox(비율 유지 축소 + 오른쪽·아래 114), BGR 0~255 그대로(정규화 없음), CHW,
/// 출력 [N,85] 디코드(xy=(o+격자)·stride, wh=exp(o)·stride, 점수=obj·cls최대), NMS IoU 0.45.
/// PC와 다른 점: 쓰는 5개 클래스만 남긴 **뒤** NMS — 자전거·오토바이 위 사람 상자가
/// 그 상자를 지우지 않게(PC는 80클래스 전체 NMS 뒤 차량만 남김, 자전거는 쓰지 않았음).
/// 사람은 같은 까닭으로 따로 NMS해 [VehicleDetection.people]로 낸다(장애물 진동이 쓴다).
/// T251: 같은 모델 뒤에 낮은 장애물 머리(둘째 출력 `obstacle` [N,6])를 붙였다. 첫 출력은 붙이기
/// 전과 값이 같다(검증 104장 최대 차이 0). 학습 자료: 직접 찍은 사진 + AI-Hub "인도보행 영상".
class VehicleDetector {
  static const assetPath = 'assets/model/vehicle_yolox_tiny.onnx';
  static const inputSize = 416;
  static const scoreThreshold = 0.4;
  static const nmsIoU = 0.45;
  static const _strides = [8, 16, 32];

  OrtSession? _session;
  bool _busy = false;
  bool _disposed = false;

  bool get isReady => _session != null && !_disposed;

  /// 모델이 아직 돌고 있는가(돌고 있으면 새 프레임은 건너뛴다).
  bool get busy => _busy;

  /// OrtEnv는 분류기가 이미 init했다고 가정한다(SurfaceEstimator와 같은 정책).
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
        throw StateError('차량 모델 파일이 손상되었거나 변조되었습니다.');
      }
    } on StateError {
      rethrow;
    } catch (_) {
      // 해시 파일 없음 → 개발 환경, 건너뜀 (다른 모델과 같은 정책)
    }
  }

  /// 한 프레임을 검출한다. 준비 전·돌고 있음·형식 다름이면 null(건너뜀).
  /// 전처리는 이 호출 안에서 동기로 끝낸다(카메라 버퍼는 콜백이 끝나면 재사용됨) —
  /// 모델만 다른 isolate에서 돌아 프레임 처리를 막지 않는다(`runAsync`).
  Future<VehicleDetection?> detect(CameraImage image, int rotationDegrees) async {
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
      final raw = [
        for (final o in outputs) ((o as OrtValueTensor).value as List).first
      ];
      for (final o in outputs) {
        o?.release();
      }
      final d = decodeAll(
          (raw[0] as List).cast<List>(), lb.ratio, lb.width, lb.height);
      final low = decodeObstacles(
          (raw[1] as List).cast<List>(), lb.ratio, lb.width, lb.height);
      return VehicleDetection(d.vehicles, d.people, low, preMs, infMs,
          clock.elapsedMilliseconds);
    } finally {
      tensor.release();
      runOptions.release();
      _busy = false;
      if (_disposed) _releaseSession();
    }
  }

  /// YUV420 프레임을 [rotationDegrees]만큼 돌린(똑바로 선) 화면으로 보고 416 letterbox
  /// 입력을 만든다. 축소는 cv2 INTER_LINEAR처럼 쌍선형(Y·U·V 각각 보간 뒤 RGB 변환).
  /// 전체 프레임을 디코딩하지 않고 필요한 점만 읽는다(`AngleEstimator.sensorCoord` 재사용,
  /// YUV→RGB 식은 분류기·각도 모델과 같음).
  @visibleForTesting
  static ({Float32List input, double ratio, int width, int height})? letterbox(
      CameraImage image, int rotationDegrees) {
    if (image.format.group != ImageFormatGroup.yuv420) return null;
    if (image.planes.length < 3) return null;
    final w = image.width, h = image.height;
    final ds = AngleEstimator.displaySize(rotationDegrees, w, h);
    final dW = ds[0], dH = ds[1];
    final r = math.min(inputSize / dH, inputSize / dW);
    final nw = (dW * r).toInt(), nh = (dH * r).toInt();
    const plane = inputSize * inputSize;
    final buf = Float32List(3 * plane)..fillRange(0, 3 * plane, 114);

    final yPlane = image.planes[0].bytes;
    final uPlane = image.planes[1].bytes;
    final vPlane = image.planes[2].bytes;
    // cv2.resize 좌표 관례: src = (dst + 0.5)·(원본/새 크기) − 0.5.
    final sx = dW / nw, sy = dH / nh;
    // T273: 축마다 미리 계산한 평면 위치(점마다 목록을 만들지 않는다).
    final col = AngleEstimator.planeOffsets(
        image, rotationDegrees, [for (int x = 0; x < dW; x++) x],
        vertical: false);
    final row = AngleEstimator.planeOffsets(
        image, rotationDegrees, [for (int y = 0; y < dH; y++) y],
        vertical: true);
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
          final yIdx = row.y[py] + col.y[px];
          final uvIdx = row.uv[py] + col.uv[px];
          if (yIdx >= yPlane.length ||
              uvIdx >= uPlane.length ||
              uvIdx >= vPlane.length) {
            continue;
          }
          ys += wgt * yPlane[yIdx];
          us += wgt * uPlane[uvIdx];
          vs += wgt * vPlane[uvIdx];
        }
        final rr = AngleEstimator.clampByte(ys + 1.402 * (vs - 128));
        final gg = AngleEstimator.clampByte(
            ys - 0.344136 * (us - 128) - 0.714136 * (vs - 128));
        final bb = AngleEstimator.clampByte(ys + 1.772 * (us - 128));
        final idx = oy * inputSize + ox;
        // PC는 cv2 BGR 그대로 넣는다 — 채널 0 = B, 1 = G, 2 = R.
        buf[idx] = bb.roundToDouble();
        buf[plane + idx] = gg.roundToDouble();
        buf[2 * plane + idx] = rr.roundToDouble();
      }
    }
    return (input: buf, ratio: r, width: dW, height: dH);
  }

  /// 출력 [N,85]를 상자로(화면 0~1). 격자 순서는 stride 8·16·32, 각 격자 안은 행(y) 바깥·
  /// 열(x) 안쪽 — 52²=2704, 26²=676, 13²=169, 합 3549. 쓰는 5개 클래스·점수 ≥ 0.4만
  /// 남기고 IoU 0.45 NMS(클래스 무관 — 같은 차가 car·truck 둘로 나오면 하나만).
  @visibleForTesting
  static List<VehicleBox> decode(
          List<List> rows, double ratio, int width, int height) =>
      decodeAll(rows, ratio, width, height).vehicles;

  /// COCO80의 사람.
  static const personCls = 0;

  /// [decode]와 같은 디코드로 차량과 사람을 나눠 낸다. NMS도 따로 한다.
  @visibleForTesting
  static ({List<VehicleBox> vehicles, List<VehicleBox> people}) decodeAll(
      List<List> rows, double ratio, int width, int height) {
    final vehicles = <VehicleBox>[];
    final people = <VehicleBox>[];
    var row = 0;
    for (final stride in _strides) {
      final n = inputSize ~/ stride;
      for (int gy = 0; gy < n; gy++) {
        for (int gx = 0; gx < n; gx++, row++) {
          if (row >= rows.length) break;
          final o = rows[row];
          final obj = (o[4] as num).toDouble();
          if (obj < scoreThreshold) continue; // 점수 = obj·cls ≤ obj
          var best = 5;
          for (int c = 6; c < o.length; c++) {
            if ((o[c] as num) > (o[best] as num)) best = c;
          }
          final score = obj * (o[best] as num).toDouble();
          final cls = best - 5;
          if (score < scoreThreshold) continue;
          final person = cls == personCls;
          if (!person && vehicleKindOf(cls) == null) continue;
          final cx = ((o[0] as num) + gx) * stride;
          final cy = ((o[1] as num) + gy) * stride;
          final bw = math.exp((o[2] as num).toDouble()) * stride;
          final bh = math.exp((o[3] as num).toDouble()) * stride;
          final kx = ratio * width, ky = ratio * height;
          (person ? people : vehicles).add(VehicleBox(
              cls,
              score,
              (cx - bw / 2) / kx,
              (cy - bh / 2) / ky,
              (cx + bw / 2) / kx,
              (cy + bh / 2) / ky));
        }
      }
    }
    return (vehicles: _nms(vehicles), people: _nms(people));
  }

  /// T251: 둘째 출력 [N,6]. 식과 NMS가 같고 종류가 하나(0)라 [decodeAll]의 people 칸으로 나온다.
  @visibleForTesting
  static List<VehicleBox> decodeObstacles(
          List<List> rows, double ratio, int width, int height) =>
      decodeAll(rows, ratio, width, height).people;

  static List<VehicleBox> _nms(List<VehicleBox> cands) {
    cands.sort((a, b) => b.score.compareTo(a.score));
    final kept = <VehicleBox>[];
    for (final c in cands) {
      if (kept.every((k) => boxIoU(k, c) <= nmsIoU)) kept.add(c);
    }
    // NMS는 PC처럼 자르기 전 좌표로, 화면 밖으로 나간 부분은 그 뒤에 자른다.
    double cl(double v) => v.clamp(0.0, 1.0);
    return [
      for (final k in kept)
        VehicleBox(k.cls, k.score, cl(k.x0), cl(k.y0), cl(k.x1), cl(k.y1))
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
