import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/widgets.dart';

/// T271: 게임에서 받은 카메라 그림을 앱 화면에 보인다. 카메라 플러그인이 없어 미리보기가 검게
/// 나와, 녹화에서 앱이 무엇을 보는지·바닥 길이 어디에 그려지는지 볼 수 없었다(12/30 사용자 지적).
/// 보이기만 한다 — 앱의 판정은 원본 프레임을 그대로 쓴다.
class SimPreview extends StatefulWidget {
  const SimPreview(this.frames, {super.key});
  final Stream<CameraImage> Function() frames;

  @override
  State<SimPreview> createState() => _SimPreviewState();
}

class _SimPreviewState extends State<SimPreview> {
  static const _every = Duration(milliseconds: 150);
  StreamSubscription<CameraImage>? _sub;
  final _since = Stopwatch()..start();
  bool _busy = false, _first = true;
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _sub = widget.frames().listen(_onFrame);
  }

  void _onFrame(CameraImage f) {
    if (_busy || !_first && _since.elapsed < _every) return;
    _busy = true;
    _first = false;
    _since.reset();
    final p = simPreviewPixels(f);
    ui.decodeImageFromPixels(p.rgba, p.width, p.height, ui.PixelFormat.rgba8888,
        (image) {
      _busy = false;
      if (!mounted) return image.dispose();
      final old = _image;
      setState(() => _image = image);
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
  Widget build(BuildContext context) => RawImage(image: _image, fit: BoxFit.fill);
}

/// yuv420 프레임을 가로·세로 반으로 줄이고 센서 회전(시계 방향 90도)만큼 세운 RGBA.
({Uint8List rgba, int width, int height}) simPreviewPixels(CameraImage f) {
  final w = f.height ~/ 2, h = f.width ~/ 2;
  final yp = f.planes[0], up = f.planes[1], vp = f.planes[2];
  final out = Uint8List(w * h * 4);
  var o = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      // 세운 그림의 (x, y) = 원본의 (y, 아래에서 x). 반으로 줄여 색 평면과 칸이 같다.
      final cy = w - 1 - x;
      final l = yp.bytes[cy * 2 * yp.bytesPerRow + y * 2];
      final u = up.bytes[cy * up.bytesPerRow + y * (up.bytesPerPixel ?? 1)] - 128;
      final v = vp.bytes[cy * vp.bytesPerRow + y * (vp.bytesPerPixel ?? 1)] - 128;
      out[o++] = (l + 1.402 * v).round().clamp(0, 255);
      out[o++] = (l - 0.344 * u - 0.714 * v).round().clamp(0, 255);
      out[o++] = (l + 1.772 * u).round().clamp(0, 255);
      out[o++] = 255;
    }
  }
  return (rgba: out, width: w, height: h);
}
