/// T253: 횡단 시작 문 — 연석에서 기다리는데 "진입"과 방향 지시가 나가던 문제.
///
/// 연석 바로 앞에 서면 사진만으로는 위(front/left/right)와 구별되지 않는다. 그래서
/// 걷는 중이고 위 점수가 확실할 때만 건너기 시작으로 보고, 그 밖의 위는 approach로
/// 낮춘다(`CurbFrontGate`와 같은 모양). approach라서 방향 음성·진동은 안 나가고,
/// 차량 확인은 켜져 있고, 길 안내도 막히지 않는다.
///
/// 판정표(사용자 승인 2026-12-27, 순수 Dart — 시간은 인자로 주입):
///   | # | 조건                                              | 결과     |
///   | 1 | 분류 라벨이 위가 아님                             | 그대로   |
///   | 2 | 직전 최종 상태가 위·hold(이미 건너는 중)          | 그대로   |
///   | 3 | 흔들림 값이 없음(센서 없음·멈춤)                  | 점수만 봄(>= [minScore]면 그대로) |
///   | 4 | 위 점수 >= [minScore] 그리고 흔들림 >= [minMotion] | 그대로   |
///   | 5 | 그 밖                                             | approach |
/// 3행은 2026-12-28에 "점수도 안 봄"에서 바꿈: 게임에서 센서가 끊긴 순간 점수 0.53~0.64로
/// 거짓 "진입"이 났다(실제 폰 12/27 기록 42번에는 값이 없던 적이 없음).
/// 2행 때문에 시작한 뒤에는 멈춰도 방향 안내가 이어진다(시작 문턱일 뿐이다).
/// 기준값은 12/14·12/24·12/26 기록 재생으로 정했다(횡단 35번, 거짓 진입 9 → 1번).
///
/// T280(2026-12-31, 시험용): 4행인데 노면 모델이 발밑(맨 아래 1/6)에서 횡단보도를 [minFoot]
/// 못 봤으면 approach — 횡단보도 옆을 걷기만 해도 "진입"이 났다(게임 recr1·recr2). 실제
/// 12/27 진입 12번은 그 순간 모두 0.96 이상이라 늦어지지 않는다. 노면 모델이 못 알아보는
/// 횡단보도에서 영영 막지 않게, 4행이 [footWait] 이어지면 통과시킨다.
///
/// T260(2026-12-28): **되돌리기.** 연석에 막 멈춘 순간에는 걷던 흔들림이 남아 거짓 시작이
/// 난다. 시작하면 신호 안내도 꺼진다. 그래서 시작한 지 [undoWindow] 안에 흔들림이
/// [undoMotion]보다 작은 채 [undoStill]만큼 이어지면 approach로 되돌린다.
/// 실제 횡단 46번에서 잘못 되돌림 0, 게임 3회 거짓 시작 13곳 중 11곳을 출발 전에 되돌림
/// (`train/crossing_t253/undo_check.py`). 흔들림 값이 없으면 되돌리지 않는다.
library;

import 'crossing_hold.dart';
import 'direction_resolver.dart';

class CrossingStartGate {
  /// 위 점수 = front+left+right 평균 확률의 합.
  static const minScore = 0.95;

  /// `StillnessDetector.motion`(m/s²). 12/26에 서서 기다릴 때는 대부분 1.0 아래,
  /// 건널 때는 101번 중 100번이 1.2 위였다.
  static const minMotion = 1.0;

  static const minFoot = 0.5;
  static const footWait = Duration(seconds: 2);

  /// 막힌 기록을 남기는 최소 간격.
  static const logInterval = Duration(seconds: 1);

  /// T260: 되돌리기 값(기록 재생으로 정함).
  static const undoWindow = Duration(seconds: 15);
  static const undoMotion = 0.3;
  static const undoStill = Duration(seconds: 2);

  DateTime? _startedAt;
  DateTime? _lowSince;

  /// T260: 분류 결과마다 [apply] 뒤에 부른다. true면 이번 상태를 approach로 되돌린다.
  bool shouldUndo(
      {required String current,
      required double? motion,
      required DateTime now}) {
    final started = _startedAt;
    if (started == null) return false;
    final crossing = DirectionResolver.isOnCrosswalk(current) ||
        current == CrossingHold.holdLabel;
    // 시작한 바로 그 장면에서는 [current]가 아직 approach다.
    if ((!crossing && now != started) ||
        now.difference(started) > undoWindow) {
      _startedAt = _lowSince = null;
      return false;
    }
    if (motion == null || motion >= undoMotion) {
      _lowSince = null;
      return false;
    }
    if (now.difference(_lowSince ??= now) < undoStill) return false;
    _startedAt = _lowSince = null;
    return true;
  }

  DateTime? _blockLogAt;
  DateTime? _footSince;
  DateTime? _footLast;

  /// [foot]: 최근 발밑 횡단보도 비율. 노면 안내가 꺼졌거나 오래됐으면 null(T280 확인 안 함).
  /// 이번 라벨과, 남길 것이 있으면 `start.gate` 기록 내용.
  ({String label, Map<String, Object?>? log}) apply(String label,
      {required String current,
      required double score,
      required double? motion,
      double? foot,
      required DateTime now}) {
    if (!DirectionResolver.isOnCrosswalk(label) ||
        DirectionResolver.isOnCrosswalk(current) ||
        current == CrossingHold.holdLabel) {
      return (label: label, log: null);
    }
    var why = [
      if (score < minScore) 'score',
      if (motion != null && motion < minMotion) 'motion',
    ].join(',');
    if (why.isEmpty && foot != null && foot < minFoot) {
      // 점수·흔들림이 1초 안으로 끊긴 것은 이어서 센다.
      final last = _footLast;
      if (last == null || now.difference(last) > const Duration(seconds: 1)) {
        _footSince = now;
      }
      _footLast = now;
      if (now.difference(_footSince!) < footWait) why = 'foot';
    }
    final values = {
      'score': double.parse(score.toStringAsFixed(3)),
      'mot': motion == null ? null : double.parse(motion.toStringAsFixed(3)),
      if (foot != null) 'foot': double.parse(foot.toStringAsFixed(2)),
      'from': label,
    };
    if (why.isEmpty) {
      _blockLogAt = null;
      _footLast = null;
      _startedAt = now;
      _lowSince = null;
      return (label: label, log: {'act': 'start', ...values});
    }
    final last = _blockLogAt;
    if (last != null && now.difference(last) < logInterval) {
      return (label: 'approach', log: null);
    }
    _blockLogAt = now;
    return (label: 'approach', log: {'act': 'wait', 'why': why, ...values});
  }
}
