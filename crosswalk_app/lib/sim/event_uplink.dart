import 'dart:convert';

import '../services/event_log.dart';

/// T220 시뮬레이터 PR2: 모든 `EventLog.log` 사건을 [send]로 PC에 올린다.
/// 기존 구독자(`tap`)는 먼저 그대로 부른다(덮어쓰지 않고 이어 붙임).
///
/// shortcut: `camera_screen.dart`의 점수 표시(`_setScoreEnabled`)가 tap을 직접
/// 대입해 켜고 끄면 이 연결이 끊긴다, 시뮬레이터에서 점수 표시를 쓰게 되면 tap을
/// 여러 구독자 목록으로 바꾼다.
void installEventUplink(void Function(String jsonLine) send,
    {EventLog? log}) {
  final target = log ?? EventLog.instance;
  final prev = target.tap;
  final clock = Stopwatch()..start();
  target.tap = (event, data, at) {
    prev?.call(event, data, at);
    send(simEventLine(at, clock.elapsedMilliseconds, event, data));
  };
}

/// 기록 파일과 같은 공통 키(`t` 벽시계 ms, `ms` 경과 ms, `ev` 사건 이름) + 데이터.
/// shortcut: 실수 반올림(`EventLog` 내부 `_clean`)은 하지 않는다, PC 쪽 비교가
/// 기록 파일과 글자까지 같아야 하면 `encodeLine`을 공개로 바꿔 그대로 쓴다.
String simEventLine(
    DateTime at, int ms, String event, Map<String, Object?> data) {
  final m = <String, Object?>{
    't': at.millisecondsSinceEpoch,
    'ms': ms,
    'ev': event,
  };
  data.forEach((k, v) => m[m.containsKey(k) ? '_$k' : k] = v);
  try {
    return jsonEncode(m, toEncodable: (o) => o is Enum ? o.name : '$o');
  } catch (_) {
    // NaN·무한대 등 JSON에 못 담는 값 — 데이터를 문자열로 바꿔 보낸다.
    return jsonEncode(
        m.map((k, v) => MapEntry(k, v is num || v == null ? '$v' : v)),
        toEncodable: (o) => '$o');
  }
}
