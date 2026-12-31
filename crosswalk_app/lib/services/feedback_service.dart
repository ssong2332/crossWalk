import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:vibration/vibration.dart';
import '../localization/app_strings.dart';
import 'audio_policy.dart';
import 'direction_repeat_timer.dart';
import 'event_log.dart';
import 'direction_resolver.dart';
import 'route_nav.dart' show headingOkMessage;
import 'stillness_detector.dart';
import 'surface_guide.dart';
import 'vehicle_approach.dart';
import 'vib_module.dart';
import 'vibration_level_dwell.dart';

/// T108 Q1: 보류한 회복 안내를 어떻게 할지([FeedbackService.decideHeldRecovery]).
enum HeldRecoveryVerdict { wait, speak, cancel, expire }

/// T230(사용자 결정 2026-12-11): 폰 진동의 긴급도 — 급할수록 길고 빠르게.
/// 주의 = 짧게 1번, 경고 = 짧게 빠르게 3번, 긴급 = 길게 3번.
/// 이탈 방향 진동(반복 간격 0.6/0.35/0.3초, T139·T146)은 이미 단계별로 빨라지므로 그대로.
/// T255(사용자 승인 2026-12-27): 말이 없는 장애물(warn)과 겹치지 않게, 경로가 틀림(route) =
/// 짧게 2번, 오토바이·자전거(bike) = 길고 짧게 1번씩을 나눴다.
enum Urgency { info, route, bike, warn, urgent }

List<int> urgencyPattern(Urgency u) => switch (u) {
      Urgency.info => const [0, 80],
      Urgency.route => const [0, 120, 80, 120],
      Urgency.bike => const [0, 300, 120, 100],
      Urgency.warn => const [0, 120, 80, 120, 80, 120],
      Urgency.urgent => const [0, 450, 100, 450, 100, 450],
    };

class FeedbackService {
  final FlutterTts _tts = FlutterTts();

  // T61: 오디오 우선순위 정책 (docs/AudioPolicy.md). 판정 로직은 플러그인에
  // 의존하지 않는 순수 클래스로 분리해 두었다 — 이 파일은 "지금 말해도 되는가"를
  // 물어보기만 한다. 이 파일의 경쟁 상태 보증(_speechGeneration, _vibrationTimer)은
  // 그대로 유지된다.
  @visibleForTesting
  final AudioPolicy audioPolicy = AudioPolicy();
  @visibleForTesting
  final VibrationPolicy vibrationPolicy = VibrationPolicy();

  /// T153: BLE 좌우 진동 모듈(개발 설정, 기본 꺼짐). null이면 종전과 똑같이 폰만
  /// 울린다. 붙어 있어도 연결이 아니면 폰으로 낸다(`vib`의 `out`=phone).
  VibModuleController? _vibModule;

  /// T153: 모듈이 연결된 동안 폰 진동도 함께 낼지. 기본 false = 모듈만.
  bool vibModuleWithPhone = false;

  /// T153: 모듈을 붙이거나(설정 켬) 뗀다(null, 설정 끔). 연결·끊김이 바뀔 때
  /// 음성으로 한 번 알린다(`docs/HardwarePlan.md` §4 고장 시 동작).
  void attachVibModule(VibModuleController? module) {
    _vibModule?.onLinkAnnounce = null;
    _vibModule?.onNotFoundAnnounce = null;
    _vibModule = module;
    module?.onLinkAnnounce = _announceVibModule;
    // C: 켰는데 못 찾으면 한 번 — 이후 진동은 [_sendToVibModule]이 'phone'으로 폰에서 낸다.
    module?.onNotFoundAnnounce = () => unawaited(_speak(
        AppStrings.of(_language).vibModuleNotFoundMessage,
        priority: FeedbackPriority.p1));
  }

  void _announceVibModule(bool connected) {
    final strings = AppStrings.of(_language);
    unawaited(_speak(
        connected ? strings.vibModuleConnectedMessage : strings.vibModuleLostMessage,
        priority: FeedbackPriority.p1));
  }

  /// T153: 진동 1번을 모듈로 보내 본다. 모듈이 없으면 null(종전 경로), 보냈으면
  /// 'ble', 붙어 있지만 연결이 아니면 'phone'(폰으로 대체).
  String? _sendToVibModule(String kind, List<int> pattern, {String? src}) {
    final module = _vibModule;
    if (module == null) return null;
    return module.send(kind, pattern, src: src) ? 'ble' : 'phone';
  }

  /// T142: 같은 방향 이탈 진동을 경고 호출 주기와 따로 울리는 타이머.
  @visibleForTesting
  late final DirectionRepeatTimer directionTimer =
      DirectionRepeatTimer(onDue: _onDirectionDue, timerFactory: timerFactory);

  /// T157 P1: 진동 박자 단계를 한 단계씩, 단계마다 최소 700ms 내린다(음성은 그대로).
  /// T160: 단계가 0/2뿐이라 2 → 0 바로(700ms 유지는 그대로).
  @visibleForTesting
  final VibrationLevelDwell levelDwell = VibrationLevelDwell();

  /// T142: 테스트가 시계·타이머를 바꿔 끼운다. [directionTimer]를 처음 쓰기 전에 정한다.
  @visibleForTesting
  DateTime Function() clock = DateTime.now;
  @visibleForTesting
  Timer Function(Duration, void Function())? timerFactory;

  // T146: T82 `SeverityLatch`(심함→약함 2초 대기)는 쓰지 않는다. 단계를 보정각 |c|와
  // 경계마다 3° 떨림 방지([DirectionResolver.deviationLevel])로 정한다 — 10/28 실기기에서
  // 단계 1 다음 같은 방향 0으로 내려간 경우가 2번뿐이었다(F 31번,
  // `train/field_1028/report_angle.md` §1 원인 D). 2초 안에 각도가 9° 밑으로 내려가
  // 직진이 되어 '느려짐'이 느껴질 틈이 없었다. T82가 막던 재발화는 T120 6초 묶음이
  // 같은 방향 하강·재상승을 묶고, 입력이 EMA 평활 각도라 튐이 작다(T88 주석).

  /// T133: 가속도로 판단한 '서 있음'. 서 있으면 같은 방향 음성 반복을 멈춘다
  /// ([decideMessage]). 표본은 `CameraScreen`이 [addAccelerometer]로 넣는다.
  @visibleForTesting
  final StillnessDetector stillness = StillnessDetector();

  /// T146 C: 지금 서 있는가(`CameraScreen`이 각도·위치 평활과 반대 전환 지연에 쓴다).
  bool isStillAt(DateTime now) => stillness.isStillAt(now);

  /// T253: 횡단 시작 문이 쓰는 흔들림 값(센서가 없거나 멈췄으면 null).
  double? motionAt(DateTime now) => stillness.motionAt(now);

  /// T137(사용자 승인 결정 5): 흔들림 값(`mot`)을 남기는 간격. `still`은 바뀌는
  /// 순간에만 남아 0.35~0.6 사이 분포를 볼 수 없었다(`train/field_1026/report.md`).
  static const motionLogInterval = Duration(seconds: 1);
  DateTime? _lastMotionLogAt;

  /// T133: 가속도 표본 하나(m/s², 중력 포함). 서 있음이 바뀌면 `still`을 남긴다.
  /// T137: 기록 남기기가 켜져 있으면 [motionLogInterval]마다 `mot` 한 줄(값, 서 있음).
  /// 판정·기준값은 바꾸지 않는다.
  void addAccelerometer(double x, double y, double z, DateTime now) {
    final changed = stillness.add(x, y, z, now);
    _logMotion(now);
    if (!changed) return;
    // T178: 서 있음이 바뀌면(시작·끝) 정지 중 끝 확인 문구 1회 기록을 비운다.
    _stillEdgeDevSaid = null; // T183 G4: 같은 방식으로 비운다.
    _stillVibSide = null; // T194 A: 같은 방식으로 비운다.
    _noteStillSpan(stillness.isStill, now);
    final mot = stillness.motion;
    EventLog.instance.log('still', {
      'on': stillness.isStill,
      if (mot != null) 'mot': double.parse(mot.toStringAsFixed(3)),
    });
    // T136(사용자 승인 A안): 좌우 진동이 같아 서 있는 동안 방향을 알 수 없다.
    // 걸음을 뗄 때 이탈이 이어지고 있으면 다음 판정에서 방향 경고를 한 번 말한다.
    final raw = _lastRawClass;
    _stillOffPending =
        !stillness.isStill && (raw == 'left' || raw == 'right');
  }

  /// T157 A: 서 있던 구간(시작, 끝 — 아직 서 있으면 null). 발밑 인도 해제 때 위에서
  /// 걸은 시간을 재는 데 쓴다. [stillSpanKeep]보다 오래된 것은 버린다.
  final List<(DateTime, DateTime?)> _stillSpans = [];
  static const stillSpanKeep = Duration(minutes: 5);

  void _noteStillSpan(bool still, DateTime now) {
    if (still) {
      _stillSpans.add((now, null));
    } else if (_stillSpans.isNotEmpty && _stillSpans.last.$2 == null) {
      _stillSpans.last = (_stillSpans.last.$1, now);
    }
    final cutoff = now.subtract(stillSpanKeep);
    _stillSpans.removeWhere((e) => e.$2 != null && e.$2!.isBefore(cutoff));
  }

  /// T157 A: [from]~[to] 사이에 서 있던 시간(`still` 기준). 센서가 멈춰 끝이 안 난
  /// 구간은 [to]까지로 본다(추정 — 그동안 표본이 없으면 서 있었는지 알 수 없다).
  @visibleForTesting
  Duration stillTimeBetween(DateTime from, DateTime to) {
    var total = Duration.zero;
    for (final (a, b) in _stillSpans) {
      final start = a.isAfter(from) ? a : from;
      final end = b == null || b.isAfter(to) ? to : b;
      if (end.isAfter(start)) total += end.difference(start);
    }
    return total;
  }

  void _logMotion(DateTime now) {
    if (!EventLog.instance.enabled) return;
    final mot = stillness.motion;
    if (mot == null) return;
    final last = _lastMotionLogAt;
    if (last != null && now.difference(last) < motionLogInterval) return;
    _lastMotionLogAt = now;
    EventLog.instance.log('mot', {
      'mot': double.parse(mot.toStringAsFixed(3)),
      'still': stillness.isStill,
    });
  }

  /// T136: 서 있음이 풀린 순간 이탈(left/right) 중이었다 — 다음 [decideMessage]
  /// 한 번에만 쓰고 비운다. 그 판정이 같은 방향이면 T120 6초 묶음에 막히지 않고
  /// 말한다(`say.force` why=still_off).
  bool _stillOffPending = false;

  /// 화면 표시용 — 지금 이탈 단계가 1 이상('즉시' 문구)인가.
  bool get isSevere => (_frameDeviationLevel ?? 0) >= 1;

  /// T84: '크게 벗어남'('즉시' 문구) 판정 각도(도). 이 값 이상 틀어지면 심함.
  /// 근거(누수 없는 CV, left/right 354장, 정답=|기하각도|>=30):
  ///   20도 재현율 89%/정밀도 90%, **25도 82%/92%**, 30도 72%/94%.
  /// T146(오케스트레이터 확정 (a)안): 단계 1 기준([DirectionResolver.level1Degrees],
  /// 20)과 같다 — 단계 1 이상이면 '즉시' 문구. 종전 25.
  /// T160: 29(단계 1 = 2 경계, 강 = 단계 2만 '즉시'). T162: 35.
  static const double severeAngleDegrees = DirectionResolver.level1Degrees;

  DateTime? _lastAlertTime;
  String? _lastAlertClass;
  // T120(사용자 확정 2026-10-20): 마지막으로 **말한** 이탈 경고의 단계
  // ([deviationLevel]). 같은 방향이면 이 값보다 올라갈 때만 6초 묶음을 깬다.
  int? _lastAlertLevel;
  bool _lastAlertAtEdge = false;

  /// T260: 같은 방향 묶음 안이라도, 가장자리에 처음 닿으면 마지막 말 뒤 이만큼 지나 말한다.
  static const Duration edgeAfter = Duration(seconds: 2);

  /// T132 ④: 이번 프레임의 이탈 단계([deviationLevel]) — 말했는지와 무관하게
  /// [decideMessage]가 정한 값. left/right가 아니면 null. 진동 반복 간격에 쓴다.
  int? _frameDeviationLevel;

  /// T120: 같은 방향 이탈 경고 묶음 창. 마지막으로 말한 뒤 이 안에서는 단계가
  /// 같거나 내려가면(문장만 바뀐 경우 포함) 말하지 않는다(진동은 그대로).
  /// 근거: `train/audio_occupancy/report.md` §3·§5 B — 기록 재계산(추정).
  static const sameDirectionBundle = Duration(seconds: 6);

  /// T120: 묶음으로 말하지 않은 경고를 `say.cancel`(why=same_dir)로 남기는 기준.
  /// 종전 쿨다운(3초·단계/끝 여부가 바뀌면 다시 말함)이었다면 말했을 때만 남긴다
  /// — 프레임마다 남기면 기록이 넘친다.
  DateTime? _bundleLogAt;
  String? _bundleLogText;

  /// T120: front가 이어지기 시작한 시각. [recoveryHold] 이상 이어지면 회복으로
  /// 보고 묶음을 푼다(그 뒤 이탈은 새 이탈 — 바로 말함).
  DateTime? _frontSince;

  /// T120: 이탈 경고 단계. T146: 가장자리 여부가 아니라 보정각 |c|로 정한다 —
  /// 큰 2(30~) > 중간 1(20~30) > 보통 0(~20), 내려갈 때 3° 떨림 방지
  /// ([DirectionResolver.deviationLevel]). [previous]는 같은 방향 직전 단계.
  @visibleForTesting
  static int deviationLevel(double? correctedAngleDegrees, {int? previous}) =>
      DirectionResolver.deviationLevel(correctedAngleDegrees,
          previous: previous);

  /// T124(사용자 확정 2026-10-21): 직전 [decideMessage]가 '빠른 상승' 문장을 골랐는가.
  /// 빠른 상승 = 앞 이탈 경고가 아직 재생 중인데 같은 방향 단계가 오름(T3).
  /// 그때는 짧은 문장(`…RapidMessage`)을 사용자 속도의 [rapidRateFactor]배로 말한다.
  bool _lastDecisionRapid = false;
  @visibleForTesting
  bool get lastDecisionRapid => _lastDecisionRapid;

  /// T124: 빠른 상승 문장의 속도 배율과 상한(설정 슬라이더 최댓값,
  /// `settings_screen.dart`의 TTS 속도 Slider max).
  static const rapidRateFactor = 1.2;
  static const maxSpeechRate = 1.0;

  /// T124: 빠른 상승 문장의 속도 — 사용자 설정 × 1.2, 설정 범위 상한 안.
  @visibleForTesting
  static double rapidRate(double userRate) {
    final r = userRate * rapidRateFactor;
    return r > maxSpeechRate ? maxSpeechRate : r;
  }

  /// T124: 플러그인에 마지막으로 보낸 속도. 발화마다 자기 속도(빠른 상승이면
  /// [rapidRate], 아니면 사용자 설정)와 다르면 먼저 바꾼다 — 그래서 다음 발화에서
  /// 저절로 원래 속도로 돌아간다. null이면 아직 보낸 적 없음(사용자 설정으로 본다).
  double? _appliedRate;

  // T63: 매 alert() 호출마다(메시지가 실제로 나갔는지와 무관하게) 갱신되는
  // "직전 판정 클래스". 구간 전이(진입/이탈 완료/복귀)를 감지하려면 발화
  // 여부와 무관하게 진짜 이전 프레임의 클래스를 알아야 한다 — _lastAlertClass는
  // 쿨다운에 걸려 갱신이 안 될 수 있어 이 목적에 쓸 수 없다.
  String? _lastRawClass;

  /// T82: 단계(T146: 떨림 방지의 직전 단계)를 언제 초기화할지 판단하기 위한 직전 이탈 방향.
  /// `_lastRawClass`는 `alert()`가 `decideMessage()`를 부르기 전에 이미
  /// 현재 클래스로 덮어써서 이 목적에 쓸 수 없다.
  String? _lastSeverityClass;

  /// T123(사용자 결정 2026-10-21): 진행 안내 3초 재쿨다운은 **같은 문장끼리만** 건다.
  /// 전에는 공통 하나라서 "앞에 횡단보도" 뒤 0.87~2.87초 만에 위로 들어오면
  /// "진입했습니다"가 요청조차 되지 않았다(10/21 기록, 10번 중 8번).
  final Map<String, DateTime> _lastPhaseAt = {};

  /// T118: "발밑이 인도"라서 hold를 일찍 푼 시각. 이 뒤 [groundReleaseCrossedWindow]
  /// 안에 crossed가 오면 none/approach -> crossed여도 "건넜습니다"를 낸다(A2).
  DateTime? _holdReleasedByGroundAt;

  /// T118 보완: 위에서 푼 hold가 시작된 시각. 일찍 풀지 않았다면 hold 시작부터
  /// `CrossingHold.holdDuration`(10초) 안의 crossed는 "건넜습니다"였다 — 그 창을 지킨다.
  DateTime? _releasedHoldStartedAt;

  /// T118: 위 창(추정값). 도착 연석에서 crossed 판정까지 10/02 기록 L1051은 3.5초.
  static const groundReleaseCrossedWindow = Duration(seconds: 5);

  /// T118 보완: hold 시작부터의 창 — `CrossingHold.holdDuration`과 같은 10초.
  static const holdStartCrossedWindow = Duration(seconds: 10);

  /// T140: 오래 건넌 뒤 발밑 인도로 풀렸다 — 다음 none/approach에서 "건넜습니다".
  bool _crossedOnGroundRelease = false;

  /// T149: 마지막으로 건넌 신호(crossed 또는 T140 발밑 인도 해제 건넘)를 본 시각.
  DateTime? _lastCrossedAt;

  /// T149: none -> 위도 진입으로 보되, 건넌 신호 뒤 이 시간 안이면 침묵한다
  /// (건넌 직후 재진입 오발화 방지). 기록 근거(`train/t149_report.md`):
  /// 건넌 직후 오검출 0.8·4.0·7.1초, 실제 다음 횡단보도 10.9초(10/27 12:23:03).
  static const entryAfterCrossedQuiet = Duration(seconds: 9);

  /// T157 A: none -> 위 진입이라도 이 시간 안에 approach가 있었으면 지금처럼 바로 말한다.
  static const entryRecentApproach = Duration(seconds: 3);
  DateTime? _lastApproachAt;

  /// T157 A: 서 있는 채 none -> 위로 바뀌어 미뤄 둔 진입 안내의 시각. 걸음이 시작되면
  /// 말하고, 그 전에 위를 벗어나면 버린다.
  DateTime? _entryAwaitWalkAt;

  /// T157 A: 발밑 인도 해제 때 "건넜습니다"를 낼 최소 **걸은** 위 시간(위 지속 − 서 있던
  /// 시간). T140의 6초(`CrossingHold.groundReleaseCrossedMinOn`)를 걸은 시간에 적용한다.
  /// 근거(`train/t157_report.md` A): 10/29 16:26:29 연석에 서 있던 장면은 위 11.8초 중
  /// 걸은 시간 5.1초, 실제 건넘(10/28·10/29 발밑 해제 20번)은 걸은 시간 최소 6.2초.
  /// 정지 비율로는 나눌 수 없다(실제 건넘 최대 0.85 > 잘못 0.57).
  /// 오케스트레이터 확정(2026-10-29): T140과 같은 6초지만 따로 둔다. 여유가 1.1초로 얇다 —
  /// 다음 실기기 `hold.end` `walk_ms`로 다시 본다.
  static const groundCrossedMinWalk = Duration(seconds: 6);

  /// T157 A: 마지막 [noteHoldReleasedByGround]에서 잰 걸은 위 시간(기록용, 모르면 null).
  Duration? get lastReleaseWalk => _lastReleaseWalk;
  Duration? _lastReleaseWalk;

  /// T157 A: 같은 때 잰 정지 비율(서 있던 시간 / 위 지속, 기록용, 모르면 null).
  double? get lastReleaseStillRatio => _lastReleaseStillRatio;
  double? _lastReleaseStillRatio;

  /// T118: `CrossingHold`가 발밑이 인도라서 hold를 푼 직후 부른다.
  /// [holdStartedAt]은 그 hold가 시작된 시각(`CrossingHold.releasedHoldStartedAt`).
  /// T140: [crossed]면(`CrossingHold.releasedAfterLongCrossing`) 같은 프레임의
  /// alert(none/approach)에서 "건넜습니다"를 낸다.
  /// T157 A: [onDuration](위 지속)이 있으면 그중 걸은 시간이 [groundCrossedMinWalk]보다
  /// 짧을 때 말하지 않는다(서서 줄무늬를 본 것). 실제로 "건넜습니다"를 낼지 돌려준다.
  bool noteHoldReleasedByGround(DateTime now,
      {DateTime? holdStartedAt, bool crossed = false, Duration? onDuration}) {
    _holdReleasedByGroundAt = now;
    _releasedHoldStartedAt = holdStartedAt;
    _lastReleaseWalk = null;
    _lastReleaseStillRatio = null;
    var said = crossed;
    if (onDuration != null) {
      final still = stillTimeBetween(now.subtract(onDuration), now);
      final walk = onDuration - still;
      _lastReleaseWalk = walk;
      _lastReleaseStillRatio = onDuration.inMilliseconds > 0
          ? still.inMilliseconds / onDuration.inMilliseconds
          : 0.0;
      if (walk < groundCrossedMinWalk) said = false;
      // T190: 서서 기다리다 해제됐으면(거짓 '건넜습니다') 말하지 않는다.
      if (said) {
        final no = noWalkCrossed(now.subtract(onDuration), now);
        if (no != null) {
          said = false;
          EventLog.instance.log('say.cancel', {
            'text': AppStrings.of(_language).crossedCrosswalkMessage,
            'why': 'no_walk_crossed',
            ...no,
          });
        }
      }
    }
    _crossedOnGroundRelease = said;
    return said;
  }

  /// T190(2026-11-12): 위 지속 [from]~[now] 동안 연석에서 서서 기다렸을 뿐이면
  /// 발밑 인도 해제의 "건넜습니다"를 막는다. 판정표(T157 걸음 6초를 통과한 뒤):
  ///   | 해제 순간                                                       | 결과            |
  ///   | 서 있음(still 구간이 열려 있음)                                  | 막음 (`still`)  |
  ///   | [noWalkCrossedWait] 이상 선 구간이 있고, 그 마지막 구간이 끝난 뒤 |                 |
  ///   |   [noWalkCrossedAfterWait]보다 짧음                             | 막음 (`wait`)   |
  ///   | 그 밖                                                          | 지금처럼 말함    |
  /// 근거(`train/t190_report.md`): 11/12 거짓 3건(13:54:09 해제 때 2.9초째 서 있음,
  /// 13:58:15 29.8초 대기 뒤 5.3초, 14:03:39 10.1초 대기 뒤 2.6초)과 11/06 거짓 2건.
  /// 실제 횡단 76건은 그대로다 — 가장 가까운 것은 대기 8.7초(11/09 12:49:01, 대기로
  /// 안 셈)와 13.0초 대기 뒤 6.8초(11/06 13:14:18).
  /// 막으면 `{rule, ...}`(기록용), 아니면 null.
  @visibleForTesting
  Map<String, Object>? noWalkCrossed(DateTime from, DateTime now) {
    // 감사 13: 센서가 멈춰(stale) 구간이 열린 채 남았으면 서 있음으로 보지 않는다.
    if (_stillSpans.isNotEmpty &&
        _stillSpans.last.$2 == null &&
        stillness.isStillAt(now)) {
      return {
        'rule': 'still',
        'still_ms': now.difference(_stillSpans.last.$1).inMilliseconds,
      };
    }
    (DateTime, DateTime)? lastWait;
    for (final (a, b) in _stillSpans) {
      if (b == null || !b.isAfter(from) || b.isAfter(now)) continue;
      final start = a.isAfter(from) ? a : from;
      if (b.difference(start) >= noWalkCrossedWait) lastWait = (start, b);
    }
    if (lastWait == null) return null;
    final after = now.difference(lastWait.$2);
    if (after >= noWalkCrossedAfterWait) return null;
    return {
      'rule': 'wait',
      'wait_ms': lastWait.$2.difference(lastWait.$1).inMilliseconds,
      'after_ms': after.inMilliseconds,
    };
  }

  /// T190: '기다림'으로 볼 정지 구간 길이. 실제 횡단 중 가장 긴 비대기 정지 8.7초와
  /// 거짓 사례의 가장 짧은 대기 10.1초 사이(still은 서고 약 3초 뒤 켜진다).
  static const noWalkCrossedWait = Duration(milliseconds: 9500);

  /// T190: 기다림이 끝난 뒤 해제까지 최소 시간 — T157 걸음 기준과 같은 6초.
  static const noWalkCrossedAfterWait = Duration(seconds: 6);

  /// T118 보완: 일찍 푼 뒤 crossed를 "건넜습니다"로 볼 마지막 시각 —
  /// hold 시작 + 10초와 해제 + 5초 중 늦은 쪽.
  @visibleForTesting
  static DateTime groundReleaseCrossedUntil(
      DateTime releasedAt, DateTime? holdStartedAt) {
    final afterRelease = releasedAt.add(groundReleaseCrossedWindow);
    if (holdStartedAt == null) return afterRelease;
    final afterStart = holdStartedAt.add(holdStartCrossedWindow);
    return afterStart.isAfter(afterRelease) ? afterStart : afterRelease;
  }
  DateTime? _lastRecoveryAt;

  // T102: 직전 alert()가 "끝 + 이미 중앙 쪽으로 틀었음(front)"이었는가.
  bool _lastEdgeTurned = false;
  DateTime? _lastEdgeTurnedAt;

  // T183 G4(사용자 승인, 2026-11-10): 이번 정지 구간에서 이미 말한 이탈+끝 문구
  // ('…가장자리입니다', 빠른형 제외)의 이탈 쪽('left'/'right'). 서 있음이 바뀌면
  // ([addAccelerometer]) 비운다.
  String? _stillEdgeDevSaid;

  // T194 A: 이번 정지 구간에서 이미 낸 좌우 진동의 쪽·단계([stillVibSkip]).
  // 서 있음이 바뀌면([addAccelerometer]) 비운다.
  String? _stillVibSide;
  int _stillVibLevel = 0;
  // T194 A: 마지막 alert의 끝 여부(반복 타이머가 쓴다).
  bool _lastAtEdge = false;

  /// T194 A(2026-11-23, 11/22 통합검증 `train/field_1122/report.md` 1-1: 좌우 진동
  /// 445번 중 280번이 정지 중, 사용자 "거슬렸다"): 정지 중 좌우 진동을 막을까.
  /// T133·T183 G4 음성 규칙과 같은 모양이다.
  ///   | 조건                                         | 결과                       |
  ///   | 서 있지 않음(걷는 중·센서 멈춤)              | 냄 (지금처럼)              |
  ///   | 끝(edge) 판정                                | 냄 (지금처럼, 줄이지 않음) |
  ///   | 서 있음 + 이번 정지 구간 첫 좌우 진동        | 냄, 쪽·단계 기억           |
  ///   | 서 있음 + 반대쪽                             | 냄, 쪽·단계 기억           |
  ///   | 서 있음 + 같은 쪽 + 단계 올라감              | 냄, 단계 기억              |
  ///   | 서 있음 + 같은 쪽 + 단계 같거나 내려감       | 막음 (`vib.skip` why=still)|
  /// 서 있음이 바뀌면(걷기 시작·다시 섬) 기억을 비운다. 차도·복귀 진동은 대상 아님.
  bool stillVibSkip(String kind, int level, bool atEdge, DateTime now) {
    if (atEdge || !stillness.isStillAt(now)) return false;
    if (_stillVibSide == kind && level <= _stillVibLevel) return true;
    _stillVibSide = kind;
    _stillVibLevel = level;
    return false;
  }

  // T108 Q1(사용자 확정 2026-10-12): 회복 안내("직진하세요"/"그대로 가세요")는
  // 바로 말하지 않고 보류했다가, front가 [recoveryHold] 동안 유지되면 말한다.
  // 10/02 기록에서 끊긴 안내 35건 중 27건이 이탈↔회복이 0.7~1초 안에 서로 끊은
  // 것이었다(상태 깜빡임). 확인 진동은 지금처럼 즉시 나간다.
  String? _heldRecovery;
  DateTime? _heldRecoveryAt;
  bool _heldRecoveryIsEdge = false;

  /// 회복 안내를 말하기 전 front가 유지돼야 하는 시간(추정값, 실기기로 조정).
  /// T194 B(사용자 승인 2026-11-23): 0.7초 → 1.0초. 복귀 진동·딩(alert)과 묶음 해제
  /// ([decideMessage])도 같은 값을 쓴다 — 빠르게 돌 때 가운데를 잠깐 지나는 front(1초 미만)는
  /// 복귀가 아니다(재생: 11/22·11/18 거짓 직진 27개 중 19개 막음, `train/t194/fast_turn_replay.py`).
  static const recoveryHold = Duration(milliseconds: 1000);

  /// T194 B: 끝 '이미 틀었음' 안내([decideEdgeTurnedMessage])의 보류는 종전 0.7초 그대로.
  static const edgeTurnedHold = Duration(milliseconds: 700);

  /// 유지 확인 뒤 이탈 경고가 재생 중이면 기다리는 최대 시간(추정값).
  static const recoveryMaxWait = Duration(seconds: 2);

  // T108 Q2: 대기 슬롯의 P1을 최소 간격이 끝나는 시각에 꺼내는 타이머.
  Timer? _drainTimer;

  // T131: 끼워 넣은 진입 안내가 재생되는 동안 기다리게 한 P0(최신 1개).
  String? _insertHeld;
  P0Rank _insertHeldRank = P0Rank.deviation;
  double? _insertHeldRate;
  String _insertHeldClass = '';
  Timer? _insertHoldTimer;

  /// T118: 대기 꺼내기 타이머 여유. 타이머는 ms로 잘려 예약되는데 간격 판정은
  /// µs 시각을 써서, 몇 µs 일찍 울리면 "아직 간격 안"으로 다시 대기하고 곧바로
  /// 또 울리기를 반복했다(10/19 기록 L3471~L3484, 같은 ms에 14번).
  static const drainMargin = Duration(milliseconds: 20);

  /// T118: 간격이 끝나는 [allowed]까지 남은 시간 + [drainMargin].
  @visibleForTesting
  static Duration drainDelay(DateTime? allowed, DateTime now) =>
      (allowed == null || !allowed.isAfter(now)
          ? Duration.zero
          : allowed.difference(now)) +
      drainMargin;

  /// T118(사용자 확정 A, 2026-10-20): 횡단보도 없음 상태의 "멈춤 블록입니다"는
  /// 잠깐 보류한다. 그사이 "앞에 횡단보도"가 나오면 그것만 말한다.
  /// 기록 17건 중 블록 뒤 앞에 횡단보도가 온 7건이 모두 1.25초 안이었다.
  static const dotBlockHold = Duration(milliseconds: 1300);
  Timer? _dotBlockTimer;
  DateTime? _heldDotBlockAt;

  /// T118: 직전 상태 [lastClass]에서 멈춤 블록을 보류하는가. 횡단보도 없음(none·
  /// 콜드스타트)에서만 — 건넌 직후(crossed)·위·앞은 지금처럼 바로 처리한다.
  @visibleForTesting
  static bool holdsDotBlock(String lastClass) =>
      lastClass == 'none' || lastClass == '';

  void _holdDotBlock(String message, DateTime now) {
    _dotBlockTimer?.cancel();
    _heldDotBlockAt = now;
    EventLog.instance.log('say.defer', {'text': message});
    _dotBlockTimer = Timer(dotBlockHold, () {
      final at = _heldDotBlockAt;
      _heldDotBlockAt = null;
      if (at == null) return;
      // T118 보완: 보류하는 동안 횡단보도 위·앞 등으로 바뀌었으면 말하지 않는다.
      if (!holdsDotBlock(_lastRawClass ?? '')) {
        EventLog.instance.log('say.cancel', {'text': message, 'why': 'state'});
        return;
      }
      unawaited(_speak(message,
          priority: FeedbackPriority.p1, requestedAt: at));
    });
  }

  // T38 fix: guards against isSpeaking/isVibrating being reset by a stale
  // await/timer from an earlier alert() call. decideMessage() bypasses
  // the cooldown on a class change, so alert() can be invoked again before
  // the previous call's 500ms vibration timer or `await _tts.speak()` has
  // resolved. Each call captures the generation/timer that was current *at
  // the time it started*; a reset is only honored if nothing newer has
  // started since, and a new vibration timer always cancels the previous
  // one first.
  int _speechGeneration = 0;
  Timer? _vibrationTimer;

  // Defaults to Korean so behavior is unchanged for callers/tests that
  // never call init() (matches this app's pre-localization fallback).
  AppLanguage _language = AppLanguage.ko;

  // T39: previously hardcoded (`setSpeechRate(0.5)` / `_vibrationDurationMs`
  // was a `static const 500`). Now mutable instance fields with the same
  // defaults, so SettingsScreen can read the current value to initialize
  // its sliders and change it at runtime via updateSpeechRate()/
  // updateVibrationDuration() below. Session-only — no persistence.
  double _speechRate = 0.5;
  int _vibrationDurationMs = 500;

  AppLanguage get language => _language;
  double get speechRate => _speechRate;
  int get vibrationDurationMs => _vibrationDurationMs;

  static const _cooldownSeconds = 3;

  /// T253(사용자 승인 2026-12-27): "앞에 횡단보도"만 이만큼 지나야 다시 말한다. 횡단 시작
  /// 문이 거짓 진입을 approach로 낮춰 이 말이 늘었다(12/26 재생 12 → 21번, 20초면 18번).
  /// 횡단이 시작되면 종전 3초로 — 바로 이어지는 다음 횡단보도는 새로 알려야 한다.
  static const approachRepeat = Duration(seconds: 20);
  bool _startedSinceApproachSaid = false;

  // T38: exposes whether TTS speech / vibration are currently active, so
  // the UI can show "음성 재생 중 / 진동 중" indicator pills. Read-only
  // ValueNotifiers (flutter/foundation, not a widget import) keep the
  // service framework-light per docs/Architecture.md §13 while letting
  // CameraScreen react without polling.
  final ValueNotifier<bool> isSpeaking = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isVibrating = ValueNotifier<bool>(false);

  Future<void> init({AppLanguage language = AppLanguage.ko}) async {
    _language = language;
    await _tts.setLanguage(ttsLocaleCode(_language));
    _appliedRate = _speechRate;
    await _tts.setSpeechRate(_speechRate);
    await _tts.setVolume(1.0);

    // T38 redesign: `isSpeaking` is now driven purely by awaiting
    // `_tts.speak()` itself (see _speak() below) instead of
    // setCompletionHandler/setCancelHandler/setErrorHandler callbacks.
    // Those callbacks were removed because flutter_tts's Android plugin
    // delivers "speak.onCancel" via `handler.post {}` (a queued main-thread
    // dispatch) with no utterance/generation id, so its arrival could race
    // against this service's own generation rebinding regardless of
    // handler bind order (flutter_tts-4.2.5
    // android/.../FlutterTtsPlugin.kt:142, `handler.post` at :203).
    //
    // awaitSpeakCompletion(true) makes `_tts.speak()`'s Future resolve only
    // when the native side calls back that specific MethodChannel
    // invocation's Result — verified directly in flutter_tts-4.2.5 source:
    //   - Android: `speak` handler stores the invoking `Result` in
    //     `speakResult` (FlutterTtsPlugin.kt:320-325, gated on
    //     `queueMode == TextToSpeech.QUEUE_FLUSH`, which is the plugin's
    //     default per FlutterTtsPlugin.kt:55). `stop` synchronously
    //     resolves any pending `speakResult` with `success(0)`
    //     (FlutterTtsPlugin.kt:379-382) as part of handling the "stop"
    //     method call itself — not via the async utterance-progress
    //     listener — so awaiting `_tts.stop()` before the next `speak()`
    //     cannot be left hanging by native event timing.
    //   - iOS: `speak()` stores `result` in `speakResult`
    //     (SwiftFlutterTtsPlugin.swift:142-146,162-166) and it is resolved
    //     in `didFinish` (:441-444). NOTE (verified, not acted on): iOS's
    //     `didCancel` delegate does NOT resolve `speakResult`
    //     (SwiftFlutterTtsPlugin.swift:464-466 only forwards
    //     "speak.onCancel"), so a `stop()` that interrupts an in-flight
    //     `awaitSpeakCompletion` speak() could leave that Future pending
    //     indefinitely on iOS. Not a regression introduced here (iOS is
    //     unconfirmed for this app per docs/Architecture.md) but flagged
    //     for anyone enabling iOS.
    //
    // Because each `_tts.speak()` call gets its own dedicated Result tied
    // to that specific platform-channel invocation, there is no shared
    // callback state a stale event could land on — eliminating the race at
    // the platform-channel level rather than only working around it.
    await _tts.awaitSpeakCompletion(true);
  }

  // T63: 쿨다운 키가 (클래스, 강도) 쌍으로 바뀌었다 — 방향이 그대로여도
  // 강도가 바뀌면(약함<->심함) 즉시 재발화한다.
  // T120: 지금은 **올라갈 때만** 즉시 재발화하고, 같거나 내려가면 6초 묶음이다
  // ([sameDirectionBundle], [deviationLevel]).
  //
  // T84(2026-09-13): 강도의 입력을 **분류기 신뢰도에서 각도 모델 출력으로**
  // 바꿨다. 사용자 실기기 스크린샷 27장에서 "18도인데 크게 벗어남, 32도인데
  // 틀어짐"처럼 각도와 강도가 따로 놀았다. 누수 없는 CV(left/right 354장)로
  // 재보니 신뢰도>=0.80은 정판정 이탈의 81%를 '심함'으로 찍어 사실상 항상
  // 심함이었고(|기하각도|>=30 판별 정밀도 89% = 기저율 89%), 변별력이 없었다.
  // |각도|>=25는 같은 정답에 재현율 82% / 정밀도 92%다.
  // 주의: 각도로도 **위치(가장자리)** 는 판별할 수 없다(정밀도 4% = 기저율).
  // 그래서 '크게 벗어남'의 정의는 "많이 틀어졌다"다(사용자 확정, 2026-09-13).
  //
  // T82(2026-09-08): 그 "강도"를 **신뢰도와 직접 비교하지 않고**
  // [SeverityLatch]를 거친 값으로 바꿨다. 사용자가 실기기에서 "가만히 서
  // 있는데 '크게 벗어남'과 '이탈'이 번갈아 나오고 그때마다 음성·진동이 다시
  // 나온다"고 보고했는데, 원인이 바로 이 쿨다운 키였다 — 신뢰도가 0.80 근처를
  // 오가면 강도가 뒤집히고, 쿨다운이 무효화되어 즉시 재발화한다.
  // 실측(같은 세션 5초 이내 연속쌍 46쌍): 같은 방향인데 강도가 뒤집힌 경우가
  // 11쌍(23.9%)이고 변화폭이 0.98->0.68처럼 컸다. 래치를 거치면 그 변화가
  // 2초 이상 유지될 때만 강도가 바뀌므로, 튀었다 되돌아오는 경우는 쿨다운을
  // 무효화하지 못한다. 진짜로 악화된 경우(2초 이상 유지)는 종전대로 즉시
  // 재발화한다 — 안전 쪽 동작은 유지된다.
  /// [angleDegrees]는 화살표가 쓰는 것과 같은 보정 각도(`_arrowStripeAngle`)다
  /// — 화면·화살표·음성이 같은 값을 보게 하려는 것. null(각도 모델 미준비·
  /// 미검출)이면 보수적으로 약함으로 본다.
  @visibleForTesting
  ///
  /// T102: [atEdge]면(끝 + 중앙 쪽 이탈) 강도와 무관하게 끝 전용 문구
  /// ("오른쪽으로 가세요. 가장자리입니다")를 낸다. "즉시" 변형은 없다.
  /// T146: [angleDegrees]는 보정각 c(끝이면 각도 ± 20)이고, 단계는 끝 여부와 무관하게
  /// |c|로 정한다(끝은 문구로만 알린다).
  String? decideMessage(
      String detectedClass, double? angleDegrees, DateTime now,
      {bool atEdge = false}) {
    final stillOff = _stillOffPending;
    _stillOffPending = false;
    if (detectedClass != 'left' && detectedClass != 'right') {
      _lastSeverityClass = null;
      _frameDeviationLevel = null;
      // T120: front가 [recoveryHold] 이상 이어지면 회복 — 묶음을 푼다. 더 짧은
      // front 깜빡임과 none·approach·crossed는 회복이 아니다(묶음 유지).
      if (detectedClass == 'front') {
        _frontSince ??= now;
        if (now.difference(_frontSince!) >= recoveryHold) {
          _lastAlertTime = null;
          _lastAlertClass = null;
          _lastAlertLevel = null;
        }
      } else {
        _frontSince = null;
      }
      return null;
    }
    _frontSince = null;
    // 방향이 바뀌면 강도는 처음부터 다시 판단한다(왼쪽에서 심했다고 오른쪽도
    // 심한 것은 아니다). `_lastRawClass`는 alert()가 decideMessage를 부르기
    // **전에** 이미 현재 클래스로 덮어쓰므로 여기서는 쓸 수 없다 — 이 목적의
    // 전용 필드를 따로 둔다.
    final previousLevel =
        _lastSeverityClass == detectedClass ? _frameDeviationLevel : null;
    _lastSeverityClass = detectedClass;

    final level = deviationLevel(angleDegrees, previous: previousLevel);
    final severe = level >= 1;
    _frameDeviationLevel = level;
    final strings = AppStrings.of(_language);
    // T124: 빠른 상승(T3) — 같은 방향 단계가 올랐고, 앞 이탈 경고가 아직 재생 중.
    final deviationPlaying =
        audioPolicy.activePriority == FeedbackPriority.p0 &&
            (audioPolicy.activeRank ?? P0Rank.deviation) == P0Rank.deviation;
    final rapid = _lastAlertTime != null &&
        _lastAlertClass == detectedClass &&
        level > _lastAlertLevel! &&
        deviationPlaying;
    _lastDecisionRapid = false;
    final String message;
    if (rapid) {
      message = atEdge
          ? (detectedClass == 'left'
              ? strings.leftEdgeRapidMessage
              : strings.rightEdgeRapidMessage)
          : (detectedClass == 'left'
              ? strings.leftSevereRapidMessage
              : strings.rightSevereRapidMessage);
    } else if (atEdge) {
      message = detectedClass == 'left'
          ? strings.leftEdgeMessage
          : strings.rightEdgeMessage;
    } else if (detectedClass == 'left') {
      message = severe
          ? strings.leftDeviationMessageSevere
          : strings.leftDeviationMessageMild;
    } else {
      message = severe
          ? strings.rightDeviationMessageSevere
          : strings.rightDeviationMessageMild;
    }

    // T120(사용자 확정 2026-10-20): 같은 방향이면 마지막으로 말한 단계와 비교한다.
    // 6초 안에 같거나 내려가면 묶는다(진동은 그대로). 올라가면 바로 말한다.
    // 방향이 바뀌면(_lastAlertClass가 다름) 종전대로 바로 말한다.
    // T136(사용자 승인 A안): 서 있음이 풀린 직후의 첫 판정이 같은 방향이면
    // 묶음·서 있음 생략 없이 한 번 말한다 — 서 있는 동안엔 진동만 받아 방향을 모른다.
    final sameDirRepeat = _lastAlertTime != null &&
        _lastAlertClass == detectedClass &&
        level <= _lastAlertLevel!;
    if (stillOff && sameDirRepeat) {
      EventLog.instance
          .log('say.force', {'text': message, 'why': 'still_off'});
    } else if (sameDirRepeat &&
        now.difference(_lastAlertTime!) < sameDirectionBundle &&
        !(atEdge &&
            !_lastAlertAtEdge &&
            now.difference(_lastAlertTime!) >= edgeAfter)) {
      if (_bundleLogText != message ||
          now.difference(_bundleLogAt!).inSeconds >= _cooldownSeconds) {
        _bundleLogAt = now;
        _bundleLogText = message;
        EventLog.instance
            .log('say.cancel', {'text': message, 'why': 'same_dir'});
      }
      return null;
    }

    // T207 ②(사용자 결정 2026-11-25, 안 가): 서 있으면 이탈 경고는 말하지 않는다
    // (진동은 그대로). 11/25 연석 신호 대기 70초에 진입 판정이 나 교정 말이 18번
    // 나왔다(`train/field_1125/report.md` 3-2). 걸음을 떼면 서 있음이 바로 풀려 말한다.
    // 말하지 않았으므로 마지막 경고(_lastAlert*)는 바꾸지 않는다.
    if (!stillOff && stillness.isSettledAt(now)) {
      if (_bundleLogText != message ||
          _bundleLogAt == null ||
          now.difference(_bundleLogAt!).inSeconds >= _cooldownSeconds) {
        _bundleLogAt = now;
        _bundleLogText = message;
        EventLog.instance
            .log('say.cancel', {'text': message, 'why': 'still_all'});
      }
      return null;
    }

    // T133(사용자 승인 안 A, 2026-10-25): 서 있으면 같은 방향 반복(6초 재경고,
    // 단계가 같거나 내려감)은 말하지 않는다 — 진동은 그대로(T132 ④ 박자).
    // 첫 경고·방향 바뀜·단계 올라감·회복 뒤 새 이탈은 위 조건에 걸리지 않아 말한다.
    if (!stillOff && sameDirRepeat && stillness.isStillAt(now)) {
      if (_bundleLogText != message ||
          now.difference(_bundleLogAt!).inSeconds >= _cooldownSeconds) {
        _bundleLogAt = now;
        _bundleLogText = message;
        EventLog.instance.log('say.cancel', {'text': message, 'why': 'still'});
      }
      return null;
    }

    // T183 G4(사용자 승인, 2026-11-10): 서 있는 동안 같은 쪽 이탈+끝 문구
    // ('…가장자리입니다')는 첫 1번만. 11/10 P 19:34:42 오른쪽 끝 정지 66초에 좌우
    // 왕복(오른쪽 끝 이탈 ↔ 왼쪽 이탈)이라 위 같은 방향 취소에 걸리지 않고 4번
    // 나왔다(`train/field_1110/report.md` G4). T178 끝 문구와 같은 방식 — 반대쪽은
    // 말하고, 서 있음이 풀리면 원래대로. 빠른형('오른쪽! 가장자리')은 대상 아님.
    // 진동은 그대로. 말하지 않았으므로 마지막 경고(_lastAlert*)는 바꾸지 않는다.
    if (atEdge && !rapid) {
      if (stillness.isStillAt(now)) {
        if (_stillEdgeDevSaid == detectedClass) {
          if (_bundleLogText != message ||
              now.difference(_bundleLogAt!).inSeconds >= _cooldownSeconds) {
            _bundleLogAt = now;
            _bundleLogText = message;
            EventLog.instance
                .log('say.cancel', {'text': message, 'why': 'still_edge_dev'});
          }
          return null;
        }
        _stillEdgeDevSaid = detectedClass;
      } else {
        _stillEdgeDevSaid = null;
      }
    }

    _lastAlertTime = now;
    _lastAlertClass = detectedClass;
    _lastAlertLevel = level;
    _lastAlertAtEdge = atEdge;
    _bundleLogAt = now;
    _bundleLogText = message;
    _lastDecisionRapid = rapid;
    return message;
  }

  /// T130: 대기 슬롯의 진입 안내를 상태가 crossed·none·approach로 바뀌면 취소한다
  /// (`say.cancel` why=state). 취소했으면 true.
  ///
  /// 야간 실기기(`logs/log_20261024_191344.jsonl`): 이탈 경고 뒤에서 대기하던 진입
  /// 안내 6건이 건넌 순간·뒤에 재생됐다(지연 4.8~7.5초) — 대기 중인 진입 안내를
  /// 상태 변화로 거두는 장치가 없었다.
  @visibleForTesting
  bool cancelPendingEntryOnState(String detectedClass) {
    if (detectedClass != 'crossed' &&
        detectedClass != 'none' &&
        detectedClass != 'approach') {
      return false;
    }
    final entry = AppStrings.of(_language).enteredCrosswalkMessage;
    if (audioPolicy.pendingMessage != entry) return false;
    audioPolicy.clearPending();
    EventLog.instance.log('say.cancel', {'text': entry, 'why': 'state'});
    return true;
  }

  // T63: 구간이 바뀌었다는 1회성 사실 안내. "왼쪽/오른쪽으로 가세요"처럼
  // 반복되는 경고가 아니므로 decideMessage와 분리했고, 클래스가 실제로
  // 바뀐 프레임에서만 값을 낸다 — 매 프레임 재확인하는 것이 아니다.
  // 3초 재쿨다운은 판정이 approach<->front 사이에서 떨릴 때(flicker) 같은
  // 안내가 반복 발화되는 것을 막기 위함이다.
  @visibleForTesting
  String? decidePhaseMessage(
    String previousClass,
    String detectedClass,
    DateTime now,
  ) {
    final approachAt = _lastApproachAt;
    if (detectedClass == 'approach') _lastApproachAt = now;
    if (DirectionResolver.isOnCrosswalk(detectedClass)) {
      _startedSinceApproachSaid = true;
    }
    // T157 A: 서 있어서 미뤄 둔 진입 안내 — 위에서 걸음이 시작되면 말하고, 위를
    // 벗어나면 버린다(버린 뒤에는 이번 판정을 평소대로 본다).
    final awaitAt = _entryAwaitWalkAt;
    if (awaitAt != null) {
      final entry = AppStrings.of(_language).enteredCrosswalkMessage;
      if (!DirectionResolver.isOnCrosswalk(detectedClass)) {
        _entryAwaitWalkAt = null;
        EventLog.instance.log('say.cancel', {'text': entry, 'why': 'state'});
      } else {
        // 위에 머묾 — 아래 평소 경로처럼 발밑 해제 건넘 창을 비운다.
        _holdReleasedByGroundAt = null;
        _releasedHoldStartedAt = null;
        _crossedOnGroundRelease = false;
        if (stillness.isStillAt(now)) return null;
        _entryAwaitWalkAt = null;
        EventLog.instance.log('say.force', {
          'text': entry,
          'why': 'walk',
          'wait': now.difference(awaitAt).inMilliseconds,
        });
        _lastPhaseAt[entry] = now;
        return entry;
      }
    }
    // T149(사용자 승인 2026-10-28): approach를 거치지 않은 none -> 위도 진입이다
    // (10/28 E10·E24 누락). 단 건넌 신호 뒤 [entryAfterCrossedQuiet] 안이면 침묵.
    final lastCrossed = _lastCrossedAt;
    final fromNone = previousClass == 'none' &&
        (lastCrossed == null ||
            now.difference(lastCrossed) >= entryAfterCrossedQuiet);
    final entering = (previousClass == 'approach' || fromNone) &&
        (detectedClass == 'front' ||
            detectedClass == 'left' ||
            detectedClass == 'right');
    // T103(2026-09-27, 사용자 확정): 다 건넘은 **위 -> crossed** 순간에 안내한다.
    // 위 -> none은 **안내하지 않는다** — 줄무늬가 잠깐 안 보이거나(X형 교차
    // 횡단보도 가운데) 오판일 수 있어서다. 다 건넌 과정은 위 -> crossed -> none
    // 이고, crossed -> none/approach, none/approach -> crossed도 침묵이다.
    // T118(A2): hold가 "발밑이 인도"로 일찍 풀려 none/approach를 거쳤어도, 그 뒤
    // 창([groundReleaseCrossedUntil]) 안의 crossed는 다 건넌 것으로 본다 — 풀리지 않았다면 hold -> crossed
    // (= 위 -> crossed)였을 경우다. 한 번 쓰거나 다시 위로 들어오면 비운다.
    final releasedAt = _holdReleasedByGroundAt;
    final afterGroundRelease = releasedAt != null &&
        (previousClass == 'none' || previousClass == 'approach') &&
        detectedClass == 'crossed' &&
        !now.isAfter(
            groundReleaseCrossedUntil(releasedAt, _releasedHoldStartedAt));
    // T140: 오래 건넌 뒤 발밑 인도로 풀렸으면 해제 프레임(none/approach)에서 바로
    // 건넘 안내 — 이미 말했으니 뒤따르는 crossed 창(T118)은 비운다(중복 금지).
    final groundCrossed = _crossedOnGroundRelease &&
        (detectedClass == 'none' || detectedClass == 'approach');
    _crossedOnGroundRelease = false;
    if (groundCrossed || detectedClass == 'crossed') _lastCrossedAt = now;
    if (groundCrossed ||
        detectedClass == 'crossed' ||
        detectedClass == 'front' ||
        detectedClass == 'left' ||
        detectedClass == 'right') {
      _holdReleasedByGroundAt = null;
      _releasedHoldStartedAt = null;
    }
    final exiting = ((previousClass == 'front' ||
                previousClass == 'left' ||
                previousClass == 'right') &&
            detectedClass == 'crossed') ||
        afterGroundRelease ||
        groundCrossed;
    // T93(2026-09-15, 사용자 요청): approach로 **들어올 때** "앞에 횡단보도가
    // 있습니다"를 1회 안내한다. T51에서 approach를 침묵시켰던 것을 뒤집는다
    // (이탈 경고 decideMessage는 여전히 approach에서 침묵 — 방향 경고가 아니라
    // 구간 안내이므로 여기 둔다).
    // 판정표: none/콜드스타트 -> approach = 안내. front/left/right ->
    // approach는 **안내하지 않는다** — 건넌 직후 오검출(실기기 #10)일 가능성이
    // 커서, 잘못된 "앞에 횡단보도"를 말하느니 침묵한다. 5_crossed 스위치가
    // 생기면 재검토.
    final approaching = detectedClass == 'approach' &&
        (previousClass == 'none' || previousClass == '');
    if (!entering && !exiting && !approaching) return null;

    final strings = AppStrings.of(_language);
    final message = approaching
        ? strings.approachAheadMessage
        : entering
            ? strings.enteredCrosswalkMessage
            : strings.crossedCrosswalkMessage;
    // T157 A(사용자 승인 2026-10-29): approach 없이 none -> 위로 바뀌었는데 서 있으면
    // (연석에 서서 줄무늬를 봄, 10/29 16:26:29) 바로 말하지 않고 걸음이 시작될 때 말한다.
    // 직전 [entryRecentApproach] 안에 approach가 있었으면 지금처럼 바로.
    if (entering &&
        previousClass == 'none' &&
        (approachAt == null ||
            now.difference(approachAt) > entryRecentApproach) &&
        stillness.isStillAt(now)) {
      _entryAwaitWalkAt = now;
      EventLog.instance.log('say.defer', {'text': message, 'why': 'still'});
      return null;
    }
    // T123: 같은 문장만 3초 안에 다시 말하지 않는다(떨림 방지). 다른 진행 안내는
    // 서로 막지 않는다.
    final last = _lastPhaseAt[message];
    final repeat = approaching && !_startedSinceApproachSaid
        ? approachRepeat
        : const Duration(seconds: _cooldownSeconds);
    if (last != null && now.difference(last) < repeat) {
      return null;
    }
    _lastPhaseAt[message] = now;
    if (approaching) _startedSinceApproachSaid = false;
    return message;
  }

  // T63: 이탈(left/right)에서 정상(front)으로 돌아왔을 때만 1회 발화한다.
  // 처음부터 똑바로 가고 있을 때는 front가 항상 무음이므로(decideMessage가
  // front에는 반응하지 않음) 이 함수를 거치지 않으면 "직진하세요"가 나갈
  // 방법이 없다 — 회복 여부는 반드시 직전 클래스를 봐야 알 수 있다.
  @visibleForTesting
  ///
  /// T102: [atEdge](끝 + 이미 중앙 쪽으로 틀어 front)면 "직진하세요" 대신
  /// [decideEdgeTurnedMessage]가 "그대로 가세요"를 낸다 — 여기서는 침묵.
  String? decideRecoveryMessage(
    String previousClass,
    String detectedClass,
    DateTime now, {
    bool atEdge = false,
  }) {
    final recovered = (previousClass == 'left' || previousClass == 'right') &&
        detectedClass == 'front' &&
        !atEdge;
    if (!recovered) return null;

    // T183 G3(사용자 승인, 2026-11-10): 서 있으면 '직진하세요'를 말하지 않는다.
    // 11/10 P 19:37:12~19:38:10 서서 몸을 좌우로 돌리자 중앙을 넘을 때마다
    // '직진하세요'가 나와 58초에 10번이었다(`train/field_1110/report.md` G3).
    // 확인 진동·효과음은 그대로(alert()의 진동 경로). 말하지 않았으므로 3초
    // 쿨다운도 잡지 않는다. 걷는 중은 종전과 같다.
    if (stillness.isStillAt(now)) {
      EventLog.instance.log('say.cancel', {
        'text': AppStrings.of(_language).recoveredMessage,
        'why': 'still_recover',
      });
      return null;
    }

    if (_lastRecoveryAt != null &&
        now.difference(_lastRecoveryAt!).inSeconds < _cooldownSeconds) {
      return null;
    }
    _lastRecoveryAt = now;

    return AppStrings.of(_language).recoveredMessage;
  }

  // T102(사용자 확정 2026-09-27): 끝인데 이미 중앙 쪽으로 틀어 직진 판정
  // (T100 a안)이 나면 "그대로 가세요"를 1회 안내한다. front는 원래 무음이라
  // 안내가 없으면 사용자는 방향이 맞는지 알 수 없었다. 그 상태로 **들어올
  // 때만** 내고(머무는 동안 반복하지 않음), 경계에서 떨릴 때 반복되지 않게
  // 다른 1회성 안내와 같은 3초 재쿨다운을 둔다.
  @visibleForTesting
  ///
  /// T158(사용자 결정 A안): 문구는 서 있는 쪽 끝('왼쪽 끝입니다'/'오른쪽 끝입니다').
  /// 쪽은 [edgeSteerClass]로 안다 — 중앙 쪽 방향이라 왼쪽 끝이면 'left'.
  /// 없으면(끝 판정 없음) 말하지 않는다. 발화 시점(들어올 때 1회, 3초)은 그대로.
  String? decideEdgeTurnedMessage(
    String detectedClass,
    DateTime now, {
    required bool atEdge,
    required String? edgeSteerClass,
  }) {
    final edgeTurned = detectedClass == 'front' && atEdge;
    final entering = edgeTurned && !_lastEdgeTurned;
    _lastEdgeTurned = edgeTurned;
    if (!entering) return null;

    if (_lastEdgeTurnedAt != null &&
        now.difference(_lastEdgeTurnedAt!).inSeconds < _cooldownSeconds) {
      return null;
    }
    if (edgeSteerClass != 'left' && edgeSteerClass != 'right') return null;
    final strings = AppStrings.of(_language);
    final message = edgeSteerClass == 'left'
        ? strings.leftEdgeTurnedMessage
        : strings.rightEdgeTurnedMessage;
    // T178(사용자 승인 C안): 서 있는 동안 같은 쪽 끝 문구는 첫 1번만. 11/08 A
    // 15:23:43~15:24:51 연석 신호 대기 68초에 각도 떨림으로 front↔끝이 10번 바뀌어
    // '왼쪽 끝입니다'가 8번 나왔다(`train/field_1108/report_t177.md` 2절).
    // 반대쪽으로 바뀌면 말한다. 서 있음이 풀리면 원래대로. 진동·상태는 그대로.
    // T207 ②(안 가): 서 있으면 끝 문구도 말하지 않는다(첫 1번도).
    if (stillness.isSettledAt(now)) {
      EventLog.instance
          .log('say.cancel', {'text': message, 'why': 'still_edge'});
      // 감사 12/06 4번: 말하지 않았으니 "이미 끝에 닿음"으로 두지 않는다 — 걷기 시작하면 말한다.
      _lastEdgeTurned = false;
      return null;
    }
    _lastEdgeTurnedAt = now;
    return message;
  }

  /// T143(사용자 승인 2026-10-27): "이미 틀었음"(끝 + 중앙 쪽으로 틀어 front)일 때
  /// 진동에 쓸 방향. 아니면 null(진동은 [detectedClass] 그대로).
  ///
  /// 방향 = 끝 규칙이 보내는 **중앙 쪽**(왼쪽 끝 → left "오른쪽으로"). 근거:
  /// T98 목표(끝이면 중앙 쪽으로)와 T100(사용자가 중앙 쪽으로 틀고 있음 → "그대로
  /// 가세요")가 같은 방향을 말한다. 반대(줄무늬 방향)는 "그대로"와 모순되고, 그 방향은
  /// 25° 초과(T137 각도 표 이탈)일 때만 쓴다. T136부터 좌우 진동 모양이 같아 지금 체감
  /// 차이는 없고, 좌우 모터 2개 기기에서 뜻이 생긴다.
  @visibleForTesting
  static String? edgeTurnedVibrationClass(
          String detectedClass, bool atEdge, String? edgeSteerClass) =>
      detectedClass == 'front' && atEdge ? edgeSteerClass : null;

  void _holdRecovery(String message, DateTime now, {required bool edge}) {
    _heldRecovery = message;
    _heldRecoveryAt = now;
    _heldRecoveryIsEdge = edge;
    EventLog.instance.log('say.defer', {'text': message});
  }

  void _clearHeldRecovery() {
    _heldRecovery = null;
    _heldRecoveryAt = null;
    _heldRecoveryIsEdge = false;
  }

  /// T108 Q1 판정표(사용자 확정 2026-10-12). [heldAt]은 회복 안내를 보류한 시각.
  ///
  /// | 이번 판정 | 보류 경과                         | 이탈 경고 재생 중 | 결과   |
  /// |---|---|---|---|
  /// | front 아님 | —                                 | —                 | cancel |
  /// | front      | > [recoveryHold] + [recoveryMaxWait] | —              | expire |
  /// | front      | < [recoveryHold]                  | —                 | wait   |
  /// | front      | >= [recoveryHold]                 | 예                | wait   |
  /// | front      | >= [recoveryHold]                 | 아니오            | speak  |
  /// [edge](끝 '이미 틀었음')면 [recoveryHold] 대신 [edgeTurnedHold](T194 B).
  /// T236(Astra 판정 R2): [edge]인데 이번 프레임이 끝이 아니면([atEdgeNow] false) cancel —
  /// 12/14 17:16:46.8 보류한 "왼쪽 끝입니다"가 0.75초 뒤 끝이 풀린(edge=false) 상태에서
  /// 그대로 재생됐다(기록 줄 9089~9104).
  @visibleForTesting
  HeldRecoveryVerdict decideHeldRecovery(
    String detectedClass,
    DateTime heldAt,
    DateTime now, {
    required bool deviationPlaying,
    bool edge = false,
    bool atEdgeNow = true,
  }) {
    if (detectedClass != 'front') return HeldRecoveryVerdict.cancel;
    if (edge && !atEdgeNow) return HeldRecoveryVerdict.cancel;
    final held = now.difference(heldAt);
    final hold = edge ? edgeTurnedHold : recoveryHold;
    if (held > hold + recoveryMaxWait) return HeldRecoveryVerdict.expire;
    if (held < hold || deviationPlaying) return HeldRecoveryVerdict.wait;
    return HeldRecoveryVerdict.speak;
  }

  /// T108 Q3: [message]가 재생 중인 [activeMessage](멈춤 블록)를 대체하는가.
  @visibleForTesting
  static bool supersedesDotBlock(
    String message,
    String? activeMessage, {
    required String approachMessage,
    required String dotBlockMessage,
  }) =>
      message == approachMessage && activeMessage == dotBlockMessage;

  // T39: runtime setters used by SettingsScreen. Each applies immediately
  // for the remainder of the session (no persistence — restarting the app
  // resets to the defaults above). SettingsScreen calls these without
  // awaiting (fire-and-forget, matching alert()'s unawaited(_speak(...))
  // pattern), so any platform-channel exception must be caught here rather
  // than left to become an unhandled async error in the root zone.
  Future<void> updateLanguage(AppLanguage language) async {
    _language = language;
    EventLog.instance.log('set', {'key': 'lang', 'value': language.name});
    try {
      await _tts.setLanguage(ttsLocaleCode(language));
    } catch (e) {
      debugPrint('FeedbackService.updateLanguage: TTS error: $e');
    }
  }

  Future<void> updateSpeechRate(double rate) async {
    _speechRate = rate;
    EventLog.instance.log('set', {'key': 'speechRate', 'value': rate});
    _appliedRate = rate;
    try {
      await _tts.setSpeechRate(rate);
    } catch (e) {
      debugPrint('FeedbackService.updateSpeechRate: TTS error: $e');
    }
  }

  void updateVibrationDuration(int milliseconds) {
    _vibrationDurationMs = milliseconds;
    EventLog.instance
        .log('set', {'key': 'vibrationMs', 'value': milliseconds});
  }

  // Bumps the speech generation and marks speech as active. Returns the
  // generation token this call owns, so its own finishSpeechGeneration()
  // call (after `await _tts.speak()` resolves) only resets `isSpeaking` if
  // no newer call has started in the meantime.
  @visibleForTesting
  int beginSpeechGeneration() {
    final generation = ++_speechGeneration;
    isSpeaking.value = true;
    return generation;
  }

  // Resets `isSpeaking` to false only if [generation] is still the most
  // recent one issued by beginSpeechGeneration(); a stale/late resolution
  // from an earlier _speak() call is a no-op.
  @visibleForTesting
  void finishSpeechGeneration(int generation) {
    if (generation == _speechGeneration) {
      isSpeaking.value = false;
    }
  }

  // T38 redesign: no callbacks. `await _tts.speak(message)` itself only
  // resolves once the native side actually finishes (or otherwise settles)
  // that specific speak() invocation, because awaitSpeakCompletion(true)
  // was enabled in init() (see comment there for the verified platform
  // behavior this relies on). `await _tts.stop()` first cancels/settles
  // any in-flight previous utterance's own speak() Future before this
  // call's speak() begins (unchanged ordering from before this redesign).
  // If another alert()/announceError() call starts and bumps the
  // generation while this await is still pending, finishSpeechGeneration
  // below is a no-op for the stale generation — reusing the
  // already-verified generation guard.
  // T38 fix: flutter_tts-4.2.5's Android `onError` callbacks (both
  // overloads) never resolve `speakResult` (only `stop()` or a normal
  // `onDone` do — FlutterTtsPlugin.kt's error handlers only forward
  // "speak.onError", they don't call `speakResult.success(...)`). Since
  // awaitSpeakCompletion(true) is enabled in init(), a TTS engine error
  // would otherwise leave `await _tts.speak(message)` pending forever.
  // A 10-second timeout (comfortably longer than these short ko/en
  // deviation prompts take to speak) bounds that wait so `isSpeaking`
  // cannot get stuck permanently; the exception is swallowed because a
  // timed-out speak is not something the caller can act on, but the
  // generation is still finished so state stays consistent.
  static const _speakTimeout = Duration(seconds: 10);

  // T61: 우선순위 판정을 앞에 붙였다. 판정표·TTL·무음 예산은 AudioPolicy가
  // 갖고 있고(docs/AudioPolicy.md), 여기서는 그 결정을 집행만 한다.
  // 기존 generation 가드와 stop-before-speak 순서는 손대지 않았다.
  Future<void> _speak(
    String message, {
    FeedbackPriority priority = FeedbackPriority.p3,
    P0Rank rank = P0Rank.deviation,
    bool supersedes = false,
    DateTime? requestedAt,
    double? rate,
    bool afterP0 = false,
    bool atP0Cut = false,
    bool userRequested = false,
    bool mustSay = false,
    void Function(String result)? onEnd,
  }) async {
    final now = DateTime.now();
    // T207 ①(사용자 승인 2026-11-25): 사용자가 요청한 낭독(검색 목록)은 예산을 보지도
    // 쓰지도 않는다. 대기 슬롯에서 다시 꺼낼 때는 문구로 알아본다.
    final userReq = userRequested || message == _userRequestedMessage;
    final phase = AppStrings.of(_language);
    // T207 ①: 앞에 횡단보도·진입·건넜습니다는 예산 때문에 버리지 않는다(예산에는 누적).
    final budgetExempt = userReq ||
        mustSay || // T241: 지금 꺾을 방향.
        message == phase.approachAheadMessage ||
        message == phase.enteredCrosswalkMessage ||
        // T237: '건넜습니다 + 경로 안내' 합친 문장도 '건넜습니다'처럼 예산으로 버리지 않는다.
        message.startsWith(phase.crossedCrosswalkMessage);
    // T131: 끼워 넣은 진입 안내 재생 중이면 이탈·회복 P0는 끊지 않고 기다린다.
    if (priority == FeedbackPriority.p0 &&
        audioPolicy.holdsP0ForInsert(rank, now)) {
      _holdP0ForInsert(message, rank, rate, now);
      return;
    }
    // T132 ①: 이 P0가 재생 중인 P0를 끊으려는데 진입 안내가 대기 중이면, 그 순간
    // 진입 안내를 먼저 말하고 이 P0는 기다리게 한다.
    if (priority == FeedbackPriority.p0 &&
        _insertEntryAtP0Cut(message, rank, rate, now)) {
      return;
    }
    // T108: 대기 슬롯에서 다시 꺼낸 요청은 처음 요청 시각을 그대로 쓴다(TTL 기준).
    final firstAt = requestedAt ?? now;
    // T245: 진입 안내는 직전 발화 뒤 최소 간격을 기다리지 않는다 — 기다리는 사이 간격을
    // 안 보는 방향 안내(P0)가 앞질렀다(12/24 12:59:40 차량 경고 뒤 "2시 방향" -> "진입").
    final gapEnd = audioPolicy.nextAllowedAt;
    final entryInGap = message == phase.enteredCrosswalkMessage &&
        gapEnd != null &&
        now.isBefore(gapEnd);
    var action = audioPolicy.decide(priority, now,
        rank: rank,
        message: message,
        supersedes: supersedes,
        afterP0: afterP0 || entryInGap,
        atP0Cut: atP0Cut,
        budgetExempt: budgetExempt);
    var why = audioPolicy.lastReason;
    if (action == SpeechAction.queue) {
      // 만료된 대기 항목이 슬롯을 막지 않게 먼저 치운다(버린 것은 기록).
      final expiredPriority = audioPolicy.pendingPriority;
      final expiredWhy = audioPolicy.pendingExpiry(now);
      final expired = audioPolicy.takeExpiredPending(now);
      if (expired != null && expiredPriority != null) {
        EventLog.instance.log('say.ttl', {
          'text': expired,
          'p': expiredPriority.index,
          if (expiredWhy != null) 'why': expiredWhy,
        });
      }
    }
    if (action == SpeechAction.queue &&
        !audioPolicy.putPending(priority, message, firstAt,
            supersedes: supersedes,
            // T130: 진입 안내는 늦으면 틀린 말이라 상한을 3초로 줄인다.
            maxWait: message == AppStrings.of(_language).enteredCrosswalkMessage
                ? AudioPolicy.entryMaxPendingWait
                : null)) {
      // 슬롯 한 칸을 먼저 온 안내가 차지하고 있다.
      action = SpeechAction.drop;
      why = 'slot_full';
    }
    // T106: 정책 판단을 그대로 기록한다(재생·대기·버림과 그 이유).
    EventLog.instance.log('say', {
      'text': message,
      'p': priority.index,
      'act': action.name,
      'why': why,
      // T124: 빠른 상승 문장이면 요청한 속도.
      if (rate != null) 'rate': rate,
    });
    if (action == SpeechAction.drop) {
      // "차도입니다" 재생 중이라 밀린 이탈 경고.
      if (why == 'busy_p0') _forgetUnsaidDeviation(rank);
      return;
    }
    if (action == SpeechAction.queue) {
      // 재생 중인 것이 없으면(최소 간격 대기) 간격이 끝나는 시각에 꺼낸다.
      // 재생 중이면 그 발화가 끝날 때 finally에서 꺼낸다.
      if (audioPolicy.activePriority == null) _scheduleDrain();
      return;
    }

    final generation = beginSpeechGeneration();
    final start = DateTime.now();
    // T132 ②: 바로 재생된(why=ok) 진입 안내도 끼운 진입 안내와 같은 보호를 받는다
    // (10/25 저녁 기록: 바로 재생된 진입 2건이 0.97·1.26초 만에 interrupt_p1로 잘림).
    // T235: '건넜습니다'도 같은 보호(뒤따르는 이탈·회복 P0는 기다림, 차도·차량은 끊음).
    final inserted = priority == FeedbackPriority.p1 &&
        (message == phase.enteredCrosswalkMessage ||
            message == phase.crossedCrosswalkMessage);
    audioPolicy.markStarted(priority,
        rank: rank, message: message, insertedAt: inserted ? start : null);
    var result = 'done';
    // T124: 이 발화의 속도. 바꿨으면 그 값과 바꾸는 데 걸린 시간을 say.end에 남긴다
    // (실기기에서 변경·복귀 지연을 재기 위해).
    final wantRate = rate ?? _speechRate;
    int? rateMs;
    try {
      // T192: stop이 throw해도 finally가 돌아 재생 중 상태가 남지 않게 try 안에서 부른다.
      await _tts.stop();
      // T121 F1: stop을 기다리는 동안 더 새 발화가 시작됐으면 speak를 보내지 않는다.
      // 보내면 플랫폼 순서가 stop·stop·speak(이것)·speak(새것)이 되고, 플러그인은
      // 재생 중에 온 speak(새것)를 재생 없이 성공으로 돌려준다(flutter_tts-4.2.5
      // FlutterTtsPlugin.kt:304-309) — 정책이 끊으라고 한 새 발화가 삼켜졌다
      // (10/16 L627, 10/19 L3381: 이탈 경고 대신 "진입했습니다"가 들림).
      if (generation == _speechGeneration &&
          (_appliedRate ?? _speechRate) != wantRate) {
        final t = DateTime.now();
        _appliedRate = wantRate;
        try {
          await _tts.setSpeechRate(wantRate);
        } catch (e) {
          // 속도를 못 바꿔도 안전 안내는 말한다.
          debugPrint('FeedbackService._speak: setSpeechRate error: $e');
        }
        rateMs = DateTime.now().difference(t).inMilliseconds;
      }
      if (generation != _speechGeneration) {
        result = 'superseded';
      } else {
        await _tts.speak(message).timeout(_speakTimeout);
      }
    } on TimeoutException {
      result = 'timeout';
      debugPrint(
          'FeedbackService._speak: timed out waiting for TTS completion');
    } catch (e) {
      // alert() fires this via unawaited(), so nothing else observes this
      // Future — any TTS engine error (not just a timeout) must be caught
      // here or it becomes an unhandled async error in the root zone.
      result = 'error';
      debugPrint('FeedbackService._speak: TTS error: $e');
    } finally {
      final end = DateTime.now();
      // T108: 다른 발화에 끊겨 끝났으면 새 발화의 '재생 중' 상태를 지우지 않는다.
      final current = generation == _speechGeneration;
      // T132 ②: 더 새 발화가 시작돼(stop) 끝났으면 cut — 전에는 done이라 dur로만
      // 구분했다.
      if (result == 'done' && !current) result = 'cut';
      // T106: 끝난 시각·걸린 시간. 다른 안내가 끊었으면(stop) 짧게 끝난다.
      EventLog.instance.log('say.end', {
        'text': message,
        'p': priority.index,
        'res': result,
        'dur': end.difference(start).inMilliseconds,
        if (rateMs != null) 'rate': wantRate,
        if (rateMs != null) 'rateMs': rateMs,
      });
      finishSpeechGeneration(generation);
      audioPolicy.markFinished(priority, start, end,
          current: current, countBudget: !userReq);
      onEnd?.call(result);
      // T247: '건넜습니다'가 차도·차량 경고에 끊겼으면 버리지 않고 그 경고 뒤에 다시 말한다
      // (12/24 18:08:19 0.05초 만에 끊겨 못 들음). 상한은 처음 요청부터 8초 그대로이고,
      // 그사이 새 횡단이 시작되면 T187이 지운다.
      if (!current &&
          message.startsWith(phase.crossedCrosswalkMessage) &&
          audioPolicy.activeRank == P0Rank.danger &&
          audioPolicy.putPending(priority, message, firstAt)) {
        EventLog.instance.log('say', {
          'text': message,
          'p': priority.index,
          'act': SpeechAction.queue.name,
          'why': 'cut_danger',
        });
      }
      // T131: 끼워 넣은 진입 안내가 끝나면(끊겼어도) 기다리게 한 P0를 내보낸다.
      // T132 ②: 바로 재생된 진입 안내도 같다.
      if (inserted) _releaseInsertHeld();
      if (current) {
        // T131: P0가 끝났는데 진입 안내가 대기 중이면 최소 간격 없이 바로 끼워 넣는다.
        // T235: 대기 중인 '건넜습니다'도 같다 — 12/14 17:07:36 crossed가 차량 안내 뒤에서
        // 최소 간격을 기다리다 다음 차량 안내에 밀려 7.8초 늦었다.
        // T259: 진입 안내는 앞말이 P1이어도 바로 낸다 — 12/28 시뮬 "앞에 횡단보도"(3.1초)
        // 뒤에서 최소 간격 1.5초를 기다리다 상한 3초를 넘겨 버려졌다.
        final pending = audioPolicy.pendingMessage;
        if (pending == phase.enteredCrosswalkMessage ||
            (priority == FeedbackPriority.p0 &&
                pending == phase.crossedCrosswalkMessage)) {
          _drainTimer?.cancel();
          _drainPending(afterP0: true);
        } else {
          _scheduleDrain();
        }
      }
    }
  }

  /// T132 ①(사용자 선택 A, 2026-10-25): 재생 중인 P0를 다른 P0가 끊는 순간에
  /// 진입 안내가 대기 중이고 처음 요청부터 3초(`entryMaxPendingWait`) 안이면, 진입
  /// 안내를 그 순간 말하고(`say` why=p0_cut, 앞 P0는 `say.end` res=cut) 끊으려던 P0는
  /// T131 규칙으로 기다리게 한다(`say.defer` why=insert). 차도(danger)와, P0 규칙상
  /// 끊지 않는 P0(busy_p0·same_p0)는 해당하지 않는다. 끼웠으면 true.
  ///
  /// 10/25 저녁 기록: 진입 안내 만료 6건 중 5건은 첫 P0가 1.5~2.35초에 다른 P0
  /// (강조 문장 4·반대 방향 1)에 끊겨, 다음 P0가 끝났을 때 이미 3초가 지났다.
  bool _insertEntryAtP0Cut(
      String message, P0Rank rank, double? rate, DateTime now) {
    if (rank == P0Rank.danger ||
        audioPolicy.activePriority != FeedbackPriority.p0) {
      return false;
    }
    final entry = AppStrings.of(_language).enteredCrosswalkMessage;
    final at = audioPolicy.pendingAt;
    if (audioPolicy.pendingMessage != entry || at == null) return false;
    if (audioPolicy.decide(FeedbackPriority.p0, now,
            rank: rank, message: message) !=
        SpeechAction.speakNow) {
      return false;
    }
    if (audioPolicy.pendingExpiry(now) != null) return false;
    audioPolicy.clearPending();
    // _speak는 첫 await 전까지 바로 실행된다 — 여기서 돌아오면 진입 안내가 이미
    // 재생 중(insertStartedAt 있음)이라 아래에서 이 P0를 기다리게 할 수 있다.
    unawaited(_speak(entry,
        priority: FeedbackPriority.p1, requestedAt: at, atP0Cut: true));
    if (audioPolicy.activeMessage != entry) {
      // 예산 등으로 진입 안내를 말하지 않았다 — 이 P0는 평소대로.
      return false;
    }
    _holdP0ForInsert(message, rank, rate, now);
    return true;
  }

  /// T131: 끼워 넣은 진입 안내 재생 중에 온 P0를 기다리게 한다. 슬롯은 1개 —
  /// 더 새 P0가 오면 그것으로 바꾼다(지금 상태에 맞는 쪽, 앞의 것은
  /// `say.cancel` why=superseded). 기다리기 시작하면 `say.defer` why=insert.
  void _holdP0ForInsert(
      String message, P0Rank rank, double? rate, DateTime now) {
    final old = _insertHeld;
    if (old != null) {
      EventLog.instance.log('say.cancel', {'text': old, 'why': 'superseded'});
    }
    _insertHeld = message;
    _insertHeldRank = rank;
    _insertHeldRate = rate;
    _insertHeldClass = _lastRawClass ?? '';
    EventLog.instance.log('say.defer', {'text': message, 'why': 'insert'});
    // 진입 안내가 [AudioPolicy.insertMaxHold] 안에 끝나지 않으면(느린 속도·TTS 멈춤)
    // 그때 내보낸다 — 이때는 정책이 기다리지 않으므로 진입 안내를 끊는다.
    final at = audioPolicy.insertStartedAt;
    if (_insertHoldTimer == null && at != null) {
      final left = at.add(AudioPolicy.insertMaxHold).difference(now);
      _insertHoldTimer = Timer(
          (left.isNegative ? Duration.zero : left) + drainMargin,
          _releaseInsertHeld);
    }
  }

  /// 감사 12/06 3번: 이탈 경고를 결국 말하지 않았으면 같은 방향 6초 묶음을 잡지 않게
  /// 마지막 경고 시각을 푼다(진동은 이미 나갔다).
  void _forgetUnsaidDeviation(P0Rank rank) {
    if (rank == P0Rank.deviation) _lastAlertTime = null;
  }

  /// T131: 기다리게 한 P0를 내보낸다. 기다리는 사이 분류 상태가 바뀌었으면
  /// (예: left 경고를 기다리는데 front로 돌아옴) 늦은 경고라 말하지 않는다
  /// (`say.cancel` why=state).
  void _releaseInsertHeld() {
    _insertHoldTimer?.cancel();
    _insertHoldTimer = null;
    final held = _insertHeld;
    _insertHeld = null;
    if (held == null) return;
    if ((_lastRawClass ?? '') != _insertHeldClass) {
      EventLog.instance.log('say.cancel', {'text': held, 'why': 'state'});
      _forgetUnsaidDeviation(_insertHeldRank);
      return;
    }
    unawaited(_speak(held,
        priority: FeedbackPriority.p0,
        rank: _insertHeldRank,
        rate: _insertHeldRate));
  }

  /// T108 Q2: 대기 슬롯을 최소 간격이 끝나는 시각에 꺼내도록 예약한다.
  ///
  /// T108 전에는 발화가 끝나자마자 꺼냈는데, 그 순간은 최소 간격(끝난 뒤 1.5초)
  /// 안이라 P1이 다시 버려졌다(10/02 기록 L3367 대기 -> L3378 min_gap 버림).
  void _scheduleDrain() {
    if (audioPolicy.pendingPriority == null) return;
    final now = DateTime.now();
    final allowed = audioPolicy.nextAllowedAt;
    final wait = drainDelay(allowed, now);
    _drainTimer?.cancel();
    _drainTimer = Timer(wait, _drainPending);
  }

  /// 대기 슬롯에 남은 항목을 꺼내 발화한다. TTL이 지났으면 버린다 —
  /// 늦게 도착한 안내는 정보가 아니라 오정보다. T126: TTL은 마지막 P0가 끝난
  /// 때부터 센다(`AudioPolicy.pendingExpiry`).
  ///
  /// T131: [afterP0]면 P0가 끝난 직후 끼워 넣는 진입 안내다(최소 간격을 보지 않음).
  void _drainPending({bool afterP0 = false}) {
    final pri = audioPolicy.pendingPriority;
    final msg = audioPolicy.pendingMessage;
    final at = audioPolicy.pendingAt;
    if (pri == null || msg == null || at == null) return;
    // 그사이 다른 발화가 시작됐으면 그 발화가 끝날 때 다시 꺼낸다.
    if (audioPolicy.activePriority != null) return;
    // T261: 신호 색이 기다리면 먼저 말한다. 남은 항목은 그 말이 끝날 때 다시 꺼낸다.
    if (_signal != null && _yieldsToSignal(msg)) {
      _pumpSignal();
      if (audioPolicy.activePriority != null) return;
    }
    final expiredWhy = audioPolicy.pendingExpiry(DateTime.now());
    audioPolicy.clearPending();
    if (expiredWhy != null) {
      EventLog.instance.log(
          'say.ttl', {'text': msg, 'p': pri.index, 'why': expiredWhy});
      return;
    }
    unawaited(_speak(msg, priority: pri, requestedAt: at, afterP0: afterP0));
  }

  /// T106: 진동 기록 한 줄의 내용. [kind]는 left·right·recover·road·line_on.
  /// 앱이 진동을 **요청한** 기록이다 — 모터가 실제로 떨렸는지는 알 수 없다.
  /// T132 ④: 방향 진동이면 [level](`lvl`, 이탈 단계)과 [gapMs](`gap`, 적용한
  /// 같은 방향 반복 간격)를 붙인다.
  @visibleForTesting
  static Map<String, Object?> vibrationLogData(
    String kind,
    List<int> pattern, {
    required bool hasVibrator,
    required bool supportsPattern,
    required int fallbackMs,
    int? level,
    int? gapMs,
    String? src,
    String? out,
  }) {
    final extra = {
      if (level != null) 'lvl': level,
      if (gapMs != null) 'gap': gapMs,
      // T142: 반복 타이머로 울린 것만 'timer'(경고 호출로 울린 것은 종전 형식 그대로).
      if (src != null) 'src': src,
      // T153: 진동 모듈을 붙였을 때만 — phone(대체)/both(모듈+폰). 없으면 종전 형식.
      if (out != null) 'out': out,
    };
    if (!hasVibrator) {
      return {'kind': kind, 'ok': false, 'why': 'no_vibrator', ...extra};
    }
    return {
      'kind': kind,
      'ok': true,
      'mode': supportsPattern ? 'pattern' : 'single',
      'pat': supportsPattern ? pattern : <int>[0, fallbackMs],
      ...extra,
    };
  }

  /// T153: 모듈로만 낸 진동의 `vib` 줄. 폰 진동은 요청하지 않았다(`out`=ble).
  @visibleForTesting
  static Map<String, Object?> moduleVibrationLogData(
    String kind,
    List<int> pattern, {
    int? level,
    int? gapMs,
    String? src,
  }) =>
      {
        'kind': kind,
        'ok': true,
        'out': 'ble',
        'pat': pattern,
        if (level != null) 'lvl': level,
        if (gapMs != null) 'gap': gapMs,
        if (src != null) 'src': src,
      };

  // Marks vibration as active and (re)schedules the timer that will clear
  // it. Cancelling any previous timer first guarantees that only the most
  // recently started vibration decides when `isVibrating` goes back to
  // false, even if alert() is called again before the previous vibration's
  // 500ms window elapsed (e.g. a left->right class change bypasses the
  // cooldown).
  @visibleForTesting
  void activateVibrationIndicator([int? durationMs]) {
    isVibrating.value = true;
    _vibrationTimer?.cancel();
    _vibrationTimer = Timer(
      Duration(milliseconds: durationMs ?? _vibrationDurationMs),
      () => isVibrating.value = false,
    );
  }

  // T38 fix: vibration (the app's core safety feedback) must never be
  // blocked by TTS. Previously `await _speak(message)` ran before the
  // vibration branch, so a hung/slow `_tts.speak()` call (e.g. an
  // unresolved onError, see _speak()'s doc comment) would delay or
  // silently suppress vibration too. `unawaited` (dart:async) starts
  // speech without the vibration branch waiting on its completion; the
  // two feedback channels now run independently.
  //
  // T143: [edgeSteerClass]는 끝 규칙이 중앙 쪽으로 보내는 방향
  // (`DirectionResolver.edgeSteerClass`). "이미 틀었음"(front + 끝)이면 이 방향으로
  // 보통 단계(lvl0) 박자 진동을 낸다([edgeTurnedVibrationClass]).
  //
  // T164 L1: [levelAngleDegrees]가 있으면 단계([deviationLevel])는 그것으로 정한다
  // (`DirectionResolver.stageAngle` — min(|평활각|, |c|)). 없으면 [angleDegrees].
  // 로그 'ang'은 종전대로 [angleDegrees](c)이고, 단계 각은 'lvAng'으로 남긴다.
  //
  // T167 A: [smoothedAngleDegrees]는 평활각 a(위치·끝 보정 없음). 이탈 상태에서 a가
  // 이미 중앙 쪽이면 진동을 쉰다([isTurnedToCentre], `vib.skip`).
  Future<void> alert(String detectedClass, double confidence,
      {double? angleDegrees,
      double? levelAngleDegrees,
      double? smoothedAngleDegrees,
      bool atEdge = false,
      String? edgeSteerClass,
      String? edgeOff}) async {
    final now = clock();
    _lastSmoothedAngle = smoothedAngleDegrees;

    // T63: 발화 여부와 무관하게 진짜 직전 클래스를 먼저 뽑아 둔다 —
    // 아래에서 _lastRawClass를 덮어쓰기 전에 읽어야 전이를 감지할 수 있다.
    final previous = _lastRawClass ?? '';
    _lastRawClass = detectedClass;

    // T130: 대기 중인 진입 안내는 횡단보도 위를 벗어나면 취소한다.
    cancelPendingEntryOnState(detectedClass);
    // T191: 보류 중인 '차도입니다'는 approach·위가 되면 취소한다(구간 안내보다 먼저).
    cancelHeldRoadOnState(detectedClass);
    // T164 2단계 #4: 횡단보도를 벗어나면(none/approach/crossed) 재이탈 확인 창을 닫는다.
    if (!DirectionResolver.isOnCrosswalk(detectedClass)) recoveryRecheck.close();

    // 음성 — 이탈 경고는 P0다. 무음 예산·최소 간격에서 면제되며, 재생 중인
    // 하위 등급 안내를 끊는다. T84: 강도는 각도로 판정한다(confidence는
    // 더 이상 강도에 쓰지 않는다 — 호출부 호환을 위해 인자는 남겨 둔다).
    // T121 F2: 구간 안내보다 **먼저** 요청한다. 같은 프레임에 "진입했습니다"(P1)가
    // 함께 나면 P1은 이탈 경고 재생 중이라 기존 대기 규칙(wait_p0, TTL 3초)을 따른다.
    // 전에는 P1을 먼저 요청해 P0가 그것을 끊어야 했고, 그 경쟁에서 P0가 삼켜졌다.
    final message = decideMessage(
        detectedClass, levelAngleDegrees ?? angleDegrees, now,
        atEdge: atEdge);
    // 구간 전이 안내(P1) — "횡단보도에 진입했습니다" / "횡단보도를 건넜습니다".
    // 반복 경고가 아니라 1회성 사실이므로 이탈 경고보다 낮은 우선순위다.
    // (이탈 경고를 말하기 전에 판정만 먼저 한다 — 소리 상태에 기대지 않는다.)
    final phaseMessage = decidePhaseMessage(previous, detectedClass, now);
    // T236(Astra 판정 R9, 사용자 "결합 문장을 시험해보자" 2026-12-17): 진입과 **보통**
    // 이탈이 같은 프레임이면 "진입. 2시 방향으로 가세요." 한 문장(P0 이탈 순위)으로 말한다.
    // 12/14: 진입 13번 중 10번이 방향 지시 뒤 1.2~2.4초에, 2번은 3초 상한으로 버려짐.
    // 강한 이탈·가장자리·빠른 상승은 합치지 않는다(교정 먼저, 진입은 종전 대기 규칙).
    final combined = combineEntryDirection
        ? combinedEntryMessage(phaseMessage, message)
        : null;
    if (combined != null) {
      EventLog.instance.log('say.combine', {'entry': phaseMessage, 'dir': message});
      unawaited(_speak(combined, priority: FeedbackPriority.p0));
    } else if (message != null) {
      unawaited(_speak(message,
          priority: FeedbackPriority.p0,
          rate: _lastDecisionRapid ? rapidRate(_speechRate) : null));
    }

    if (phaseMessage != null) {
      // T108 Q3: "앞에 횡단보도"는 재생 중이거나 대기 중인
      // "멈춤 블록입니다"를 대체한다(같은 연석에서 같은 뜻 — 멈춰서 확인).
      final dotBlock = AppStrings.of(_language).surfaceDotBlockMessage;
      final supersedes = supersedesDotBlock(
          phaseMessage, audioPolicy.activeMessage,
          approachMessage: AppStrings.of(_language).approachAheadMessage,
          dotBlockMessage: dotBlock);
      // T118: 보류 중인 멈춤 블록은 말하지 않고 앞에 횡단보도만 말한다.
      if (phaseMessage == AppStrings.of(_language).approachAheadMessage &&
          _heldDotBlockAt != null) {
        _dotBlockTimer?.cancel();
        _heldDotBlockAt = null;
        EventLog.instance
            .log('say.cancel', {'text': dotBlock, 'why': 'superseded'});
      }
      if (phaseMessage == AppStrings.of(_language).approachAheadMessage &&
          audioPolicy.pendingMessage == dotBlock) {
        audioPolicy.clearPending();
        EventLog.instance
            .log('say.cancel', {'text': dotBlock, 'why': 'superseded'});
      }
      // T157 B: 진입 순간 대기 슬롯의 '앞에 횡단보도'는 이미 늦은 말이다 — 지우고 진입을
      // 넣는다(10/29 16:19:56, 기록 줄 5296·5327·5335: 진입 slot_full 뒤 위에서 '앞에 횡단보도').
      final strings = AppStrings.of(_language);
      // T187(사용자 승인 2026-11-11): 대기 중인 '건넜습니다'는 새 '앞에 횡단보도'·
      // '진입'이 나오면 지난 횡단의 늦은 말이다 — 지우고 새 안내를 넣는다
      // (11/11 17:54:50 대기 -> 17:54:54 진입 0.5초 뒤 재생, 앞에 횡단보도·진입은
      // slot_full로 버려짐, `logs/log_20261111_175418.jsonl` 줄 509·555·566·580).
      if ((phaseMessage == strings.approachAheadMessage ||
              phaseMessage == strings.enteredCrosswalkMessage) &&
          audioPolicy.pendingMessage == strings.crossedCrosswalkMessage) {
        audioPolicy.clearPending();
        EventLog.instance.log('say.cancel',
            {'text': strings.crossedCrosswalkMessage, 'why': 'stale_crossed'});
      }
      if (phaseMessage == strings.enteredCrosswalkMessage &&
          audioPolicy.pendingMessage == strings.approachAheadMessage) {
        audioPolicy.clearPending();
        EventLog.instance.log('say.cancel',
            {'text': strings.approachAheadMessage, 'why': 'entry'});
      }
      // T198: 대기 중인 보행 정보는 진입 순간 늦은 말이다 — 진입 안내를 넣는다.
      if (phaseMessage == strings.enteredCrosswalkMessage &&
          _lastWalkInfo != null &&
          audioPolicy.pendingMessage == _lastWalkInfo) {
        audioPolicy.clearPending();
        EventLog.instance
            .log('say.cancel', {'text': _lastWalkInfo!, 'why': 'entry'});
      }
      // T236: 결합 문장으로 이미 말했으면 진입 안내를 따로 내지 않는다.
      if (combined == null) {
        unawaited(_speak(phaseMessage,
            priority: FeedbackPriority.p1, supersedes: supersedes));
      }
      // T198: "앞에 횡단보도" 뒤에 주변 신호등·음향신호기 정보를 P1로 잇는다
      // (재생 중인 P1 뒤에서 기다림). 정보가 없으면 아무것도 하지 않는다.
      if (phaseMessage == strings.approachAheadMessage) {
        final info = approachInfo?.call();
        if (info != null && info.isNotEmpty) {
          _lastWalkInfo = info;
          unawaited(_speak(info, priority: FeedbackPriority.p1));
        }
      }
    }

    // T239: "건넜습니다"를 먼저 요청한 뒤, 횡단 중 막혔던 경로 안내를 다시 정하게 한다.
    if (DirectionResolver.isOnCrosswalk(previous) && !onCrosswalk) {
      onLeftCrosswalk?.call();
    } else if (previous != 'approach' && atKerb) {
      onApproach?.call();
    }

    // 이탈에서 회복했을 때의 확인 안내(P0 회복 순위). 처음부터 똑바로 가는
    // 경우는 절대 나가지 않는다. T108 Q1: 바로 말하지 않고 보류한다.
    final recoveryMessage =
        decideRecoveryMessage(previous, detectedClass, now, atEdge: atEdge);
    if (recoveryMessage != null) _holdRecovery(recoveryMessage, now, edge: false);

    // T102: 끝에서 이미 중앙 쪽으로 틀었을 때의 확인 안내(회복 안내와 같은
    // 채널). 위 회복 안내는 atEdge면 침묵하므로 둘이 함께 나가지 않는다.
    final edgeTurnedMessage =
        decideEdgeTurnedMessage(detectedClass, now,
            atEdge: atEdge, edgeSteerClass: edgeSteerClass);
    if (edgeTurnedMessage != null) {
      _holdRecovery(edgeTurnedMessage, now, edge: true);
    }

    // T108 Q1: 보류한 회복 안내를 front가 유지됐으면 말하고, 흔들렸으면 취소한다.
    final deviationPlaying = audioPolicy.activePriority == FeedbackPriority.p0 &&
        (audioPolicy.activeRank ?? P0Rank.deviation).index <
            P0Rank.recovery.index;
    final held = _heldRecovery;
    final heldAt = _heldRecoveryAt;
    if (held != null && heldAt != null) {
      final verdict =
          decideHeldRecovery(detectedClass, heldAt, now,
              deviationPlaying: deviationPlaying,
              edge: _heldRecoveryIsEdge,
              atEdgeNow: atEdge);
      switch (verdict) {
        case HeldRecoveryVerdict.wait:
          break;
        case HeldRecoveryVerdict.speak:
          _clearHeldRecovery();
          unawaited(_speak(held,
              priority: FeedbackPriority.p0, rank: P0Rank.recovery));
        case HeldRecoveryVerdict.cancel:
          // 흔들림 — 말하지 않았으므로 쿨다운도 되돌려, 곧 진짜로 회복하면 안내한다.
          if (_heldRecoveryIsEdge) {
            _lastEdgeTurnedAt = null;
          } else {
            _lastRecoveryAt = null;
          }
          _clearHeldRecovery();
          EventLog.instance.log('say.cancel', {'text': held, 'why': 'flicker'});
        case HeldRecoveryVerdict.expire:
          _clearHeldRecovery();
          EventLog.instance.log('say.ttl', {'text': held, 'p': 0});
      }
    }

    // 진동 — T61: 좌/우 패턴을 분리했다. 이전에는 두 방향이 같은 진동이라
    // 방향 정보가 음성에만 존재했고, 도로 소음에 음성이 묻히면 방향이 통째로
    // 사라졌다. `front`로 복귀할 때는 짧은 확인 진동 1회가 나간다.
    // T136(사용자 승인): 좌우를 다시 같은 패턴(짧게 1번)으로 — 방향은 음성으로만.
    // 음성이 쿨다운에 걸린 프레임에서도 진동 판단은 별도로 수행한다.
    // T132 ④: 같은 방향 반복 간격은 이번 프레임의 이탈 단계로 정한다.
    // T143: "이미 틀었음"은 무음 직진이 아니라 끝 유도 방향의 보통 단계 박자.
    final edgeTurnedVib =
        edgeTurnedVibrationClass(detectedClass, atEdge, edgeSteerClass);
    var vibClass = edgeTurnedVib ?? detectedClass;
    var vibLevel = edgeTurnedVib != null ? 0 : (_frameDeviationLevel ?? 0);
    // T157 P1: 내려갈 때(같은 방향 낮은 단계·직진)는 박자를 한 단계씩 최소 시간 유지한다.
    // 직진이어도 유지가 끝날 때까지 lvl0 박자를 내고, 끝나면 그때 직진 확인(진동·딩).
    if (vibClass == 'left' || vibClass == 'right' || vibClass == 'front') {
      vibClass = _applyLevelDwell(vibClass, vibLevel, now);
      if (vibClass != 'front') vibLevel = levelDwell.level;
    } else {
      levelDwell.reset();
    }
    // T194 B: 좌/우에서 front로 돌아온 복귀 진동·딩은 front가 [recoveryHold] 이어진 뒤에만
    // 낸다(그 전에 좌/우가 다시 나오면 복귀 없이 이탈 유지). 진동 정책은 부르지 않아
    // 이탈 상태로 남는다. `_frontSince`는 위 [decideMessage]가 묶음 해제에 쓰는 같은 시각.
    final lastVib = vibrationPolicy.lastClass;
    final frontHold = vibClass == 'front' &&
        (lastVib == 'left' || lastVib == 'right') &&
        (_frontSince == null || now.difference(_frontSince!) < recoveryHold);
    final pattern = frontHold
        ? null
        : vibrationPolicy.decidePattern(vibClass, now, _vibrationDurationMs,
            level: vibLevel);
    // T167 A: 이탈 상태(left/right)의 방향 진동인데 a가 이미 중앙 쪽이면 쉰다.
    // 끝 '이미 틀었음'(front + 끝, [edgeTurnedVibrationClass])·하강 유지(T157 P1, front)는
    // 이탈 상태가 아니라서 대상이 아니다. 진동 정책의 박자(마지막 진동 시각)는 낸 것처럼
    // 이어 간다 — 다시 바깥쪽을 보면 같은 간격으로 이어서 낸다.
    final turnedSkip = pattern != null &&
        edgeTurnedVib == null &&
        vibClass == detectedClass &&
        isTurnedToCentre(detectedClass, smoothedAngleDegrees);
    // T194 A: 정지 중 같은 쪽 좌우 진동은 첫 1번만([stillVibSkip]).
    _lastAtEdge = atEdge;
    final stillSkip = pattern != null &&
        !turnedSkip &&
        (vibClass == 'left' || vibClass == 'right') &&
        stillVibSkip(vibClass, vibrationPolicy.lastLevel, atEdge, now);

    // T106: 경고 입력과 이번에 낸 것(음성 문장 여부·진동 여부). 말이 안 나간
    // 이유(쿨다운)도 이 줄과 'say' 줄을 함께 보면 알 수 있다.
    EventLog.instance.log('alert', {
      'cls': detectedClass,
      'conf': confidence,
      'ang': angleDegrees,
      if (levelAngleDegrees != null) 'lvAng': levelAngleDegrees,
      // T164 2단계: 재이탈 확인 창 남은 ms(닫혀 있으면 null).
      'rcWin': recoveryRecheck.remainingMs(now),
      'edge': atEdge,
      // T174: 끝 위치였지만 끝 규칙을 껐으면 이유('state' 상태 밖 / 'entry' 진입 1.5초 안).
      if (edgeOff != null) 'edgeOff': edgeOff,
      'msg': message,
      'phase': phaseMessage,
      'recover': recoveryMessage,
      'edgeTurned': edgeTurnedMessage,
      'vib': pattern != null && !turnedSkip && !stillSkip,
      if (turnedSkip) 'vibSkip': 'turned',
      if (stillSkip) 'vibSkip': 'still',
      if (frontHold) 'vibHold': 'front',
      if (edgeTurnedVib != null) 'vibAs': edgeTurnedVib,
    });

    // T142: 같은 방향 반복은 타이머가 울린다 — 이탈이면 마지막 진동 + 지금 단계
    // 간격으로 다시 맞추고, 아니면 바로 멈춘다(틀린 방향 진동 방지).
    // T143: "이미 틀었음"도 중앙 쪽 방향(vibClass)·보통 단계로 타이머가 울린다.
    if (vibClass == 'left' || vibClass == 'right') {
      _dropDeferredChime('redeviated');
      directionTimer.noteUpdate(now);
      final last = vibrationPolicy.lastVibratedAt;
      if (last != null) {
        directionTimer.schedule(
            vibClass, vibrationPolicy.lastLevel, last, now);
      }
    } else {
      stopDirectionVibration('state', to: detectedClass);
    }

    if (pattern == null) return;
    if (turnedSkip) {
      _logVibSkip(detectedClass, smoothedAngleDegrees, src: null);
      return;
    }
    if (stillSkip) {
      _logVibSkip(vibClass, smoothedAngleDegrees, src: null, why: 'still');
      return;
    }

    final kind = vibClass == 'front' ? 'recover' : vibClass;
    // T139: 이탈에서 직진으로 돌아온 순간 짧은 '딩'을 더한다(확인 진동은 그대로).
    if (kind == 'recover') unawaited(playRecoverChime());
    await _vibrate(kind, pattern);
  }

  /// T157 P1: [levelDwell]로 이번 진동 방향을 정하고 바뀐 것을 `vib.dwell`로 남긴다.
  /// act=hold(판정보다 높은 박자 유지 시작)·step(한 단계 내림)·end(유지 끝, late=직진 판정
  /// 뒤 늦어진 ms). 판정과 같은 박자면 남기지 않는다.
  String _applyLevelDwell(String judged, int judgedLevel, DateTime now) {
    final wasHolding = levelDwell.holding;
    final prevCls = levelDwell.cls;
    final prevLevel = levelDwell.level;
    final out = levelDwell.resolve(
        judged == 'front' ? null : judged, judgedLevel, now);
    final late = levelDwell.releaseLate;
    if (out == null) {
      if (late != null) {
        EventLog.instance.log('vib.dwell', {
          'act': 'end',
          'cls': prevCls,
          'late': late.inMilliseconds,
        });
      }
      return 'front';
    }
    final to = judged == 'front' ? 'front' : judgedLevel;
    if (wasHolding && prevCls == out && levelDwell.level < prevLevel) {
      EventLog.instance.log('vib.dwell',
          {'act': 'step', 'cls': out, 'lvl': levelDwell.level, 'to': to});
    } else if (levelDwell.holding && !wasHolding) {
      EventLog.instance.log('vib.dwell',
          {'act': 'hold', 'cls': out, 'lvl': levelDwell.level, 'to': to});
    }
    return out;
  }

  /// T142: 반복 타이머가 예정 시각에 부른다. 판정이 멈췄으면(경고 호출이
  /// [DirectionRepeatTimer.staleAfter]보다 오래 없음) 울리지 않고 멈춘다.
  void _onDirectionDue() {
    final cls = directionTimer.cls;
    if (cls == null) return;
    final now = clock();
    if (directionTimer.stale(now)) {
      directionTimer.stop();
      EventLog.instance.log('vib.stop', {'why': 'stale', 'cls': cls});
      return;
    }
    final level = directionTimer.level;
    final pattern = vibrationPolicy.decidePattern(
        cls, now, _vibrationDurationMs,
        level: level);
    final last = vibrationPolicy.lastVibratedAt;
    if (last != null) directionTimer.schedule(cls, level, last, now);
    if (pattern == null) return;
    // T167 A: 반복 진동도 같다 — 지금 상태가 같은 방향 이탈이고 a가 중앙 쪽이면 쉰다.
    if (_lastRawClass == cls && isTurnedToCentre(cls, _lastSmoothedAngle)) {
      _logVibSkip(cls, _lastSmoothedAngle, src: 'timer');
      return;
    }
    if (stillVibSkip(cls, level, _lastAtEdge, now)) {
      _logVibSkip(cls, _lastSmoothedAngle, src: 'timer', why: 'still');
      return;
    }
    unawaited(_vibrate(cls, pattern, src: 'timer'));
  }

  /// T167 A: 마지막 alert의 평활각 a(반복 타이머가 쓴다).
  double? _lastSmoothedAngle;

  /// T167 A(2026-11-06, 사용자 승인 — `train/field_1106/report.md` §4 재생 (2)):
  /// 이탈 방향 [cls]인데 평활각 a가 이미 중앙 쪽이거나 그 너머인가.
  ///   | cls   | a          | 결과 |
  ///   | left  | a <= 0     | true (진동 쉼) |
  ///   | right | a >= 0     | true |
  ///   | 그 밖·a 없음 | —   | false (지금처럼 진동) |
  /// 부호는 `DirectionResolver.resolve`와 같다(a > 0 → left).
  /// 재생: 11/06 L1488 2회·L6449 3회·L6975 2회 = 7회 제거, 진짜 이탈 진동 손실 0.
  static bool isTurnedToCentre(String cls, double? a) {
    if (a == null) return false;
    if (cls == 'left') return a <= 0;
    if (cls == 'right') return a >= 0;
    return false;
  }

  void _logVibSkip(String kind, double? a,
      {String? src, String why = 'turned'}) {
    EventLog.instance.log('vib.skip', {
      'kind': kind,
      'why': why,
      'a': a,
      'lvl': vibrationPolicy.lastLevel,
      if (src != null) 'src': src,
    });
  }

  /// T142: 같은 방향 반복 진동을 바로 멈춘다 — 상태가 이탈이 아니게 됨(`state`),
  /// hold(`hold`), 앱 일시정지·화면 꺼짐(`pause`), 화면 종료(`dispose`).
  /// 돌고 있던 타이머를 멈췄을 때만 `vib.stop`을 남긴다.
  void stopDirectionVibration(String why, {String? to}) {
    // T157 P1: 하강 유지도 함께 비운다(hold 뒤 첫 판정이 옛 단계를 이어 내리지 않게).
    levelDwell.reset();
    if (!directionTimer.stop()) return;
    EventLog.instance
        .log('vib.stop', {'why': why, if (to != null) 'to': to});
    // T153: 모듈 펄스는 스스로 꺼지지만, 켜져 있는 중이면 바로 끈다.
    _vibModule?.sendStop(why);
  }

  /// G(사용자 결정 2026-11-24): 설정 화면에 들어가 인식을 멈출 때 부른다. 반복 진동을
  /// 멈추고, 보류·대기 중인 안내(차도 보류, 멈춤 블록 보류, 대기 슬롯, 끼운 P0, 딩 보류,
  /// 회복 보류)를 말하지 않고 버린 뒤, 말하는 중인 음성을 끊는다. dispose와 달리 서비스는
  /// 계속 쓴다(설정 화면의 미리 듣기 등).
  /// shortcut: stop과 speak 사이에 이미 들어간 발화 1개는 막지 못함(수 ms 창), 문제 되면 세대 번호로 막기.
  Future<void> pauseGuidance() async {
    stopDirectionVibration('settings');
    _drainTimer?.cancel();
    _drainTimer = null;
    audioPolicy.clearPending();
    _dropTurn();
    cancelSignal('settings');
    _insertHoldTimer?.cancel();
    _insertHoldTimer = null;
    _insertHeld = null;
    _dotBlockTimer?.cancel();
    _heldDotBlockAt = null;
    _clearHeldRoad();
    if (_chimeDeferredAt != null) _clearDeferredChime();
    _clearHeldRecovery();
    try {
      await _tts.stop();
    } catch (e) {
      debugPrint('FeedbackService.pauseGuidance: stop error: $e');
    }
  }

  /// 진동을 내고 `vib` 줄을 남긴다. [src]는 T142 타이머로 울린 것만 'timer'.
  /// T236 R9: 진입+보통 이탈을 한 문장으로 합칠지(시험 중, 기본 켬). 끄면 종전 T121 순서
  /// (이탈 경고 먼저, 진입은 대기).
  bool combineEntryDirection = true;

  /// T236 R9: [phase]가 진입이고 [direction]이 보통 이탈 문장일 때만 결합 문장, 아니면 null.
  @visibleForTesting
  String? combinedEntryMessage(String? phase, String? direction) {
    final s = AppStrings.of(_language);
    if (phase != s.enteredCrosswalkMessage || direction == null) return null;
    if (direction != s.leftDeviationMessageMild &&
        direction != s.rightDeviationMessageMild) {
      return null;
    }
    return s.enteredWithDirection(direction);
  }

  /// T236(Astra 판정 R4): 긴급 진동(차량·차도, 1,550ms)이 끝나는 시각.
  /// 12/14 기록: 긴급 진동 58번 중 26번이 패턴이 끝나기 전 다른 진동(방향 29·차량 18·
  /// 기타 3번)으로 덮였다 — 안드로이드는 새 진동이 진행 중인 패턴을 바꾼다.
  DateTime? _urgentUntil;

  /// T236 R4: 긴급 진동을 [now]부터 [totalMs] 동안 낸다고 적는다.
  @visibleForTesting
  void noteUrgentVibration(DateTime now, int totalMs) =>
      _urgentUntil = now.add(Duration(milliseconds: totalMs));

  /// T236 R4: 긴급 진동 중이면 이 진동을 건너뛰고(`vib.skip` why=urgent) true.
  @visibleForTesting
  bool skipForUrgent(String kind, DateTime now) {
    final until = _urgentUntil;
    if (until == null || !now.isBefore(until)) return false;
    EventLog.instance.log('vib.skip', {'kind': kind, 'why': 'urgent'});
    return true;
  }

  Future<void> _vibrate(String kind, List<int> pattern, {String? src}) async {
    if (skipForUrgent(kind, clock())) return;
    // T132 ④: 방향 진동이면 단계와 적용한 반복 간격(ms)을 함께 남긴다.
    final directional = kind == 'left' || kind == 'right';
    final level = directional ? vibrationPolicy.lastLevel : null;
    final gapMs =
        directional ? vibrationPolicy.lastInterval.inMilliseconds : null;
    // T136: 방향 진동은 단일 진동으로 내려가도 짧게(가장 짧은 간격 400ms보다 짧게).
    final fallbackMs =
        directional ? VibrationPolicy.directionPulseMs : _vibrationDurationMs;
    // T153: 모듈이 연결돼 있으면 가야 할 쪽 모터로 보낸다. 폰을 함께 내지 않으면 끝.
    final out = _sendToVibModule(kind, pattern, src: src);
    if (out == 'ble' && !vibModuleWithPhone) {
      EventLog.instance.log(
          'vib',
          moduleVibrationLogData(kind, pattern,
              level: level, gapMs: gapMs, src: src));
      final total = pattern.fold<int>(0, (a, b) => a + b);
      activateVibrationIndicator(total > 0 ? total : fallbackMs);
      return;
    }
    final phoneOut = out == 'ble' ? 'both' : out;
    if (await Vibration.hasVibrator() ?? false) {
      // 패턴 진동을 지원하지 않는 기기에서는 단일 진동으로 내려간다.
      // 방향은 음성으로만 전달되지만, 아무 알림도 없는 것보다는 낫다.
      final supportsPattern = await Vibration.hasCustomVibrationsSupport();
      if (supportsPattern) {
        Vibration.vibrate(pattern: pattern);
      } else {
        Vibration.vibrate(duration: fallbackMs);
      }
      EventLog.instance.log(
          'vib',
          vibrationLogData(kind, pattern,
              hasVibrator: true,
              supportsPattern: supportsPattern,
              fallbackMs: fallbackMs,
              level: level,
              gapMs: gapMs,
              src: src,
              out: phoneOut));
      final total = pattern.fold<int>(0, (a, b) => a + b);
      activateVibrationIndicator(total > 0 ? total : fallbackMs);
    } else {
      EventLog.instance.log(
          'vib',
          vibrationLogData(kind, pattern,
              hasVibrator: false,
              supportsPattern: false,
              fallbackMs: fallbackMs,
              level: level,
              gapMs: gapMs,
              src: src,
              out: phoneOut));
    }
  }

  /// T139(사용자 승인, 2026-10-27 실기기 "방향 진동과 복귀 확인 진동이 구분이 잘 안 간다"):
  /// 복귀 확인음을 낸다. 기본은 안드로이드 ToneGenerator(`MainActivity.kt`, 사용자 선택
  /// "폰 기본 신호음") — 새 패키지·음원 없음. 테스트는 이 값을 바꿔 끼운다.
  @visibleForTesting
  Future<void> Function()? chimePlayer = _playPlatformChime;

  /// T164 2단계: 복귀 효과음 뒤 재이탈 확인 창([RecoveryRecheck]). 효과음이 울리면
  /// 여기서 열고, 화면(`camera_screen`)이 판정마다 `isActive`로 읽는다.
  final RecoveryRecheck recoveryRecheck = RecoveryRecheck();

  static const _chimeChannel =
      MethodChannel('io.github.ssong2332.walkguide/chime');

  static Future<void> _playPlatformChime() =>
      _chimeChannel.invokeMethod<void>('play');

  /// T147: TTS 중 복귀 딩을 보류하는 상한. 10/28 기록에서 건너뛴 50번의 남은 음성
  /// 시간은 중앙값 0.52초, 2초 넘는 것 3번(2.31·2.34·2.56초) — 2초면 재이탈이 아닌
  /// 38번 중 37번을 살리고, 복귀 뒤 2초가 지난 딩은 "방금 돌아왔다"는 뜻이 흐려진다.
  static const chimeDeferMax = Duration(seconds: 2);
  DateTime? _chimeDeferredAt;
  Timer? _chimeDeferTimer;

  /// T139: 이탈(left/right)에서 직진(front)으로 돌아온 순간의 '딩'.
  /// T147: TTS가 말하는 중이면 버리지 않고 보류한다(`chime` defer=tts) — 음성과 겹치면
  /// 둘 다 안 들린다. 음성이 끝났을 때 아직 직진이면 울리고(ok after=tts dt), 그 사이
  /// 다시 이탈하면(drop=redeviated) / 직진이 아니면(drop=state) /
  /// [chimeDeferMax]가 지나면(drop=timeout) 버린다.
  @visibleForTesting
  Future<void> playRecoverChime() async {
    if (isSpeaking.value) {
      if (_chimeDeferredAt != null) return; // 이미 보류 중 — 먼저 것을 유지
      _chimeDeferredAt = clock();
      _chimeDeferTimer = (timerFactory ?? Timer.new)(
          chimeDeferMax, () => _dropDeferredChime('timeout'));
      isSpeaking.addListener(_onSpeakingForChime);
      EventLog.instance.log('chime', {'why': 'recover', 'defer': 'tts'});
      return;
    }
    await _playChime(const {});
  }

  void _onSpeakingForChime() {
    if (isSpeaking.value || _chimeDeferredAt == null) return;
    if (clock().difference(_chimeDeferredAt!) > chimeDeferMax) {
      _dropDeferredChime('timeout');
    } else if (_lastRawClass != 'front') {
      _dropDeferredChime('state', to: _lastRawClass);
    } else {
      final dt = _clearDeferredChime();
      unawaited(_playChime({'after': 'tts', 'dt': dt}));
    }
  }

  /// 보류를 풀고 보류한 뒤 지난 시간(ms)을 돌려준다.
  int _clearDeferredChime() {
    final dt = clock().difference(_chimeDeferredAt!).inMilliseconds;
    _chimeDeferredAt = null;
    _chimeDeferTimer?.cancel();
    _chimeDeferTimer = null;
    isSpeaking.removeListener(_onSpeakingForChime);
    return dt;
  }

  void _dropDeferredChime(String why, {String? to}) {
    if (_chimeDeferredAt == null) return;
    final dt = _clearDeferredChime();
    EventLog.instance.log('chime', {
      'why': 'recover',
      'drop': why,
      'dt': dt,
      if (to != null) 'to': to,
    });
  }

  Future<void> _playChime(Map<String, Object> extra) async {
    final player = chimePlayer;
    if (player == null) {
      EventLog.instance.log('chime',
          {'why': 'recover', ...extra, 'ok': false, 'fail': 'no_player'});
      return;
    }
    // 채널 실패·ToneGenerator 생성 실패는 소리 없이 넘어가고 사유만 남긴다.
    try {
      await player();
      EventLog.instance.log('chime', {'why': 'recover', ...extra, 'ok': true});
      // T164 2단계: 실제로 울린 효과음만 재이탈 확인 창을 연다(drop·실패는 안 엶).
      recoveryRecheck.onChime(clock());
    } on PlatformException catch (e) {
      EventLog.instance.log(
          'chime', {'why': 'recover', ...extra, 'ok': false, 'fail': e.code});
    } on MissingPluginException {
      EventLog.instance.log('chime',
          {'why': 'recover', ...extra, 'ok': false, 'fail': 'no_channel'});
    } catch (e) {
      EventLog.instance.log(
          'chime', {'why': 'recover', ...extra, 'ok': false, 'fail': '$e'});
    }
  }

  /// T104: 노면 안내(`SurfaceGuide` 이벤트)를 말하고 진동한다.
  /// 등급·진동은 `docs/AudioPolicy.md` 노면 안내 표(사용자 확정 2026-09-30):
  ///   차도 P0 + 짧게 3번 / 멈춤 블록 P1 / 선형 방향·벗어남 P2 / 블록 위 = 진동만(짧게 1번).
  /// T137: 선형 방향·벗어남은 [SurfaceGuide.isMuted]면 말하지 않고 `surf.mute`만 남긴다.
  Future<void> surfaceAlert(List<SurfaceEvent> events) async {
    if (events.isEmpty) return;
    final strings = AppStrings.of(_language);
    final shortMs = (_vibrationDurationMs ~/ 4).clamp(80, _vibrationDurationMs);
    List<int>? pattern;
    final muted = [for (final e in events) if (SurfaceGuide.isMuted(e)) e.name];
    if (muted.isNotEmpty) {
      EventLog.instance.log('surf.mute', {'names': muted});
    }
    // T191: 차도는 음성·진동을 함께 [roadDeferHold] 동안 보류한다([_holdRoad]).
    // 같은 판정의 선형 블록 위 진동은 종전처럼 차도 진동이 대신한다(지금은 내지 않음).
    final hasRoad = events.contains(SurfaceEvent.road);
    for (final e in events) {
      if (SurfaceGuide.isMuted(e)) continue;
      switch (e) {
        case SurfaceEvent.road:
          _holdRoad(strings.surfaceRoadMessage, shortMs);
        case SurfaceEvent.dotBlock:
          if (holdsDotBlock(_lastRawClass ?? '')) {
            _holdDotBlock(strings.surfaceDotBlockMessage, DateTime.now());
          } else {
            unawaited(_speak(strings.surfaceDotBlockMessage,
                priority: FeedbackPriority.p1));
          }
        case SurfaceEvent.linearRight:
          unawaited(_speak(strings.surfaceLinearRightMessage,
              priority: FeedbackPriority.p2));
        case SurfaceEvent.linearLeft:
          unawaited(_speak(strings.surfaceLinearLeftMessage,
              priority: FeedbackPriority.p2));
        case SurfaceEvent.linearLost:
          unawaited(_speak(strings.surfaceLinearLostMessage,
              priority: FeedbackPriority.p2));
        case SurfaceEvent.linearOn:
          if (!hasRoad) pattern ??= <int>[0, shortMs];
      }
    }
    if (pattern == null) return;
    await _surfaceVibrate('line_on', pattern);
  }

  /// T191(사용자 선택 (가), 2026-11-12): '차도입니다'(음성 + 짧게 3번 진동)를 이만큼
  /// 보류한다. 그사이 분류 상태가 approach·위(front/left/right)가 되면 — 곧
  /// '앞에 횡단보도'·'횡단보도 진입'이 나온다 — 말하지 않고 `say.cancel`
  /// why=road_before_cw를 남긴다([cancelHeldRoadOnState]).
  ///
  /// 근거(11/12 실기기, 빌드 2bccfa2, `logs/crosswalk log 2bccfa2.txt`,
  /// `train/field_1112/report.md` 6절): '차도입니다' 12번 중 6번이 횡단보도 상태
  /// 전환 5.18·2.01·2.31·2.36·3.71·3.74초 전에 나왔다. 2초는 0번, 3초는 3번
  /// (2.01·2.31·2.36), 4초는 5번을 취소한다. 3초는 진짜 차도 안내도 3초 늦춘다
  /// (1m/s 보행이면 약 3m — 추정). 사용자가 고른 1~2초에 가장 가까우면서 효과가 있는 값.
  static const roadDeferHold = Duration(seconds: 3);
  Timer? _roadTimer;
  DateTime? _heldRoadAt;
  String _heldRoadMessage = '';
  int _heldRoadShortMs = 0;

  /// T191: 보류 중인 '차도입니다'가 있는가.
  @visibleForTesting
  bool get holdsRoad => _heldRoadAt != null;

  /// T191: 이 분류 상태가 되면 보류 중인 차도를 취소한다 — approach·위.
  @visibleForTesting
  static bool cancelsHeldRoad(String detectedClass) =>
      detectedClass == 'approach' ||
      DirectionResolver.isOnCrosswalk(detectedClass);

  void _holdRoad(String message, int shortMs) {
    // 이미 보류 중이면 먼저 것의 시각을 지킨다(새로 늦추지 않는다).
    if (_heldRoadAt != null) {
      EventLog.instance.log('say.defer', {'text': message, 'why': 'road_dup'});
      return;
    }
    _heldRoadAt = clock();
    _heldRoadMessage = message;
    _heldRoadShortMs = shortMs;
    EventLog.instance.log('say.defer', {'text': message, 'why': 'road_wait'});
    _roadTimer = (timerFactory ?? Timer.new)(
        roadDeferHold, () => unawaited(_releaseHeldRoad()));
  }

  /// T191: 보류 중인 차도를 [detectedClass]가 approach·위면 취소한다. 취소했으면 true.
  @visibleForTesting
  bool cancelHeldRoadOnState(String detectedClass) {
    final at = _heldRoadAt;
    if (at == null || !cancelsHeldRoad(detectedClass)) return false;
    final dt = clock().difference(at).inMilliseconds;
    final message = _heldRoadMessage;
    _clearHeldRoad();
    EventLog.instance.log('say.cancel', {
      'text': message,
      'why': 'road_before_cw',
      'to': detectedClass,
      'dt': dt,
    });
    return true;
  }

  void _clearHeldRoad() {
    _heldRoadAt = null;
    _roadTimer?.cancel();
    _roadTimer = null;
  }

  /// T202: 분류기 원값(게이트 전 `cls.best`). 카메라 화면이 분류기가 돈 프레임마다 넣는다.
  String? _classifierBest;

  /// T202: 분류기가 실제로 돈 프레임의 원값(best 라벨)을 기록한다(`cls` 기록과 같은 값).
  void noteClassifierBest(String? label) => _classifierBest = label;

  /// T202(사용자 선택 (가) END 변형, 2026-11-24): 차도 보류가 **끝나는 순간** 분류기 원값이
  /// 위(front·left·right)면 말하지 않는다. 앱 판정이 cw 게이트로 none이 되어도 T191이
  /// 못 막던 젖은 야간 횡단보도 안 '차도입니다'(11/18 18:39:57.0)를 막는다.
  /// 보류 중 어느 프레임이든 보는 규칙은 진짜 차도 2건(11/11 18:23:05.3, 11/22 18:50:41.9)을
  /// 막아 버려 끝 순간만 본다(`train/t202/replay.csv`).
  @visibleForTesting
  bool cancelHeldRoadOnClassifier() {
    final at = _heldRoadAt;
    final best = _classifierBest ?? '';
    if (at == null || !DirectionResolver.isOnCrosswalk(best)) return false;
    final dt = clock().difference(at).inMilliseconds;
    final message = _heldRoadMessage;
    _clearHeldRoad();
    EventLog.instance.log('say.cancel', {
      'text': message,
      'why': 'road_raw_on',
      'to': best,
      'dt': dt,
    });
    return true;
  }

  Future<void> _releaseHeldRoad() async {
    if (_heldRoadAt == null) return;
    // 타이머 직전 프레임에 상태가 바뀌었을 수 있다 — 한 번 더 본다.
    if (cancelHeldRoadOnState(_lastRawClass ?? '')) return;
    if (cancelHeldRoadOnClassifier()) return;
    final message = _heldRoadMessage;
    final shortMs = _heldRoadShortMs;
    _clearHeldRoad();
    await sayRoad(message, shortMs);
  }

  /// T269: 차도를 끝까지 말한 뒤 이 안의 차도는 되풀이로 본다(추정값, 되풀이 간격 약 3.4초의 2번).
  static const roadRepeatYield = Duration(seconds: 7);
  DateTime? _roadSaidAt;
  String? _cueText; // 마지막으로 말하기 시작한 꺾기·도착 안내

  /// T191: 보류가 끝난 차도 안내를 지금 말하고 진동한다(T104 종전 경로 그대로).
  /// 테스트는 T132 차도(danger) 끊기 규칙을 이것으로 확인한다.
  @visibleForTesting
  Future<void> sayRoad(String message, int shortMs) async {
    // T269: 방금 말한 차도를 되풀이하는 것이면 길 안내(꺾기·도착)를 끊지 않고 진동만 낸다.
    // 게임 12/30: 3.4초마다 되풀이돼 도착 말이 6번 다 끊겼다. 처음 말하는 차도는 종전대로 끊는다.
    final said = _roadSaidAt;
    if (said != null &&
        clock().difference(said) < roadRepeatYield &&
        _cueText != null &&
        audioPolicy.activeMessage == _cueText) {
      EventLog.instance
          .log('say.cancel', {'text': message, 'why': 'road_repeat'});
    } else {
      // requestedAt을 넘기지 않는다 — P0 TTL(1초)이 보류 시간을 만료로 세지 않게.
      unawaited(_speak(message,
          priority: FeedbackPriority.p0,
          rank: P0Rank.danger, onEnd: (result) {
        if (result == 'done') _roadSaidAt = clock();
      }));
    }
    // T230: 차도는 긴급 — 길게 3번(종전 짧게 3번, T104).
    await _surfaceVibrate('road', urgencyPattern(Urgency.urgent));
  }

  /// T230: 길 안내(nav)·장애물 등 긴급도 진동 한 번. 기록은 `vib`(kind 그대로).
  Future<void> vibrateUrgency(Urgency u, String kind) =>
      _surfaceVibrate(kind, urgencyPattern(u));

  /// T232: 다가오는 차량 안내. 차 = P0 danger + 긴급 진동, 오토바이·자전거 = P1 + 길고 짧은 진동(T255).
  /// danger인 까닭(AudioPolicy.decide): 이탈 경고(deviation)를 끊을 수 있으면서 이탈 경고에
  /// 되끊기지 않는 유일한 순위 — 바로 앞을 지나는 차는 차도 진입과 같은 외부 위험이다.
  /// requestedAt을 넘기지 않는다(P0 TTL 1초).
  Future<void> vehicleAlert(VehicleKind kind, int clock) async {
    final message = vehicleMessage(kind, clock, _language);
    final car = kind == VehicleKind.car;
    unawaited(_speak(message,
        priority: car ? FeedbackPriority.p0 : FeedbackPriority.p1,
        rank: P0Rank.danger));
    await vibrateUrgency(car ? Urgency.urgent : Urgency.bike, 'vehicle');
  }

  /// T233(사용자 결정 2026-12-12): 가까운 사람·낮은 장애물 — **진동만**(음성 없음), 경고(warn).
  /// 가장 낮은 순위: 이탈 방향 진동이 반복 중([directionTimer])이거나 다른 진동이 나가는
  /// 중([isVibrating])이면 끊지 않고 내지 않는다(false — 부른 쪽은 쿨다운을 걸지 않는다).
  bool obstacleAlert() {
    if (directionTimer.active || isVibrating.value) return false;
    unawaited(vibrateUrgency(Urgency.warn, 'obstacle'));
    return true;
  }

  /// 노면 안내 진동 한 번(T104·T153). [kind]는 road·line_on.
  Future<void> _surfaceVibrate(String kind, List<int> pattern) async {
    // T236 R4: 긴급 진동은 새 긴급 진동만 끊는다 — 그 밖의 진동은 긴급 패턴이 끝날 때까지 쉰다.
    final now = clock();
    if (listEquals(pattern, urgencyPattern(Urgency.urgent))) {
      noteUrgentVibration(now, pattern.fold<int>(0, (a, b) => a + b));
    } else if (skipForUrgent(kind, now)) {
      return;
    }
    // T153: 차도·선형 블록 위는 양쪽 모터. 폰을 함께 내지 않으면 끝.
    final out = _sendToVibModule(kind, pattern);
    if (out == 'ble' && !vibModuleWithPhone) {
      EventLog.instance.log('vib', moduleVibrationLogData(kind, pattern));
      final total = pattern.fold<int>(0, (a, b) => a + b);
      activateVibrationIndicator(total > 0 ? total : _vibrationDurationMs);
      return;
    }
    final phoneOut = out == 'ble' ? 'both' : out;
    if (await Vibration.hasVibrator()) {
      final supportsPattern = await Vibration.hasCustomVibrationsSupport();
      if (supportsPattern) {
        Vibration.vibrate(pattern: pattern);
      } else {
        Vibration.vibrate(duration: _vibrationDurationMs);
      }
      EventLog.instance.log(
          'vib',
          vibrationLogData(kind, pattern,
              hasVibrator: true,
              supportsPattern: supportsPattern,
              fallbackMs: _vibrationDurationMs,
              out: phoneOut));
      final total = pattern.fold<int>(0, (a, b) => a + b);
      activateVibrationIndicator(total > 0 ? total : _vibrationDurationMs);
    } else {
      EventLog.instance.log(
          'vib',
          vibrationLogData(kind, pattern,
              hasVibrator: false,
              supportsPattern: false,
              fallbackMs: _vibrationDurationMs,
              out: phoneOut));
    }
  }

  /// T105: 주의 구역 안내(`CautionGuide` 이벤트)를 말한다. 등급·진동은
  /// `docs/AudioPolicy.md` 주의 구역 표(사용자 확정 2026-10-01): 둘 다 P2, 진동 없음.
  /// P2라 무음 예산·최소 간격을 따르고, 걸리면 버린다(대기하지 않음).
  Future<void> cautionAlert(List<CautionEvent> events) async {
    final message = cautionMessage(events, AppStrings.of(_language));
    if (message == null) return;
    unawaited(_speak(message, priority: FeedbackPriority.p2));
  }

  /// T105 C8(사용자 확정 2026-10-12): 같은 판정에서 둘 다 나면 **둘 다 차례로** —
  /// 한 문장으로 이어 말한다(따로 요청하면 P2 동급이라 뒤 것이 앞 것을 끊는다).
  /// 순서는 판정표 번호 순(C1 맨홀·그레이팅 -> C2 가로수 구역).
  @visibleForTesting
  static String? cautionMessage(List<CautionEvent> events, AppStrings strings) {
    final parts = [
      if (events.contains(CautionEvent.manholeGrating)) strings.cautionManholeMessage,
      if (events.contains(CautionEvent.treeZone)) strings.cautionTreeMessage,
    ];
    return parts.isEmpty ? null : parts.join('. ');
  }

  /// T198: 주변 횡단보도 정보를 돌려주는 함수(보행 정보가 켜졌을 때만 설정됨).
  String? Function()? approachInfo;

  /// T239: 상태가 횡단보도 위에서 벗어난 순간 한 번 부른다(hold가 풀린 때 포함).
  void Function()? onLeftCrosswalk;

  /// T261: 카메라가 횡단보도를 바로 앞에서 보기 시작한 순간 한 번 부른다.
  void Function()? onApproach;
  String? _lastWalkInfo;

  /// T198: 지금 횡단보도 위인가(마지막 판정이 front·left·right). 경로 턴 안내는
  /// 이때 보류한다.
  bool get onCrosswalk =>
      _lastRawClass == 'front' ||
      _lastRawClass == 'left' ||
      _lastRawClass == 'right';

  /// T257: 마지막 판정이 '다 건넘'인가. [onLeftCrosswalk]에서 '건넘 없이 풀림'과 가른다.
  bool get justCrossed => _lastRawClass == 'crossed';

  /// T261: 마지막 판정이 '앞에 횡단보도'인가(연석에 닿음).
  bool get atKerb => _lastRawClass == 'approach';

  /// T277: 앞 칸 횡단보도 비율이 이만큼은 돼야 '바로 앞'으로 본다. 12/27 실제 횡단 12번은
  /// 진입 1~6초 전 최대가 0.29 이상, 6m 벗어나 말한 게임 recr1은 0.04였다.
  static const double kFrontCrosswalk = 0.15;
  static const Duration kFrontCrosswalkHold = Duration(seconds: 3);
  DateTime? _floorAt;
  DateTime? _frontCrosswalkAt;

  /// T278: 횡단보도가 옆 칸에만 보이는 쪽(-1 왼쪽, 1 오른쪽). 같은 값이 두 번 이어져야 바뀐다
  /// (recr3에서 옆 9장 사이에 앞 1장이 끼어 틀린 말이 나왔다).
  int _side = 0;
  int _lastSide = 0;

  /// 노면 추론 한 번의 앞 칸(아래 절반 가운데) 횡단보도 비율. T278: 옆 칸이 두 배 넘게
  /// 많으면 바로 앞이 아니라 옆이다(게임 12/31 recr3: 왼 0.95, 앞 0.19에서 말해 틀림).
  void noteFrontCrosswalk(double share, DateTime now,
      {double left = 0, double right = 0}) {
    _floorAt = now;
    final most = left > right ? left : right;
    if (share >= kFrontCrosswalk && share >= most / 2) _frontCrosswalkAt = now;
    final side = most >= 0.5 && share < most / 2 ? (left > right ? -1 : 1) : 0;
    if (side == _lastSide) _side = side;
    _lastSide = side;
  }

  /// T278: 횡단보도가 옆에만 보이는가. -1 왼쪽, 1 오른쪽, 0 아님·모름.
  int crosswalkSide(DateTime now) {
    final t = _floorAt;
    return t != null && now.difference(t) <= kFrontCrosswalkHold ? _side : 0;
  }

  /// T282: 화면 전체로 본 먼 옆 횡단보도. 앞 칸에는 없고 화면의 3% 이상이 한쪽에 몰린 것이
  /// 세 번 이어져야 한다. 실제 사진(12/11·12/26, 멈춘 동안) 10번 중 9 맞음·1 애매.
  int _farSide = 0, _farLast = 0, _farRun = 0;
  void noteFarCrosswalk(double all, double x, double front) {
    final side = all >= 0.03 && front < kFrontCrosswalk
        ? (x < 0.35 ? -1 : (x > 0.65 ? 1 : 0))
        : 0;
    _farRun = side == _farLast ? _farRun + 1 : 1;
    _farLast = side;
    if (side == 0) {
      _farSide = 0;
    } else if (_farRun >= 3) {
      _farSide = side;
    }
  }

  /// T282: [noteFarCrosswalk]가 정한 쪽. -1 왼쪽, 1 오른쪽, 0 아님·모름.
  int farCrosswalkSide(DateTime now) {
    final t = _floorAt;
    return t != null && now.difference(t) <= kFrontCrosswalkHold ? _farSide : 0;
  }

  /// 횡단보도가 바로 앞에 보였는가. 노면 안내가 꺼져 있으면 모르므로 종전처럼 true.
  bool crosswalkInFront(DateTime now) {
    bool recent(DateTime? t) =>
        t != null && now.difference(t) <= kFrontCrosswalkHold;
    return !recent(_floorAt) ||
        recent(_frontCrosswalkAt) && crosswalkSide(now) == 0;
  }

  /// T198: 경로 안내("N미터 앞 횡단보도", "목적지 근처") — 1회성 사실이라 P1.
  /// T207 ①: [userRequested]면 사용자가 요청한 낭독(검색 목록)이라 무음 예산 밖이다.
  /// T231: [supersedes]면 재생 중·대기 중인 P1(검색 목록 낭독 등)을 끊고 대신한다
  /// (§6 Q3과 같은 길). 목적지 화면에서 고른 곳·다음 항목이 낭독 뒤로 밀리지 않게.
  Future<void> announceRoute(String message,
      {bool userRequested = false, bool supersedes = false}) async {
    if (userRequested) _userRequestedMessage = message;
    // T236(Astra 판정 R3): 재생 중·대기 중인 진입·건넘 안내는 목적지 낭독이 끊거나 밀어내지
    // 않는다. P0는 원래 P1이 끊지 못한다(AudioPolicy.decide).
    final phase = AppStrings.of(_language);
    bool isPhase(String? m) =>
        m == phase.enteredCrosswalkMessage || m == phase.crossedCrosswalkMessage;
    final protectedPhase =
        isPhase(audioPolicy.activeMessage) || isPhase(audioPolicy.pendingMessage);
    // T237(사용자 승인 2026-12-22): 건넌 직후 꺾기 안내가 오면 대기 슬롯 한 칸을
    // '건넜습니다'가 차지해 slot_full로 버려졌다(시뮬 M1 12/22, "9시 방향으로 도세요"
    // 한 번도 안 나옴). 대기 중인 '건넜습니다'와 합쳐 한 문장으로 말한다.
    final crossed = phase.crossedCrosswalkMessage;
    final merge = !userRequested && audioPolicy.pendingMessage == crossed;
    if (merge) {
      audioPolicy.clearPending();
      EventLog.instance.log('say.cancel', {'text': crossed, 'why': 'merged'});
    }
    await _speak(merge ? '$crossed $message' : message,
        priority: FeedbackPriority.p1,
        userRequested: userRequested,
        supersedes: supersedes && !protectedPhase);
  }

  /// T241(사용자 승인 2026-12-23): 지금 꺾을 방향 안내. 무음 예산으로 버리지 않고, 대기
  /// 슬롯 대신 여기서 차례를 기다린다(슬롯의 '건넜습니다' 등이 먼저). 말하기 직전에
  /// [text]로 지금 말할 문장을 다시 받고(null이면 버림), 끝까지 말하지 못하면 한 번 더
  /// 말한다. [done]은 끝났을 때 한 번 — again이면 말하지 못해 나중에 다시 정해야 한다.
  /// [asked]는 처음 요청한 문장(기록용). 새 안내가 오면 기다리던 안내를 대신한다.
  /// T257: [skipGap]이면 직전 발화 뒤 최소 간격을 기다리지 않는다("다 건넜어요."에 바로
  /// 이어지는 다음 길). T266: [retries]는 끝까지 말하지 못했을 때 다시 말할 횟수.
  /// T281: [mustSay]가 false면 무음 예산을 지킨다(평소 예고).
  void announceTurn(String asked, String? Function() text,
      void Function({required bool again}) done,
      {bool skipGap = false, int retries = 1, bool mustSay = true}) {
    _turn?.done(again: false);
    _turn = _TurnCue(asked, text, done, skipGap, retries, mustSay);
    _pumpTurn();
    if (_turn != null) {
      EventLog.instance.log('say', {
        'text': asked,
        'p': FeedbackPriority.p1.index,
        'act': SpeechAction.queue.name,
        'why': 'turn_wait',
      });
    }
  }

  static const _turnPoll = Duration(milliseconds: 250);
  _TurnCue? _turn;
  Timer? _turnTimer;

  void _pumpTurn() {
    _turnTimer?.cancel();
    _turnTimer = null;
    final cue = _turn;
    if (cue == null) return;
    final active = audioPolicy.activePriority;
    final gapEnd = audioPolicy.nextAllowedAt;
    if (active == FeedbackPriority.p0 ||
        active == FeedbackPriority.p1 ||
        _signal != null || // T261: 신호 색 먼저
        audioPolicy.pendingPriority != null ||
        (!cue.skipGap &&
            active == null &&
            gapEnd != null &&
            DateTime.now().isBefore(gapEnd))) {
      _turnTimer = Timer(_turnPoll, _pumpTurn);
      return;
    }
    _turn = null;
    final text = cue.text();
    if (text == null) {
      EventLog.instance
          .log('say.cancel', {'text': cue.asked, 'why': 'turn_stale'});
      return;
    }
    if (text != cue.asked) {
      // 기다리는 사이 숫자가 바뀌면 앞 문장이 촉각 악보의 대기 줄에 남았다(게임 12/30 recd2).
      EventLog.instance
          .log('say.cancel', {'text': cue.asked, 'why': 'turn_retext'});
    }
    _cueText = text;
    unawaited(_speak(text,
        priority: FeedbackPriority.p1,
        mustSay: cue.mustSay,
        afterP0: cue.skipGap, onEnd: (result) {
      if (result != 'done' && cue.retries > 0 && _turn == null) {
        cue.retries--;
        _turn = cue;
        _pumpTurn();
      } else {
        cue.done(again: false);
      }
    }));
  }

  void _dropTurn() {
    _turnTimer?.cancel();
    _turnTimer = null;
    _turn?.done(again: true);
    _turn = null;
  }

  /// T256: 바닥 신호등 색 안내(P1). [announceTurn]처럼 대기 슬롯을 쓰지 않고 여기서 차례를
  /// 기다렸다가, 말하기 직전에 [text]로 지금 색의 문장을 다시 받는다(null이면 버리고
  /// [dropped]를 부른다). 새 색이 오면 기다리던 색을 대신한다. 무음 예산으로 버리지 않는다.
  ///
  /// 초록을 말한 뒤의 [red]는 바로잡는 말이라 최소 간격·대기 슬롯을 기다리지 않고, 초록을
  /// 말하는 중이면 끊는다. 차량·이탈(P0)과 다른 P1은 끊지 않는다.
  void announceSignal(
      {required bool red,
      required String? Function() text,
      required void Function() dropped}) {
    final cue = _SignalCue(red, text, dropped);
    _signal = _lastSignal = cue;
    _pumpSignal();
    if (_signal != null) {
      EventLog.instance.log('say', {
        'text': _signalLabel(cue),
        'p': FeedbackPriority.p1.index,
        'act': SpeechAction.queue.name,
        'why': 'sig_wait',
      });
    }
  }

  _SignalCue? _signal; // 차례를 기다리는 색
  _SignalCue? _lastSignal; // 마지막으로 요청된 색 — 끊긴 옛 색을 다시 말하지 않게
  String? _greenSaid; // 마지막으로 말한 색이 초록이면 그 문장
  Timer? _signalTimer;

  String _signalLabel(_SignalCue cue) {
    final s = AppStrings.of(_language);
    return cue.red ? s.floorSignalRedMessage : s.floorSignalGreenMessage;
  }

  /// T261(사용자 승인 2026-12-28): 신호 색보다 늦게 말해도 되는 대기 안내. 게임에서 초록불이
  /// 이 둘 뒤로 4.9~8.2초 밀려, 남은 초록이 짧을 때 출발했다. 재생 중인 말은 끊지 않는다.
  bool _yieldsToSignal(String? message) =>
      message == AppStrings.of(_language).approachAheadMessage ||
      message == headingOkMessage(_language);

  void _pumpSignal() {
    _signalTimer?.cancel();
    _signalTimer = null;
    final cue = _signal;
    if (cue == null) return;
    final active = audioPolicy.activePriority;
    final fix = cue.red && _greenSaid != null;
    final cutGreen = fix &&
        active == FeedbackPriority.p1 &&
        audioPolicy.activeMessage == _greenSaid;
    final gapEnd = audioPolicy.nextAllowedAt;
    if (!cutGreen &&
        (active == FeedbackPriority.p0 ||
            active == FeedbackPriority.p1 ||
            (!fix &&
                ((audioPolicy.pendingPriority != null &&
                        !_yieldsToSignal(audioPolicy.pendingMessage)) ||
                    (active == null &&
                        gapEnd != null &&
                        DateTime.now().isBefore(gapEnd)))))) {
      _signalTimer = Timer(_turnPoll, _pumpSignal);
      return;
    }
    _signal = null;
    final text = cue.text();
    if (text == null) {
      EventLog.instance
          .log('say.cancel', {'text': _signalLabel(cue), 'why': 'sig_stale'});
      cue.dropped();
      return;
    }
    _greenSaid = cue.red ? null : text;
    unawaited(_speak(text,
        priority: FeedbackPriority.p1,
        mustSay: true,
        supersedes: cutGreen,
        afterP0: fix, onEnd: (result) {
      // 경고에 끊겼거나 재생하지 못했으면 한 번 더(색은 그때 다시 확인).
      if (result != 'done' && !cue.retried && identical(_lastSignal, cue)) {
        cue.retried = true;
        _signal = cue;
        _pumpSignal();
      }
    }));
  }

  /// T256: 기다리던 색 안내를 버린다(횡단 시작·설정 끔·설정 화면).
  void cancelSignal(String why) {
    _signalTimer?.cancel();
    _signalTimer = null;
    final cue = _signal;
    _signal = _lastSignal = null;
    _greenSaid = null;
    if (cue != null) {
      EventLog.instance
          .log('say.cancel', {'text': _signalLabel(cue), 'why': why});
    }
  }

  /// T231: 말로 검색 — 듣기 전에 재생 중인 음성을 멈춰 마이크가 앱 목소리를 듣지 않게.
  Future<void> stopSpeech() async {
    try {
      await _tts.stop();
    } catch (e) {
      debugPrint('FeedbackService.stopSpeech: stop error: $e');
    }
  }

  String? _userRequestedMessage;

  // 앱 초기화 실패 시 사용자에게 오류 상황을 음성으로 안내
  Future<void> announceError(String message) async {
    await _speak(message, priority: FeedbackPriority.p3);
  }

  // T40: general-purpose TTS read-aloud, used by OnboardingScreen to speak
  // the posture guidance + legal disclaimer on entry. Reuses the same
  // _speak() plumbing as alert()/announceError() (stop-before-speak,
  // generation guard, 10s timeout), so it participates in the same
  // isSpeaking state and race protections without duplicating that logic.
  Future<void> speak(String message) async {
    await _speak(message, priority: FeedbackPriority.p3);
  }

  Future<void> dispose() async {
    directionTimer.stop();
    _vibModule?.onLinkAnnounce = null;
    _vibModule?.onNotFoundAnnounce = null;
    _dropTurn();
    cancelSignal('dispose');
    await _tts.stop();
    _vibrationTimer?.cancel();
    _drainTimer?.cancel();
    _dotBlockTimer?.cancel();
    _insertHoldTimer?.cancel();
    _clearHeldRoad();
    if (_chimeDeferredAt != null) _clearDeferredChime();
    isSpeaking.value = false;
    isVibrating.value = false;
    isSpeaking.dispose();
    isVibrating.dispose();
  }
}

/// T241: 말할 차례를 기다리는 꺾기 안내 하나([FeedbackService.announceTurn]).
class _TurnCue {
  final String asked;
  final String? Function() text;
  final void Function({required bool again}) done;
  int retries;
  final bool skipGap;
  final bool mustSay;
  _TurnCue(this.asked, this.text, this.done, this.skipGap, this.retries,
      this.mustSay);
}

/// T256: 말할 차례를 기다리는 바닥 신호등 색 하나([FeedbackService.announceSignal]).
class _SignalCue {
  final bool red;
  final String? Function() text;
  final void Function() dropped;
  bool retried = false;
  _SignalCue(this.red, this.text, this.dropped);
}
