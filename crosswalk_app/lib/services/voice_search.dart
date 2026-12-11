import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// T231: 말로 검색 결과 — [text]가 null이면 [why]가 이유
/// (`mic_permission` / `no_recognizer` / `no_match`).
typedef VoiceResult = ({String? text, String? why});

/// T231: 목적지 말로 검색 — 한 번 듣고 인식한 문장을 돌려준다.
/// speech_to_text는 처음 누를 때 만든다(화면만 그리는 테스트는 플러그인을 건드리지 않음).
class VoiceSearch {
  VoiceSearch._();

  /// 테스트가 바꿔 끼우는 자리. null이면 실제 speech_to_text.
  @visibleForTesting
  static Future<VoiceResult> Function(String localeId)? debugListen;

  static SpeechToText? _stt;
  static Completer<String?>? _wait;

  static void _finish(String? words) {
    final w = _wait;
    if (w == null || w.isCompleted) return;
    final t = words?.trim() ?? '';
    w.complete(t.isEmpty ? null : t);
  }

  /// [localeId]는 `ko_KR`/`en_US`. 마이크 권한은 처음 부를 때 플러그인이 묻는다.
  static Future<VoiceResult> listenOnce(String localeId) async {
    final fake = debugListen;
    if (fake != null) return fake(localeId);
    final stt = _stt ??= SpeechToText();
    bool ok;
    try {
      // 콜백은 처음 성공한 initialize 때만 등록되므로 지금 기다리는 [_wait]를 본다.
      ok = await stt.initialize(
          // 블루투스 권한 창을 마이크 권한과 함께 띄우지 않는다(마이크 창만).
          options: [SpeechToText.androidNoBluetooth],
          onError: (_) => _finish(null),
          onStatus: (s) {
            if (s == SpeechToText.doneStatus) _finish(stt.lastRecognizedWords);
          });
    } catch (e) {
      debugPrint('VoiceSearch.initialize error: $e');
      ok = false;
    }
    if (!ok) {
      final perm = await stt.hasPermission.catchError((_) => false);
      return (text: null, why: perm ? 'no_recognizer' : 'mic_permission');
    }
    final done = _wait = Completer<String?>();
    try {
      await stt.listen(
          onResult: (r) {
            if (r.finalResult) _finish(r.recognizedWords);
          },
          listenOptions: SpeechListenOptions(
              localeId: localeId,
              listenFor: const Duration(seconds: 10),
              pauseFor: const Duration(seconds: 3),
              partialResults: false,
              cancelOnError: true,
              listenMode: ListenMode.search));
    } catch (e) {
      debugPrint('VoiceSearch.listen error: $e');
      _finish(null);
    }
    // 플랫폼이 끝 신호를 못 줘도 멈춰 있지 않게(듣기 10초 + 여유).
    final text = await done.future.timeout(const Duration(seconds: 15),
        onTimeout: () {
      unawaited(stt.cancel());
      return null;
    });
    return text == null ? (text: null, why: 'no_match') : (text: text, why: null);
  }
}
