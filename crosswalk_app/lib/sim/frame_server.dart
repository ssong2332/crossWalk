import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart'
    show CameraImageData, CameraImageFormat, CameraImagePlane;

/// T220 시뮬레이터 PR2: PC 렌더 서버 ↔ 앱 소켓 1개(설계서 `train/sim/t218/sim_build.md` §3).
///
/// 와이어 형식 (모든 정수 big-endian):
/// ```
/// 메시지 = [u32 길이 N][u8 종류][N-1 바이트 본문]      N = 종류 1바이트 + 본문
/// 종류 1 frame (PC → 앱): [i64 렌더 시각 ms][u16 w][u16 h][I420 w*h*3/2 바이트]
///                        I420 = Y(w*h) 다음 U(w/2*h/2) 다음 V(w/2*h/2). w·h는 짝수.
/// 종류 2 event (앱 → PC): UTF-8 JSON 한 줄(기록 파일과 같은 `EventLog.encodeLine`)
/// ```
/// 앱이 접속한다(`adb reverse tcp:47218 tcp:47218` 뒤 127.0.0.1:47218).
const int kSimPort = 47218;
const int kSimKindFrame = 1;
const int kSimKindEvent = 2;

/// 한 메시지 상한(1920×1080 I420 ≈ 3.1MB 여유). 넘으면 연결이 깨진 것으로 본다.
const int kSimMaxMessage = 16 * 1024 * 1024;
const int kSimMaxSide = 4096;

/// 소켓에서 받은 프레임 한 장.
class SimFrame {
  final int renderMs;
  final int width;
  final int height;
  final Uint8List i420;
  const SimFrame(this.renderMs, this.width, this.height, this.i420);

  /// 앱 카메라와 같은 yuv420(평면 3개)으로. 실기기와 같은 센서 회전(90)은
  /// `CameraScreen`이 컨트롤러가 없을 때 쓰는 기본값이라 여기서 줄 필요가 없다.
  CameraImage toCameraImage() {
    final ySize = width * height;
    final cw = width ~/ 2, ch = height ~/ 2;
    final cSize = cw * ch;
    final buf = i420.buffer;
    final o = i420.offsetInBytes;
    return CameraImage.fromPlatformInterface(CameraImageData(
      // raw 35 = Android ImageFormat.YUV_420_888(실기기 camerax와 같은 값).
      format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
      width: width,
      height: height,
      planes: [
        CameraImagePlane(
            bytes: Uint8List.view(buf, o, ySize),
            bytesPerRow: width,
            bytesPerPixel: 1,
            width: width,
            height: height),
        CameraImagePlane(
            bytes: Uint8List.view(buf, o + ySize, cSize),
            bytesPerRow: cw,
            bytesPerPixel: 1,
            width: cw,
            height: ch),
        CameraImagePlane(
            bytes: Uint8List.view(buf, o + ySize + cSize, cSize),
            bytesPerRow: cw,
            bytesPerPixel: 1,
            width: cw,
            height: ch),
      ],
    ));
  }
}

/// TCP 조각을 이어 붙여 메시지로 자른다(소켓과 분리 — 단위 시험용).
class SimFrameParser {
  final _pending = BytesBuilder(copy: false);

  /// 잘못된 프레임(크기 불일치·홀수 크기 등)을 버린 수.
  int dropped = 0;

  /// [chunk]를 더하고 완성된 프레임을 돌려준다. 길이가 상한을 넘으면 throw.
  List<SimFrame> add(List<int> chunk) {
    _pending.add(chunk);
    var data = _pending.takeBytes();
    final out = <SimFrame>[];
    var pos = 0;
    while (data.length - pos >= 4) {
      final bd = ByteData.sublistView(data, pos);
      final n = bd.getUint32(0);
      if (n < 1 || n > kSimMaxMessage) {
        throw FormatException('sim message length $n');
      }
      if (data.length - pos - 4 < n) break;
      final kind = data[pos + 4];
      // 프레임마다 새 버퍼 — 처리는 `_onFrame`이 돌아온 뒤에도 이어진다.
      final body = Uint8List.fromList(data.sublist(pos + 5, pos + 4 + n));
      pos += 4 + n;
      if (kind != kSimKindFrame) continue; // 모르는 종류는 건너뛴다
      final f = _frame(body);
      if (f == null) {
        dropped++;
      } else {
        out.add(f);
      }
    }
    if (pos < data.length) _pending.add(data.sublist(pos));
    return out;
  }

  static SimFrame? _frame(Uint8List body) {
    if (body.length < 12) return null;
    final bd = ByteData.sublistView(body);
    final ms = bd.getInt64(0);
    final w = bd.getUint16(8), h = bd.getUint16(10);
    if (w < 2 || h < 2 || w > kSimMaxSide || h > kSimMaxSide) return null;
    if (w.isOdd || h.isOdd) return null;
    if (body.length - 12 != w * h * 3 ~/ 2) return null;
    return SimFrame(ms, w, h, Uint8List.sublistView(body, 12));
  }
}

/// 메시지 하나를 와이어 바이트로.
Uint8List encodeSimMessage(int kind, List<int> body) {
  final out = Uint8List(5 + body.length);
  ByteData.sublistView(out).setUint32(0, 1 + body.length);
  out[4] = kind;
  out.setRange(5, out.length, body);
  return out;
}

/// 앱 쪽 연결: PC에 접속해 프레임을 [frames]로 내보내고, [sendEvent]로 사건을 올린다.
/// 끊기면 1초마다 다시 접속한다.
class SimFrameServer {
  SimFrameServer({this.host = '127.0.0.1', this.port = kSimPort});
  final String host;
  final int port;

  // broadcast: CameraScreen이 일시정지 때 구독을 끊고 재개 때 다시 듣는다.
  final _frames = StreamController<CameraImage>.broadcast();
  Stream<CameraImage> get frames => _frames.stream;

  // 12/21: 미리보기용 원본 프레임(SimPreview). 듣는 이가 없으면 안 만든다.
  final _raw = StreamController<SimFrame>.broadcast();
  Stream<SimFrame> get rawFrames => _raw.stream;

  Socket? _socket;
  bool _closed = false;
  Timer? _retry;

  bool get connected => _socket != null;

  void start() {
    if (_closed || _socket != null) return;
    _connect();
  }

  Future<void> _connect() async {
    _retry = null;
    try {
      final s = await Socket.connect(host, port,
          timeout: const Duration(seconds: 2));
      if (_closed) {
        s.destroy();
        return;
      }
      s.setOption(SocketOption.tcpNoDelay, true);
      _socket = s;
      final parser = SimFrameParser();
      s.listen(
        (chunk) {
          try {
            for (final f in parser.add(chunk)) {
              // 듣는 이가 없으면(카메라 화면 전·일시정지) 버린다 — 최신 프레임만 의미가 있다.
              if (_frames.hasListener) _frames.add(f.toCameraImage());
              if (_raw.hasListener) _raw.add(f);
            }
          } on FormatException {
            s.destroy();
            _lost();
          }
        },
        onError: (_) => _lost(),
        onDone: _lost,
        cancelOnError: true,
      );
    } catch (_) {
      _lost();
    }
  }

  void _lost() {
    _socket = null;
    if (_closed || _retry != null) return;
    _retry = Timer(const Duration(seconds: 1), _connect);
  }

  /// 사건 한 줄을 보낸다. 연결이 없으면 버린다(앱을 막지 않는다).
  void sendEvent(String jsonLine) {
    final s = _socket;
    if (s == null) return;
    try {
      s.add(encodeSimMessage(kSimKindEvent, utf8.encode(jsonLine)));
    } catch (_) {}
  }

  Future<void> close() async {
    _closed = true;
    _retry?.cancel();
    _socket?.destroy();
    _socket = null;
    await _frames.close();
    await _raw.close();
  }
}
