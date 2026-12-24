import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'frame_server.dart';

/// 시뮬레이터에서 받은 프레임을 카메라 미리보기 자리에 그린다(실기기 `CameraPreview` 대신).
/// 12/21 사용자: "게임 속 폰에 실제 폰처럼 카메라 배경과 인식 상자가 보여야 한다".
/// 배포 빌드는 이 파일을 import하지 않는다(sim_import_boundary_test).

/// I420 → RGBA. PC 쪽 `harness.rgb_to_i420`(JPEG 전범위 BT.601)의 역.
Uint8List i420ToRgba(Uint8List i420, int w, int h) {
  final out = Uint8List(w * h * 4);
  final cw = w ~/ 2;
  final uo = w * h, vo = uo + cw * (h ~/ 2);
  for (var y = 0; y < h; y++) {
    final crow = (y >> 1) * cw;
    for (var x = 0; x < w; x++) {
      final yy = i420[y * w + x].toDouble();
      final u = i420[uo + crow + (x >> 1)] - 128.0;
      final v = i420[vo + crow + (x >> 1)] - 128.0;
      final o = (y * w + x) * 4;
      out[o] = (yy + 1.402 * v).round().clamp(0, 255);
      out[o + 1] = (yy - 0.344136 * u - 0.714136 * v).round().clamp(0, 255);
      out[o + 2] = (yy + 1.772 * u).round().clamp(0, 255);
      out[o + 3] = 255;
    }
  }
  return out;
}

class SimPreview extends StatefulWidget {
  const SimPreview({super.key, required this.frames});

  /// 센서 방향(가로) 프레임. 화면에는 시계 방향 90° 돌려 세운다(harness.display_to_sensor의 역).
  final Stream<SimFrame> frames;

  /// 변환 비용 때문에 최대 5장/초만 그린다(인식은 모든 프레임을 그대로 받음).
  static const minGap = Duration(milliseconds: 200);

  @override
  State<SimPreview> createState() => _SimPreviewState();
}

class _SimPreviewState extends State<SimPreview> {
  StreamSubscription<SimFrame>? _sub;
  ui.Image? _image;
  bool _busy = false;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _sub = widget.frames.listen(_onFrame);
  }

  void _onFrame(SimFrame f) {
    final now = DateTime.now();
    if (_busy || now.difference(_last) < SimPreview.minGap) return;
    _busy = true;
    _last = now;
    ui.decodeImageFromPixels(i420ToRgba(f.i420, f.width, f.height), f.width,
        f.height, ui.PixelFormat.rgba8888, (img) {
      _busy = false;
      if (!mounted) {
        img.dispose();
        return;
      }
      final old = _image;
      setState(() => _image = img);
      old?.dispose();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    if (img == null) return const SizedBox.shrink();
    // 실기기 `_buildFullBleedPreview`처럼 화면을 꽉 채움(BoxFit.cover).
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: RotatedBox(quarterTurns: 1, child: RawImage(image: img)),
      ),
    );
  }
}
