import 'direction_resolver.dart';

/// T103(2026-09-27, 사용자 확정): **"횡단 중" 유지.**
///
/// X형(대각선) 교차 횡단보도는 가운데에 줄무늬가 없는 구간이 있다. 그 구간에서
/// 분류기는 none(줄무늬 없음)이나 approach(멀리 줄무늬)를 내는데, 사용자는
/// 아직 건너는 중이다. 그래서 횡단보도 위에서 줄무늬가 사라지면 곧바로 상태를
/// 바꾸지 않고 "횡단 중"([holdLabel])으로 붙잡아 둔다.
///
/// 다 건넘은 6-class의 `crossed`가 따로 알려 주므로(위 -> crossed = "건넜습니다"),
/// crossed가 나오기 전의 none/approach는 건넌 것이 아니라고 본다.
///
/// 판정표(사용자 확정):
///   | 직전 상태           | 이번 판정       | 유지 경과 | 결과                        |
///   | 위(front/left/right) | none / approach | —         | hold 시작                   |
///   | hold                | none / approach | < 10초    | hold 유지                   |
///   | hold                | none / approach | >= 10초   | 해제, 이번 판정 그대로       |
///   | hold                | 위 / crossed    | —         | 해제, 이번 판정 그대로       |
///   | 그 외               | 무엇이든        | —         | 이번 판정 그대로             |
///
/// hold 동안에는 **방향 안내를 멈춘다**(사용자 확정) — 줄무늬가 없으면 각도·
/// 위치 모델 값이 의미가 없다. 호출부(`CameraScreen`)는 hold일 때 음성·진동
/// 안내(`FeedbackService.alert`)를 부르지 않는다. 그래서 FeedbackService가 기억하는
/// 직전 상태는 마지막 "위" 상태로 남고, 이어서 crossed가 오면 "건넜습니다"가,
/// 위가 다시 오면 아무 안내 없이(진입 안내는 approach -> 위에서만) 이어진다.
/// 10초가 지나 해제되면 위 -> none/approach가 되는데, 둘 다 침묵이다(T103·T93 표).
///
/// 10초: 보행 약 1m/s에서 줄무늬 없는 구간 약 10m. 추정값이라 실기기 뒤 조정.
///
/// T118(2026-10-17, 사용자 선택 A2): **발밑이 인도면 일찍 해제.** 10/16 기록
/// (183810)에서 횡단보도 끝에 섰다가 인도로 돌아섰는데 10초 동안 "횡단 중"이
/// 이어졌다(L1370~L1428, 8.5초부터 노면 앞 구역 인도+점자블록 0.96~1.0).
///   | hold 중 노면 앞 구역(인도+선형+점형)  | 결과                              |
///   | >= [groundReleaseRatio], [groundReleaseFrames]회 연속 | 다음 판정에서 해제, 이번 판정 그대로 |
///   | 그 밖                                  | 위 표대로(10초)                    |
/// X형 가운데 빈 구간은 아스팔트(차도)라 이 조건에 걸리지 않는다(추정).
/// 노면 판정은 노면·주의 구역 스위치 중 하나가 켜져 있어야 돈다 — 꺼져 있으면
/// 이 규칙도 쉬고 10초 규칙만 남는다. 이렇게 풀린 직후의 crossed는
/// `FeedbackService.noteHoldReleasedByGround`가 "건넜습니다"를 지킨다.
///
/// T140(2026-10-27, 사용자 승인 "전부 추천대로 진행하자"): **오래 건넌 뒤 발밑
/// 인도로 풀리면 "건넜습니다".** 10/27 낮 기록(121630)에서 분류기가 맞은편 끝에서
/// crossed를 거의 내지 않아(끝 10곳 crossed 평균 최대 0.01~0.53, 기준 0.55)
/// 실제 끝 10곳이 모두 hold → 발밑 인도 해제 → none으로 조용히 끝났다.
///   | 발밑 인도로 해제될 때 위 지속([releasedOnDuration]) | 결과                 |
///   | >= [groundReleaseCrossedMinOn]                       | "건넜습니다" 요청    |
///   | 그 밖(또는 모름)                                     | 지금처럼 침묵        |
/// 위 지속 = 최종 상태가 위가 아닌 곳(hold 제외)에서 위로 들어온 시각부터 해제
/// 시각까지. 그 사이 위 ↔ hold 오감은 이어진 것으로 본다. 10초 만료 해제는 바꾸지
/// 않는다. 6초는 추정값 — 기록 적용 결과는 `docs/Tasks.md` T140.
///
/// T235(사용자 요청 2026-12-17 "찾은 문제도 앱에서 해결"): **끝 장면 직후의 hold는 건넘.**
/// 12/14 기록에서 끝 안내 없이 끝난 7곳 중 4곳은 분류기가 끝 장면을 봤다(crossed 원값
/// 0.88~0.99, 5장 평균 1등) — 그러나 평균이 0.46~0.52라 crossed 기준 0.55에 못 닿은 채
/// none(기준 0.40)이 먼저 와서 hold로 갔다(`train/field_1214/report.md` 1번).
///   | 위 -> none/approach(hold가 시작될 순간) | 결과            |
///   | 직전 [crossedHintWindow] 안에 평균 1등이 crossed | hold 3초 뒤 crossed(건넘) |
///   | 그 밖                                   | 위 표대로 hold  |
/// 기록 재적용(`train/field_1214/replay_crossed.md`): 12/14 4/7 살림·횡단 중간 hold
/// 4곳 중 오발동 0, 시뮬 4/6 살림·오발동 0. 1.0~3.0초 모두 같은 결과라 1.5초로 정함.
/// 2026-12-23(사용자 승인): 이 경로도 [crossedDelay]만큼 붙잡은 뒤 낸다(시뮬 M1에서 차도
/// 끝 3.5m 전에 바로 crossed). 그사이 위가 보이면 취소, [holdDuration]을 넘기면 안 낸다.
///
/// T242(2026-12-23, 사용자 승인): **crossed를 3초 붙잡았다가 낸다.** 분류기는 인도에
/// 올라섰을 때가 아니라 건너편 연석이 앞에 보일 때 crossed를 낸다. 실제 횡단 42건
/// 사진에서 crossed 뒤 발이 인도에 오르기까지 중앙 2.0초·90% 2.9초(추정)였다.
///   | 직전 상태 | 이번 판정                    | crossed 뒤 경과 | 결과                  |
///   | 위 / hold | crossed                      | —               | hold(경과를 셈)       |
///   | hold      | none / approach / crossed    | < 3초           | hold, 발밑 해제도 쉼  |
///   | hold      | none / approach / crossed    | 3초 ~ 10초      | crossed("건넜습니다") |
///   | hold      | none / approach / crossed    | >= 10초         | 이번 판정 그대로      |
///   | hold      | 위                           | —               | 취소, 위              |
/// 3초 ~ 10초인 까닭: 판정이 끊겼다 오래 뒤에 이어지면 늦은 "건넜습니다"를 내지 않는다.
/// 3초는 추정값이다. 연석 앞에서 멈추거나 느리게 걸으면 3초도 이를 수 있다.
///
/// T253(2026-12-27, 사용자 승인): **'건넘' 한 장 증거.** 평균 1등이 crossed가 못 돼
/// "건넜습니다"가 빠진 횡단을 살린다(12/26 빠진 4번 중 2번, 3일 기록 거짓 0).
///   | hold 중, 시작 1초 전부터 한 장 crossed >= [crossedRawMin]                | 결과    |
///   | [crossedRawCount]장 이상, 첫 장과 hold 시작에서 모두 [crossedDelay] 지남 | crossed |
///   | 그 밖                                                                    | 위 표대로 |
///
/// T262(2026-12-28, 사용자 승인): **발밑이 인도로 [footStable] 이어진 뒤에 건넘을 낸다.**
/// 3초 고정이라 천천히 걸으면(게임 0.6m/s) 연석 0.7~0.9m 앞 차도에서, 12/27 19:05:08에는
/// 차도 가장자리에서 "다 건넜어요"가 나왔다. 위의 세 길(crossed·한 장 증거·오래 건넌 뒤 발밑
/// 해제) 모두에 건다.
///   | 건넘을 내려는 순간                                | 결과           |
///   | 노면 판정이 없거나 [footStale]보다 오래됨          | 종전대로 낸다  |
///   | 발밑 인도+블록 >= [groundReleaseRatio]가 이어짐    | 낸다           |
///   | 그 밖                                              | hold           |
///   | hold 시작 [holdDuration]이 지남                    | 기다림 끝, 낸다 |
/// 기록 재적용: `train/sim_match/scripts/crossed_wait.py`(실제 11번 차도 1 → 0, 중앙 1.0초 늦음).
class CrossingHold {
  /// T262: 발밑 인도가 이어져야 하는 시간. 노면 판정이 이보다 오래되면 보지 않는다.
  static const Duration footStable = Duration(milliseconds: 2500);
  static const Duration footStale = Duration(seconds: 2);

  DateTime? _footAt, _footSince, _footWaitFrom;
  Duration? _footWaited;

  /// T262: 바로 직전 [apply]가 발밑을 기다린 끝에 hold를 풀었으면 기다린 시간.
  Duration? get footWaited => _footWaited;

  /// T262: 노면 판정마다 발밑(맨 아래 1/6 줄)의 인도+블록 비율을 넣는다.
  void noteFoot(double ground, DateTime now) {
    final last = _footAt;
    if (last != null && now.difference(last) > footStale) _footSince = null;
    _footAt = now;
    _footSince = ground >= groundReleaseRatio ? _footSince ?? now : null;
  }

  bool _waitFoot(DateTime now) {
    final since = _since, last = _footAt, ground = _footSince;
    if (since == null ||
        now.difference(since) >= holdDuration ||
        last == null ||
        now.difference(last) > footStale ||
        (ground != null && now.difference(ground) >= footStable)) {
      return false;
    }
    _footWaitFrom ??= now;
    return true;
  }

  /// 발밑을 기다리다 [holdDuration]을 막 넘겼는가(판정이 오래 끊긴 것은 아님).
  bool _footTimedOut(DateTime? since, DateTime now) =>
      _footWaitFrom != null &&
      since != null &&
      now.difference(since) < holdDuration + footStale;

  /// T242: crossed를 붙잡는 시간.
  static const Duration crossedDelay = Duration(seconds: 3);

  static const Duration holdDuration = Duration(seconds: 10);

  /// T235: hold 시작 순간 이 시간 안에 평균 1등이 crossed였으면 건넘으로 본다.
  static const Duration crossedHintWindow = Duration(milliseconds: 1500);

  DateTime? _crossedBestAt;
  bool _endedByCrossedHint = false;
  bool _crossedByHint = false;

  /// T235: 분류기가 돈 프레임마다 평균 1등이 crossed였으면(기준 미달 포함) 부른다.
  void noteCrossedBest(DateTime now) => _crossedBestAt = now;

  /// T235: 바로 직전 [apply]가 끝 장면 힌트로 시작한 기다림 끝에 crossed를 냈는가.
  bool get endedByCrossedHint => _endedByCrossedHint;

  /// T253: '건넘' 증거로 세는 한 장 확률과 필요한 장 수.
  static const double crossedRawMin = 0.5;
  static const int crossedRawCount = 2;

  /// T253: hold 시작 이만큼 전부터의 증거를 센다.
  static const Duration crossedRawLead = Duration(seconds: 1);

  final List<DateTime> _crossedRawAt = [];
  bool _endedByCrossedRaw = false;

  /// T253: 바로 직전 [apply]가 한 장 증거로 crossed를 냈는가.
  bool get endedByCrossedRaw => _endedByCrossedRaw;

  /// T253: 분류기가 돈 프레임마다 [apply]보다 먼저 이번 장의 crossed 확률을 넣는다.
  void noteCrossedRaw(double probability, DateTime now) {
    _crossedRawAt.removeWhere(
        (t) => now.difference(t) > holdDuration + crossedRawLead);
    if (probability >= crossedRawMin) _crossedRawAt.add(now);
  }

  bool _hasCrossedRaw(DateTime now) {
    final since = _since;
    if (since == null || now.difference(since) < crossedDelay) return false;
    final from = since.subtract(crossedRawLead);
    final seen = _crossedRawAt.where((t) => !t.isBefore(from));
    return seen.length >= crossedRawCount &&
        now.difference(seen.first) >= crossedDelay;
  }

  /// T118: 인도+점자블록 비율 기준(추정값, 실기기 뒤 조정).
  static const double groundReleaseRatio = 0.5;

  /// T118: 연속 횟수. 노면 판정은 약 0.5초마다 한 번이다(처리 프레임 10개 중 1개).
  static const int groundReleaseFrames = 2;

  /// T140: 발밑 인도 해제 때 "건넜습니다"를 낼 최소 위 지속(추정값).
  static const Duration groundReleaseCrossedMinOn = Duration(seconds: 6);

  /// hold 상태를 나타내는 라벨. 분류기 라벨과 겹치지 않는다.
  static const String holdLabel = 'hold';

  DateTime? _since;
  DateTime? _crossedAt;
  int _groundStreak = 0;
  bool _releasedByGround = false;

  bool get isHolding => _since != null;

  /// T118: 바로 직전 [apply]가 "발밑이 인도"라서 hold를 풀었는가.
  bool get releasedByGround => _releasedByGround;

  /// T118 보완: [releasedByGround]일 때 그 hold가 시작된 시각(그 밖에는 null).
  DateTime? get releasedHoldStartedAt => _releasedHoldStartedAt;
  DateTime? _releasedHoldStartedAt;

  /// T140: 최종 상태가 위로 들어온 시각(위 ↔ hold 동안 유지). 위·hold가 아니면 null.
  DateTime? _onSince;

  /// T174: [_onSince] 읽기 전용(끝 규칙의 '진입 후 경과' 기준).
  DateTime? get onSince => _onSince;

  /// T140: [releasedByGround]일 때 위 지속(위로 들어온 뒤 해제까지). 그 밖에는 null.
  Duration? get releasedOnDuration => _releasedOnDuration;
  Duration? _releasedOnDuration;

  /// T140: [releasedByGround]이고 [releasedOnDuration] >= [groundReleaseCrossedMinOn].
  bool get releasedAfterLongCrossing =>
      _releasedOnDuration != null &&
      _releasedOnDuration! >= groundReleaseCrossedMinOn;

  /// T118: hold 중 노면 판정 한 번. [sidewalkAndBlocks]는 노면 앞 구역의
  /// 인도+선형+점형 비율. hold가 아니면 셈을 비운다.
  void noteGround(double sidewalkAndBlocks) {
    if (_since == null) {
      _groundStreak = 0;
      return;
    }
    _groundStreak =
        sidewalkAndBlocks >= groundReleaseRatio ? _groundStreak + 1 : 0;
  }

  /// 직전 최종 상태 [current]와 이번 판정 [detected]로 실제로 쓸 상태를 낸다.
  String apply(String current, String detected, DateTime now) {
    _endedByCrossedRaw = false;
    _footWaited = null;
    final since = _since;
    final raw = _hasCrossedRaw(now);
    final label = _apply(current, detected, now, raw);
    // 새로 시작한 hold에는 아직 3초가 안 지나 raw가 없다.
    final timedOut = (label == 'none' || label == 'approach') &&
        !_releasedByGround &&
        _footTimedOut(since, now);
    final end = raw && (label == holdLabel ? !_waitFoot(now) : timedOut);
    final from = _footWaitFrom;
    if (from != null && (end || label != holdLabel)) {
      _footWaited = now.difference(from);
      _footWaitFrom = null;
    }
    if (!end) return label;
    _endedByCrossedRaw = true;
    _since = null;
    _crossedAt = null;
    _crossedBestAt = null;
    _crossedByHint = false;
    _groundStreak = 0;
    _trackOn(current, 'crossed', now);
    return 'crossed';
  }

  String _apply(String current, String detected, DateTime now, bool raw) {
    _releasedByGround = false;
    _releasedHoldStartedAt = null;
    _releasedOnDuration = null;
    _endedByCrossedHint = false;
    final gap = detected == 'none' || detected == 'approach';
    final wasOn = DirectionResolver.isOnCrosswalk(current) ||
        (current == holdLabel && _since != null);
    if (!wasOn || DirectionResolver.isOnCrosswalk(detected)) {
      _crossedAt = null;
      _crossedByHint = false;
    }
    if (wasOn && detected == 'crossed') _crossedAt ??= now;
    final hint = _crossedBestAt;
    if (gap &&
        _since == null &&
        DirectionResolver.isOnCrosswalk(current) &&
        hint != null &&
        now.difference(hint) <= crossedHintWindow) {
      _crossedAt = now;
      _crossedByHint = true;
      _crossedBestAt = null;
    }
    final crossedAt = _crossedAt;
    if (crossedAt != null) {
      final waited = now.difference(crossedAt);
      if (waited < crossedDelay) {
        _since ??= now;
        return holdLabel;
      }
      if (_waitFoot(now)) return holdLabel;
      _crossedAt = null;
      if (waited < holdDuration || _footTimedOut(_since, now)) {
        detected = 'crossed';
        _endedByCrossedHint = _crossedByHint;
      }
      _crossedByHint = false;
    } else if (gap && wasOn) {
      _since ??= now;
      final onSince = _onSince;
      // 한 장 증거가 있으면 말없이 풀지 않는다 — [apply]가 발밑을 보고 건넘을 낸다.
      if (_groundStreak >= groundReleaseFrames &&
          !raw &&
          (onSince == null ||
              now.difference(onSince) < groundReleaseCrossedMinOn ||
              !_waitFoot(now))) {
        _releasedByGround = true;
        _releasedHoldStartedAt = _since;
        if (_onSince != null) _releasedOnDuration = now.difference(_onSince!);
      } else if (now.difference(_since!) < holdDuration) {
        return holdLabel;
      }
    }
    _since = null;
    _groundStreak = 0;
    _trackOn(current, detected, now);
    return detected;
  }

  /// T140: 이번 결과 [result]로 위 지속 시작 시각을 갱신한다(hold 반환 경로는 유지).
  void _trackOn(String current, String result, DateTime now) {
    if (!DirectionResolver.isOnCrosswalk(result)) {
      _onSince = null;
    } else if (!DirectionResolver.isOnCrosswalk(current) &&
        current != holdLabel) {
      _onSince = now;
    } else {
      _onSince ??= now;
    }
  }
}
