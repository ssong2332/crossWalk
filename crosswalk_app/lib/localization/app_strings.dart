import 'package:flutter/widgets.dart';

/// The exactly-two supported languages for this app (decided by the user,
/// see docs/Tasks.md T4/T34). No other language is in scope.
enum AppLanguage { ko, en }

/// Resolves a detected system [Locale] to one of the two supported
/// [AppLanguage]s. Falls back to Korean when [locale] is null, has an
/// unsupported/unrecognized language code, or detection otherwise fails —
/// preserving this app's pre-localization behavior (Korean-only) as the
/// default so existing users see no change unless their device is set to
/// English.
///
/// Public (not test-only) because production code (`CameraScreen`) calls
/// this directly to pick the active language at startup; it is also
/// exercised by dedicated unit tests.
AppLanguage resolveAppLanguage(Locale? locale) {
  if (locale != null && locale.languageCode.toLowerCase() == 'en') {
    return AppLanguage.en;
  }
  return AppLanguage.ko;
}

/// BCP-47 locale code to pass to `flutter_tts`'s `setLanguage()` for a given
/// [AppLanguage]. `flutter_tts` forwards this directly to the platform's
/// native TTS engine (Android `TextToSpeech`/iOS `AVSpeechSynthesizer`),
/// both of which support `en-US` as a standard built-in voice, so no
/// additional platform configuration is required.
String ttsLocaleCode(AppLanguage language) {
  switch (language) {
    case AppLanguage.en:
      return 'en-US';
    case AppLanguage.ko:
      return 'ko-KR';
  }
}

/// All user-facing strings and TTS phrases, externalized per [AppLanguage].
///
/// This app is a single-screen `StatefulWidget`/`setState` app with no
/// state-management library and no onboarding/settings screens (see
/// CLAUDE.md Stack, docs/Tasks.md T34 scope note); a lightweight strings
/// class matches that scale better than the full
/// `flutter_localizations`/ARB-file pipeline, which would add dependencies
/// and generated-code infrastructure disproportionate to two fixed,
/// hand-written languages.
class AppStrings {
  final String initializing;
  final String loadingModel;
  final String connectingCamera;
  final String detecting;

  final String labelFront;
  final String labelLeft;
  final String labelRight;
  final String labelNone;
  // T51: 5-class 체계에서 신설된 `approach`(인도 위인데 앞에 진입할 횡단보도가
  // 보이는 상태)의 화면 표시용 라벨.
  final String labelApproach;
  // T103: 6-class의 `crossed`(다 건넘, 연석·점자블록 앞) 화면 라벨.
  final String labelCrossed;
  // T103: 줄무늬 없는 구간에서 "횡단 중"을 유지할 때(CrossingHold)의 화면 라벨.
  final String labelCrossingHold;

  // T63: 심한 이탈 전용 화면 라벨. 색만으로 강도를 구분하지 않기 위한
  // 텍스트 겹침(redundancy) — 색각이상 사용자에게도 강도가 전달되도록.
  final String labelLeftSevere;
  final String labelRightSevere;

  // T102: 횡단보도 좌우 끝(위치 모델 |p|>=1.0)일 때의 화면 라벨. 끝 규칙은
  // 몸이 틀어진 것이 아니라 **서 있는 위치**를 알리는 것이므로 "틀어짐" 대신
  // 위치를 말한다(사용자 확정 2026-09-27).
  final String labelLeftEdge;
  final String labelRightEdge;

  // T143(사용자 승인 2026-10-27): 끝에서 이미 중앙 쪽으로 틀어 "그대로"인 상태의
  // 화면 제목. 일반 직진과 구분한다(진동도 보통 단계 박자로 낸다).
  // T158: '· 그대로'를 뺐다(음성 문구와 같은 이유).
  final String labelLeftEdgeTurned;
  final String labelRightEdgeTurned;

  // Claude Design 1d/1f: 무판정은 6번째 상태다. 전체의 약 6%로 실제로 자주
  // 발생하며, 숨기면 "모르는 것을 아는 척"이 된다.
  final String labelNoCall;
  final String noCallBody;

  // Claude Design 1f: 화면 진입 시 1회 낭독. 이 앱이 무엇이고 안내가 어느
  // 채널로 나가는지를 먼저 알린다.
  final String cameraEntryAnnouncement;

  final String cameraPermissionRequiredLabel;
  final String cameraPermissionRequiredSettingsLabel;
  final String cameraPermissionRequiredAnnouncement;
  final String cameraPermissionPermanentlyDeniedAnnouncement;
  final String cameraNotFoundLabel;
  final String cameraNotFoundAnnouncement;
  final String modelCorruptedLabel;
  final String modelCorruptedAnnouncement;
  final String detectionErrorLabel;
  final String detectionErrorAnnouncement;

  final String retryButton;
  final String openSettingsButton;
  final String confidenceLabel;

  // T63: 이탈 정도(모델 확신도를 근사치로 쓴다 — 실제 기하학적 이탈량이
  // 아니다. docs/Tasks.md T63 참조)에 따라 두 단계로 나눈 음성 문구.
  // 약한 이탈은 즉시성을 빼고, 심한 이탈은 "즉시"를 붙여 지시 강도를 높인다.
  final String leftDeviationMessageMild;
  final String leftDeviationMessageSevere;
  final String rightDeviationMessageMild;
  final String rightDeviationMessageSevere;

  // 처음부터 똑바로 가고 있을 때는 말하지 않는다 — 이탈에서 회복했을 때만
  // 1회 발화한다 (FeedbackService.decideRecoveryMessage).
  final String recoveredMessage;

  // T102: 끝 전용 음성(사용자 확정 B안). 행동을 먼저 말하고 반대 방향 단어는
  // 쓰지 않는다 — 차도 위에서 첫 단어가 벗어난 쪽 시각이면 반대로 반응할 수 있다.
  // T214(2026-12-01): 방향은 정면 12시 기준 시계 숫자로, 가야 할 쪽 시각만 말한다.
  final String leftEdgeMessage;
  final String rightEdgeMessage;

  // T124(사용자 확정 2026-10-21): 앞 이탈 경고가 아직 재생 중일 때 같은 방향 단계가
  // 오르면(빠른 상승) 이 짧은 문장을 쓴다. 전에는 "오른쪽으로 가…"가 끊기고
  // 같은 첫머리로 다시 시작해 반복처럼 들렸다. 방향을 맨 앞에 둔다.
  final String leftEdgeRapidMessage;
  final String rightEdgeRapidMessage;
  final String leftSevereRapidMessage;
  final String rightSevereRapidMessage;
  // T102: 끝인데 이미 중앙 쪽으로 틀어 직진 판정(T100 a안)일 때 1회 확인.
  // "직진하세요"(recoveredMessage)는 줄무늬에 다시 나란히 서라는 뜻으로
  // 들려 끝에 머물게 할 수 있어 쓰지 않는다.
  // T158(사용자 결정 A안, 2026-10-29): '그대로 가세요'는 끝에 머무는 것을 승인하는
  // 것처럼 들려, 서 있는 쪽 끝만 알린다. 끝 직진(|p| < 1.5)도 같은 front + 끝이다.
  final String leftEdgeTurnedMessage;
  final String rightEdgeTurnedMessage;

  // T104: 노면 안내 음성(`docs/SurfaceGuidance.md`, 사용자 확정 2026-09-30).
  // 선형 방향은 위치를 말한다("점자블록 오른쪽") — "오른쪽으로"는 횡단보도
  // 이탈 경고와 같은 말이라 헷갈린다(Q2).
  final String surfaceRoadMessage;
  final String surfaceDotBlockMessage;
  final String surfaceLinearRightMessage;
  final String surfaceLinearLeftMessage;
  final String surfaceLinearLostMessage;
  // T105: 주의 구역 안내(docs/CautionGuidance.md Q1·Q2).
  final String cautionManholeMessage;
  final String cautionTreeMessage;

  // 상태 전이 안내 — 반복 경고가 아니라 "구간이 바뀌었다"는 1회성 사실.
  final String enteredCrosswalkMessage;
  /// T236 R9(시험): 진입+보통 이탈 결합 문장의 앞부분 — "진입. 2시 방향으로 가세요."
  final String enteredDirectionPrefix;
  String enteredWithDirection(String direction) =>
      '$enteredDirectionPrefix $direction';
  final String crossedCrosswalkMessage;
  /// T93: none -> approach 전이 때 1회 안내.
  final String approachAheadMessage;

  // T38: accessibility labels for the voice/vibration status pills and the
  // settings-entry gear button added to CameraScreen's top-right corner.
  // Reviewer fix: these are neutral ("voice guidance" / "vibration
  // feedback"), not state-specific text, because the actual on/off state is
  // read from statusActiveValue/statusInactiveValue via Semantics' `value`
  // — a screen reader announces "<label>, <value>", e.g. "음성 안내, 켜짐".
  // Previously the label itself said "음성 재생 중" ("voice playing") even
  // while idle, so a screen reader could not distinguish active from idle.
  final String voiceIndicatorLabel;
  final String vibrationIndicatorLabel;
  final String settingsButtonLabel;

  final String statusActiveValue;
  final String statusInactiveValue;

  // T39: SettingsScreen — language selection + TTS-rate/vibration-strength
  // sliders + disabled "screen reader optimization" placeholder (T3
  // accessibility standard is still undecided, see docs/Tasks.md ⛔Open Q
  // #5, so this toggle is a disabled placeholder only).
  final String settingsTitle;
  final String settingsLanguageSectionHeader;
  final String settingsLanguageKorean;
  final String settingsLanguageEnglish;
  final String settingsVoiceVibrationSectionHeader;
  final String settingsTtsRateLabel;
  final String settingsVibrationStrengthLabel;
  final String settingsAccessibilitySectionHeader;
  final String settingsScreenReaderOptimizationLabel;
  final String settingsScreenReaderOptimizationNote;

  // T37: manual, off-by-default flashlight/torch toggle — the one code-level
  // low-light aid judged safe to ship for v1 (see docs/Tasks.md T37 and
  // docs/Tasks.md T37). Deliberately NOT automatic/always-on: the
  // user must opt in each session, so there is no unexpected battery drain
  // and no silent, unvalidated change to the camera frames the model sees
  // in normal (non-torch) use.
  final String settingsLowLightSectionHeader;
  final String settingsTorchLabel;
  final String settingsTorchNote;

  // T63: 카메라 프리뷰 렌더링 여부. 끄면(기본값) 화살표만 그리는 계기판
  // (T61 시안)만 표시하고, 켜면 프리뷰가 배경에 함께 보인다. 프리뷰를 켜면
  // 배경이 매 프레임 바뀌어 전경 텍스트의 대비를 수학적으로 보장할 수
  // 없으므로(camera_screen.dart의 스크림 계산 참조), 배터리 절약과 대비
  // 보장 두 이유 모두로 기본값은 끔이다.
  final String settingsBatterySectionHeader;
  final String settingsPowerSaveLabel;
  final String settingsPowerSaveNote;
  // T232: 다가오는 차량 알림 켜기/끄기(기본 켜짐).
  final String settingsVehicleAlertLabel;
  final String settingsVehicleAlertNote;
  final String settingsObstacleAlertLabel;
  final String settingsObstacleAlertNote;
  // T104: 실험 기능 — 노면 안내 켜기/끄기(기본 꺼짐).
  final String settingsExperimentalSectionHeader;
  final String settingsSurfaceGuidanceLabel;
  final String settingsSurfaceGuidanceNote;
  final String settingsCautionGuidanceLabel;
  final String settingsCautionGuidanceNote;
  // T246: 카메라 노면 위 길 표시(실험, 기본 꺼짐).
  final String settingsGroundPathLabel;
  final String settingsGroundPathNote;
  /// T256: 바닥 신호등 색 안내 스위치와 말하는 문장(보이는 색만 — 허가 표현 금지).
  final String settingsFloorSignalLabel;
  final String settingsFloorSignalNote;
  final String floorSignalRedMessage;
  final String floorSignalGreenMessage;
  final String floorSignalChangedGreenMessage;
  // T125: 노면 횡단보도 확인(개발, 기본 꺼짐).
  final String settingsCrosswalkGateLabel;
  final String settingsCrosswalkGateNote;
  // T106: 개발용 기록 — 켜기/끄기(기본 켬)와 기록 보내기.
  final String settingsDevLogSectionHeader;
  final String settingsDevLogLabel;
  final String settingsDevLogNote;
  final String settingsDevLogShare;
  final String settingsDevLogShareEmpty;
  final String settingsDevLogShareFailed;
  // T129: 촉각 악보(디버그 상자 자리에 음성·대기·만료·진동을 시간축으로 그림).
  final String settingsScoreLabel;
  final String settingsScoreNote;
  // B안 ①: 데이터 수집용 개발 설정(초광각 0.6배·장착 방향·프레임 저장).
  final String settingsDevCaptureSectionHeader;
  final String settingsUltraWideLabel;
  final String settingsUltraWideNote;
  final String settingsMountLabel;
  final String settingsMountPortrait;
  final String settingsMountTopLeft;
  final String settingsMountTopRight;
  final String settingsMountNote;
  final String settingsFrameSaveLabel;
  final String settingsFrameSaveNote;
  final String settingsFrameShare;
  final String settingsFrameShareEmpty;
  final String settingsFrameShareFailed;
  // T153: BLE 좌우 진동 모듈(개발 설정).
  final String settingsVibModuleSectionHeader;
  final String settingsVibModuleLabel;
  final String settingsVibModuleNote;
  final String settingsVibModuleWithPhoneLabel;
  final String settingsVibModuleWithPhoneNote;
  final String settingsVibModuleStrengthLabel;
  final String settingsVibModuleStrengthLow;
  final String settingsVibModuleStrengthMid;
  final String settingsVibModuleStrengthHigh;
  final String settingsVibModuleTestLeft;
  final String settingsVibModuleTestRight;
  final String settingsVibModuleTestBoth;
  final String vibModuleStateOff;
  final String vibModuleStateSearching;
  final String vibModuleStateConnected;
  final String vibModuleStateLost;
  final String vibModuleStateDenied;
  final String vibModuleConnectedMessage;
  final String vibModuleLostMessage;
  final String vibModuleNotFoundMessage;
  // T135: 골라 보내기 화면(기록 파일·프레임 묶음).
  final String sharePickLogTitle;
  final String sharePickFramesTitle;
  final String sharePickSend;
  final String sharePickSent;
  final String sharePickCurrent;
  final String sharePickBuild;
  final String sharePickFrameUnit;
  // T182: 고른 프레임 합이 framePartSize(500)장을 넘을 때 보내기 위 안내.
  final String sharePickTooMany;

  // T40: OnboardingScreen — integrates T19 (posture guidance; T217 2026-12-01:
  // chest mount -> handheld, per the 12/01 user interview and user decision)
  // + T36 (first-launch legal safety disclaimer) into one first-run
  // screen. The disclaimer copy is a design draft, not legally reviewed —
  // see the "디자인 초안 문구 — 법률 검토 필요" comment on the Korean value
  // below (and its English translation), per docs/Tasks.md T40 acceptance
  // criterion (3).
  final String onboardingEyebrow;
  final String onboardingTitle;
  final String onboardingPostureHeading;
  final String onboardingPostureBody;
  final String onboardingPosturePlaceholder;
  final String onboardingDisclaimerHeading;
  final String onboardingDisclaimerDraftBadge;
  final String onboardingDisclaimerBody;
  final String onboardingTtsNotice;
  final String onboardingConfirmButton;

  // Claude Design import (claude.ai/design project 453fb831…, "Crosswalk
  // App"/PhoneScreen.dc.html): secondary description line shown under the
  // main state label on the camera HUD, and the HUD's fixed disclaimer
  // reminding the viewer the direction cue is symbolic, not a drawn
  // boundary — extends T41's honesty constraint into on-screen copy, not
  // just code comments/naming.
  final Map<String, String> cameraStateDescriptions;
  final String cameraGuidanceDisclaimer;

  // Warning banners for low ambient light / mount-angle drift. UI ONLY —
  // deliberately not wired to any sensor trigger yet. T37 already
  // investigated automatic low-light detection and rejected it for lack of
  // a reliable ambient-light-sensing API; a tilt/angle sensor was never
  // investigated at all. Shipping a banner with a fabricated trigger
  // condition would violate this project's "no guesses stated as facts"
  // rule, so these strings exist for the widget/visual language only,
  // pending a real decision on how (or whether) to detect either
  // condition.
  final String warnLowLightTitle;
  final String warnLowLightBody;
  final String warnTiltTitle;
  final String warnTiltBody;

  final String settingsTtsRateSlowLabel;
  final String settingsTtsRateFastLabel;
  final String settingsVibrationWeakLabel;
  final String settingsVibrationStrongLabel;

  // T45: prefix for the build identifier (short commit SHA) shown at the
  // bottom of SettingsScreen. Deliberately read aloud by screen readers
  // rather than hidden — this app's primary users are blind, and being able
  // to say which build is installed is what makes support possible.
  final String settingsBuildLabel;
  // T251: AI-Hub 이용 조건 — 이 자료로 배운 모델을 쓰면 출처를 밝힌다.
  final String settingsDataCredit;

  const AppStrings._({
    required this.initializing,
    required this.loadingModel,
    required this.connectingCamera,
    required this.detecting,
    required this.labelFront,
    required this.labelLeft,
    required this.labelRight,
    required this.labelNone,
    required this.labelApproach,
    required this.labelCrossed,
    required this.labelCrossingHold,
    required this.labelLeftSevere,
    required this.labelRightSevere,
    required this.labelLeftEdge,
    required this.labelRightEdge,
    required this.labelLeftEdgeTurned,
    required this.labelRightEdgeTurned,
    required this.labelNoCall,
    required this.noCallBody,
    required this.cameraEntryAnnouncement,
    required this.cameraPermissionRequiredLabel,
    required this.cameraPermissionRequiredSettingsLabel,
    required this.cameraPermissionRequiredAnnouncement,
    required this.cameraPermissionPermanentlyDeniedAnnouncement,
    required this.cameraNotFoundLabel,
    required this.cameraNotFoundAnnouncement,
    required this.modelCorruptedLabel,
    required this.modelCorruptedAnnouncement,
    required this.detectionErrorLabel,
    required this.detectionErrorAnnouncement,
    required this.retryButton,
    required this.openSettingsButton,
    required this.confidenceLabel,
    required this.leftDeviationMessageMild,
    required this.leftDeviationMessageSevere,
    required this.rightDeviationMessageMild,
    required this.rightDeviationMessageSevere,
    required this.recoveredMessage,
    required this.leftEdgeMessage,
    required this.rightEdgeMessage,
    required this.leftEdgeRapidMessage,
    required this.rightEdgeRapidMessage,
    required this.leftSevereRapidMessage,
    required this.rightSevereRapidMessage,
    required this.leftEdgeTurnedMessage,
    required this.rightEdgeTurnedMessage,
    required this.surfaceRoadMessage,
    required this.surfaceDotBlockMessage,
    required this.surfaceLinearRightMessage,
    required this.surfaceLinearLeftMessage,
    required this.surfaceLinearLostMessage,
    required this.cautionManholeMessage,
    required this.cautionTreeMessage,
    required this.enteredCrosswalkMessage,
    required this.enteredDirectionPrefix,
    required this.crossedCrosswalkMessage,
    required this.approachAheadMessage,
    required this.voiceIndicatorLabel,
    required this.vibrationIndicatorLabel,
    required this.settingsButtonLabel,
    required this.statusActiveValue,
    required this.statusInactiveValue,
    required this.settingsTitle,
    required this.settingsLanguageSectionHeader,
    required this.settingsLanguageKorean,
    required this.settingsLanguageEnglish,
    required this.settingsVoiceVibrationSectionHeader,
    required this.settingsTtsRateLabel,
    required this.settingsVibrationStrengthLabel,
    required this.settingsAccessibilitySectionHeader,
    required this.settingsScreenReaderOptimizationLabel,
    required this.settingsScreenReaderOptimizationNote,
    required this.settingsLowLightSectionHeader,
    required this.settingsTorchLabel,
    required this.settingsTorchNote,
    required this.settingsBatterySectionHeader,
    required this.settingsPowerSaveLabel,
    required this.settingsPowerSaveNote,
    required this.settingsVehicleAlertLabel,
    required this.settingsVehicleAlertNote,
    required this.settingsObstacleAlertLabel,
    required this.settingsObstacleAlertNote,
    required this.settingsExperimentalSectionHeader,
    required this.settingsSurfaceGuidanceLabel,
    required this.settingsSurfaceGuidanceNote,
    required this.settingsCautionGuidanceLabel,
    required this.settingsCautionGuidanceNote,
    required this.settingsGroundPathLabel,
    required this.settingsGroundPathNote,
    required this.settingsFloorSignalLabel,
    required this.settingsFloorSignalNote,
    required this.floorSignalRedMessage,
    required this.floorSignalGreenMessage,
    required this.floorSignalChangedGreenMessage,
    required this.settingsCrosswalkGateLabel,
    required this.settingsCrosswalkGateNote,
    required this.settingsDevLogSectionHeader,
    required this.settingsDevLogLabel,
    required this.settingsDevLogNote,
    required this.settingsDevLogShare,
    required this.settingsDevLogShareEmpty,
    required this.settingsDevLogShareFailed,
    required this.settingsScoreLabel,
    required this.settingsScoreNote,
    required this.settingsDevCaptureSectionHeader,
    required this.settingsUltraWideLabel,
    required this.settingsUltraWideNote,
    required this.settingsMountLabel,
    required this.settingsMountPortrait,
    required this.settingsMountTopLeft,
    required this.settingsMountTopRight,
    required this.settingsMountNote,
    required this.settingsFrameSaveLabel,
    required this.settingsFrameSaveNote,
    required this.settingsFrameShare,
    required this.settingsFrameShareEmpty,
    required this.settingsFrameShareFailed,
    required this.settingsVibModuleSectionHeader,
    required this.settingsVibModuleLabel,
    required this.settingsVibModuleNote,
    required this.settingsVibModuleWithPhoneLabel,
    required this.settingsVibModuleWithPhoneNote,
    required this.settingsVibModuleStrengthLabel,
    required this.settingsVibModuleStrengthLow,
    required this.settingsVibModuleStrengthMid,
    required this.settingsVibModuleStrengthHigh,
    required this.settingsVibModuleTestLeft,
    required this.settingsVibModuleTestRight,
    required this.settingsVibModuleTestBoth,
    required this.vibModuleStateOff,
    required this.vibModuleStateSearching,
    required this.vibModuleStateConnected,
    required this.vibModuleStateLost,
    required this.vibModuleStateDenied,
    required this.vibModuleConnectedMessage,
    required this.vibModuleLostMessage,
    required this.vibModuleNotFoundMessage,
    required this.sharePickLogTitle,
    required this.sharePickFramesTitle,
    required this.sharePickSend,
    required this.sharePickSent,
    required this.sharePickCurrent,
    required this.sharePickBuild,
    required this.sharePickFrameUnit,
    required this.sharePickTooMany,
    required this.onboardingEyebrow,
    required this.onboardingTitle,
    required this.onboardingPostureHeading,
    required this.onboardingPostureBody,
    required this.onboardingPosturePlaceholder,
    required this.onboardingDisclaimerHeading,
    required this.onboardingDisclaimerDraftBadge,
    required this.onboardingDisclaimerBody,
    required this.onboardingTtsNotice,
    required this.onboardingConfirmButton,
    required this.cameraStateDescriptions,
    required this.cameraGuidanceDisclaimer,
    required this.warnLowLightTitle,
    required this.warnLowLightBody,
    required this.warnTiltTitle,
    required this.warnTiltBody,
    required this.settingsTtsRateSlowLabel,
    required this.settingsTtsRateFastLabel,
    required this.settingsVibrationWeakLabel,
    required this.settingsVibrationStrongLabel,
    required this.settingsBuildLabel,
    required this.settingsDataCredit,
  });

  static const AppStrings _ko = AppStrings._(
    initializing: '초기화 중...',
    loadingModel: '모델 로딩 중...',
    connectingCamera: '카메라 연결 중...',
    detecting: '감지 중...',
    labelFront: '직진',
    labelLeft: '왼쪽으로 틀어짐',
    labelRight: '오른쪽으로 틀어짐',
    labelNone: '횡단보도 없음',
    labelApproach: '앞에 횡단보도',
    labelCrossed: '다 건넘',
    labelCrossingHold: '횡단 중',
    labelLeftSevere: '왼쪽으로 크게 벗어남',
    labelRightSevere: '오른쪽으로 크게 벗어남',
    labelLeftEdge: '왼쪽 끝',
    labelRightEdge: '오른쪽 끝',
    labelLeftEdgeTurned: '왼쪽 끝',
    labelRightEdgeTurned: '오른쪽 끝',
    labelNoCall: '판정 없음',
    noCallBody: '확신이 낮습니다',
    cameraEntryAnnouncement: '횡단보도 안내. 보조 도구입니다. 안내는 음성과 진동으로 나갑니다.',
    cameraPermissionRequiredLabel: '카메라 권한 필요',
    cameraPermissionRequiredSettingsLabel: '카메라 권한 필요 (설정 이동)',
    cameraPermissionRequiredAnnouncement: '카메라 권한이 필요합니다. 설정에서 허용해주세요.',
    cameraPermissionPermanentlyDeniedAnnouncement:
        '카메라 권한이 영구적으로 거부되었습니다. 설정 화면에서 권한을 허용해주세요.',
    cameraNotFoundLabel: '카메라 없음',
    cameraNotFoundAnnouncement: '카메라를 찾을 수 없습니다.',
    modelCorruptedLabel: '오류: 모델 손상',
    modelCorruptedAnnouncement: '모델 파일이 손상되었습니다. 앱을 다시 설치해주세요.',
    detectionErrorLabel: '오류: 감지 불가',
    detectionErrorAnnouncement: '앱 오류로 감지를 시작할 수 없습니다. 앱을 다시 시작해주세요.',
    retryButton: '다시 시도',
    openSettingsButton: '설정 열기',
    confidenceLabel: '신뢰도',
    // T255(사용자 승인 2026-12-27): 'N시 쪽으로'는 몸을 돌리라는 말에만 쓴다. 위치는
    // 'N시 방향', 다가오는 것은 'N시 접근'. 빨간불에 출발하라는 말로 들리는 '직진'은 쓰지
    // 않는다. 가장자리의 빠른 상승 문장은 보통 문장과 달라야 한다(같으면 same_p0로 버려짐).
    leftDeviationMessageMild: '2시 쪽으로',
    leftDeviationMessageSevere: '즉시 3시 쪽으로',
    rightDeviationMessageMild: '10시 쪽으로',
    rightDeviationMessageSevere: '즉시 9시 쪽으로',
    recoveredMessage: '방향 맞아요',
    leftEdgeMessage: '3시 쪽으로, 가장자리',
    rightEdgeMessage: '9시 쪽으로, 가장자리',
    leftEdgeRapidMessage: '즉시 3시 쪽으로, 가장자리',
    rightEdgeRapidMessage: '즉시 9시 쪽으로, 가장자리',
    leftSevereRapidMessage: '즉시 3시 쪽으로',
    rightSevereRapidMessage: '즉시 9시 쪽으로',
    leftEdgeTurnedMessage: '위치는 왼쪽 끝',
    rightEdgeTurnedMessage: '위치는 오른쪽 끝',
    surfaceRoadMessage: '차도 주의',
    surfaceDotBlockMessage: '멈춤 블록',
    surfaceLinearRightMessage: '점자블록 오른쪽',
    surfaceLinearLeftMessage: '점자블록 왼쪽',
    surfaceLinearLostMessage: '점자블록 벗어남',
    cautionManholeMessage: '발밑 주의',
    cautionTreeMessage: '가로수 주의',
    // T134(사용자 승인 2026-10-25): 짧게 — 재생 약 2.1초 -> 약 1.4초(추정), 끼울 때
    // 뒤 이탈 경고 음성이 덜 늦도록. 종전 '횡단보도에 진입했습니다.'
    enteredCrosswalkMessage: '횡단보도 진입.',
    enteredDirectionPrefix: '진입.',
    crossedCrosswalkMessage: '다 건넜어요.',
    approachAheadMessage: '앞에 횡단보도',
    voiceIndicatorLabel: '음성 안내',
    vibrationIndicatorLabel: '진동 알림',
    settingsButtonLabel: '설정',
    statusActiveValue: '켜짐',
    statusInactiveValue: '꺼짐',
    settingsTitle: '설정',
    settingsLanguageSectionHeader: '언어',
    settingsLanguageKorean: '한국어',
    settingsLanguageEnglish: '영어',
    settingsVoiceVibrationSectionHeader: '음성 및 진동',
    settingsTtsRateLabel: 'TTS 속도',
    settingsVibrationStrengthLabel: '진동 세기',
    settingsAccessibilitySectionHeader: '접근성',
    settingsScreenReaderOptimizationLabel: '화면 읽기 프로그램 최적화',
    settingsScreenReaderOptimizationNote: '아직 결정되지 않았습니다 (추후 지원 예정)',
    settingsLowLightSectionHeader: '저조도 보조',
    settingsTorchLabel: '손전등 켜기',
    settingsTorchNote: '어두운 곳에서 인식을 돕습니다. 배터리 소모가 늘어날 수 있으며, '
        '기기에 따라 지원되지 않을 수 있습니다.',
    settingsBatterySectionHeader: '배터리',
    settingsPowerSaveLabel: '배터리 절약 모드',
    settingsPowerSaveNote: '켜면 화면에 화살표만 표시합니다(카메라 화면 없음). '
        '끄면 카메라 화면도 함께 보여줍니다 — 배터리를 더 씁니다.',
    settingsVehicleAlertLabel: '차량 접근 알림',
    settingsVehicleAlertNote: '횡단보도를 인식한 뒤(벗어나고 10초까지) 다가오는 차·오토바이·'
        '자전거를 시계 방향으로 알려줍니다.',
    settingsObstacleAlertLabel: '장애물 진동 알림',
    settingsObstacleAlertNote: '걷는 동안 앞길의 가까운 사람과 볼라드·라바콘 같은 낮은 장애물을 '
        '진동으로 알려줍니다(음성 없음). 놓칠 수 있습니다.',
    settingsExperimentalSectionHeader: '실험 기능',
    settingsSurfaceGuidanceLabel: '노면 안내 (실험)',
    settingsSurfaceGuidanceNote: '점자블록·차도를 음성으로 알려줍니다. '
        '횡단보도 안내 중에는 말하지 않습니다. 배터리를 더 씁니다.',
    settingsCautionGuidanceLabel: '주의 구역 안내 (실험)',
    settingsCautionGuidanceNote: '맨홀·그레이팅("발밑 주의")과 가로수 구역("가로수")을 '
        '음성으로 알려줍니다. 횡단보도 안내 중에는 말하지 않습니다. 배터리를 더 씁니다.',
    settingsGroundPathLabel: '바닥에 길 표시 (실험)',
    settingsGroundPathNote: '목적지 안내 중에 가야 할 길을 카메라 화면의 바닥 위에 그립니다. '
        '횡단보도 안내 중이거나 방향·위치·바닥 인식이 불안정하면 숨깁니다. '
        '길이 틀릴 수 있습니다. 배터리를 더 씁니다.',
    settingsFloorSignalLabel: '바닥 신호등 색 안내 (실험)',
    settingsFloorSignalNote: '\'앞에 횡단보도\'일 때 바닥 신호등이 빨간불인지 초록불인지 말합니다. '
        '말이 없어도 초록불이라는 뜻이 아닙니다. '
        '초록불이 언제 끝날지는 알 수 없습니다.',
    floorSignalRedMessage: '빨간불',
    floorSignalGreenMessage: '초록불, 남은 시간 모름',
    floorSignalChangedGreenMessage: '초록불로 바뀜',
    settingsCrosswalkGateLabel: '노면 횡단보도 확인 (개발)',
    settingsCrosswalkGateNote: '노면 모델이 횡단보도를 거의 못 보면 "앞에 횡단보도"를 '
        '말하지 않습니다. 노면 안내나 주의 구역 안내가 켜져 있을 때만 동작합니다. '
        '초광각 0.6배이거나 폰 방향이 가로면 쉽니다(노면 모델이 세로·1배로만 학습됨).',
    settingsDevLogSectionHeader: '개발용 기록',
    settingsDevLogLabel: '기록 남기기',
    settingsDevLogNote: '진동·음성·판정 결과를 이 폰에만 기록합니다. '
        '카메라 영상과 위치는 기록하지 않습니다.',
    settingsDevLogShare: '기록 보내기',
    settingsDevLogShareEmpty: '보낼 기록이 없습니다',
    settingsDevLogShareFailed: '기록을 보내지 못했습니다',
    settingsScoreLabel: '촉각 악보 (개발)',
    settingsScoreNote: '화면 아래 상자에 음성(말하는 중·대기·만료)과 진동을 '
        '시간 순서로 그립니다. 화면 녹화 분석용입니다. 켜 두는 동안 화면을 계속 다시 그립니다.',
    settingsDevCaptureSectionHeader: '개발용 수집 (초광각)',
    settingsUltraWideLabel: '초광각 0.6배',
    settingsUltraWideNote: '카메라를 0.6배로 엽니다. 실패하면 화면 아래 상자에 '
        '"실패"가 보입니다. 지금 모델은 1배로 학습했습니다.',
    settingsMountLabel: '폰 방향',
    settingsMountPortrait: '세로',
    settingsMountTopLeft: '가로·위 왼쪽',
    settingsMountTopRight: '가로·위 오른쪽',
    settingsMountNote: '화면을 볼 때 폰 윗부분이 어느 쪽인지 고릅니다. '
        '모델 입력을 돌려 맞춥니다. 화면은 세로 그대로입니다.',
    settingsFrameSaveLabel: '프레임 저장',
    settingsFrameSaveNote: '모델이 보는 카메라 사진을 1초에 1장 이 폰에만 저장합니다'
        '(최대 500MB, 넘으면 오래된 것부터 지움). 직접 보낼 때만 밖으로 나갑니다.',
    settingsFrameShare: '프레임 보내기',
    settingsFrameShareEmpty: '보낼 프레임이 없습니다',
    settingsFrameShareFailed: '프레임을 보내지 못했습니다',
    settingsVibModuleSectionHeader: '진동 모듈 (개발)',
    settingsVibModuleLabel: '진동 모듈 연결 (개발)',
    settingsVibModuleNote: 'BLE 좌우 진동 모듈로 가야 할 쪽을 울립니다. '
        '끊기면 폰 진동으로 바뀌고 한 번 알려 줍니다.',
    settingsVibModuleWithPhoneLabel: '폰 진동도 함께',
    settingsVibModuleWithPhoneNote: '끄면 모듈이 연결된 동안 모듈만 울립니다.',
    settingsVibModuleStrengthLabel: '모듈 세기',
    settingsVibModuleStrengthLow: '약하게',
    settingsVibModuleStrengthMid: '보통',
    settingsVibModuleStrengthHigh: '강하게',
    settingsVibModuleTestLeft: '왼쪽 시험',
    settingsVibModuleTestRight: '오른쪽 시험',
    settingsVibModuleTestBoth: '양쪽 시험',
    vibModuleStateOff: '꺼짐',
    vibModuleStateSearching: '찾는 중',
    vibModuleStateConnected: '연결됨',
    vibModuleStateLost: '끊김 — 폰 진동 사용, 다시 찾는 중',
    vibModuleStateDenied: '블루투스 권한이 없습니다',
    vibModuleConnectedMessage: '진동 모듈 연결됨',
    vibModuleLostMessage: '모듈 끊김, 폰 진동으로 전환',
    vibModuleNotFoundMessage: '모듈 연결 실패, 폰 진동 사용',
    sharePickLogTitle: '보낼 기록 고르기',
    sharePickFramesTitle: '보낼 프레임 묶음 고르기',
    sharePickSend: '보내기',
    sharePickSent: '보냄',
    sharePickCurrent: '기록 중',
    sharePickBuild: '빌드',
    sharePickFrameUnit: '장',
    sharePickTooMany: '한 번에 500장 이하로 보내세요',
    onboardingEyebrow: '시작하기 전에',
    onboardingTitle: '안전 이용 안내',
    onboardingPostureHeading: '손에 들고 사용하는 방법',
    onboardingPostureBody: '스마트폰을 세로로 세워 한 손에 들고, 가슴 높이에서 걸어가는 방향을 향하게 하세요. '
        '카메라가 살짝 아래를 비추면 횡단보도가 잘 보입니다.',
    onboardingPosturePlaceholder: '들고 있는 자세 그림',
    onboardingDisclaimerHeading: '법적 고지',
    onboardingDisclaimerDraftBadge: '법률 검토 전 초안',
    // 디자인 초안 문구 — 법률 검토 필요. 사용자가 승인한 원문 그대로 사용 (docs/Tasks.md T40).
    onboardingDisclaimerBody: '이 앱은 횡단보도 이탈을 감지해 음성·진동으로 알려주는 보조 도구입니다. '
        '흰지팡이·안내견·동행인의 판단을 대신하지 않으며, '
        '최종 판단과 주의는 항상 보행자 본인에게 있습니다.',
    onboardingTtsNotice: '전체 내용을 음성으로 읽어드리고 있습니다',
    onboardingConfirmButton: '확인했습니다',
    cameraStateDescriptions: {
      // Claude Design 1d: 화살표(형태)는 항상 **가야 할 방향**, 문구는 틀어진
      // 방향을 말한다. 여기 보조 문구는 화살표와 같은 편 — 가야 할 방향이다.
      'front': '',
      'left': '오른쪽으로',
      'right': '왼쪽으로',
      'none': '',
      // T51: `approach`는 `none`과 동일하게 침묵 처리되므로(feedback_service.dart
      // decideMessage) 이 문구는 TTS로 발화되지 않는다. 이 맵은 화면 표시용이며,
      // 다른 클래스와 형식을 맞추기 위해 항목을 둔다.
      'approach': '',
      // T103: crossed는 음성 안내가 전이 순간 한 번뿐이라 보조 문구가 없다.
      'crossed': '',
      // T103: hold 동안은 방향 안내를 멈추므로 보조 문구가 없다.
      'hold': '',
    },
    cameraGuidanceDisclaimer: '흰지팡이나 안내견을 대신하지 않습니다.',
    warnLowLightTitle: '조도가 낮습니다',
    warnLowLightBody: '인식 정확도가 낮아질 수 있어요',
    warnTiltTitle: '거치 각도를 확인하세요',
    warnTiltBody: '카메라가 정면에서 벗어났습니다',
    settingsTtsRateSlowLabel: '느리게',
    settingsTtsRateFastLabel: '빠르게',
    settingsVibrationWeakLabel: '약하게',
    settingsVibrationStrongLabel: '강하게',
    settingsBuildLabel: '빌드',
    settingsDataCredit: '장애물 인식 학습 자료: AI-Hub "인도보행 영상" '
        '(한국지능정보사회진흥원)',
  );

  static const AppStrings _en = AppStrings._(
    initializing: 'Initializing...',
    loadingModel: 'Loading model...',
    connectingCamera: 'Connecting camera...',
    detecting: 'Detecting...',
    labelFront: 'Straight',
    labelLeft: 'Veering left',
    labelRight: 'Veering right',
    labelNone: 'No crosswalk detected',
    labelApproach: 'Crosswalk ahead',
    labelCrossed: 'Crossed',
    labelCrossingHold: 'Crossing',
    labelLeftSevere: 'Veering left sharply',
    labelRightSevere: 'Veering right sharply',
    labelLeftEdge: 'Left edge',
    labelRightEdge: 'Right edge',
    labelLeftEdgeTurned: 'Left edge',
    labelRightEdgeTurned: 'Right edge',
    labelNoCall: 'No call',
    noCallBody: 'Confidence is low',
    cameraEntryAnnouncement:
        'Crosswalk Guide. This is an assistive tool. Guidance comes through voice and vibration.',
    cameraPermissionRequiredLabel: 'Camera permission required',
    cameraPermissionRequiredSettingsLabel:
        'Camera permission required (open settings)',
    cameraPermissionRequiredAnnouncement:
        'Camera permission is required. Please allow it in settings.',
    cameraPermissionPermanentlyDeniedAnnouncement:
        'Camera permission was permanently denied. Please allow it from the settings screen.',
    cameraNotFoundLabel: 'No camera found',
    cameraNotFoundAnnouncement: 'No camera could be found.',
    modelCorruptedLabel: 'Error: model corrupted',
    modelCorruptedAnnouncement:
        'The model file is corrupted. Please reinstall the app.',
    detectionErrorLabel: 'Error: detection unavailable',
    detectionErrorAnnouncement:
        'Detection could not start due to an app error. Please restart the app.',
    retryButton: 'Retry',
    openSettingsButton: 'Open settings',
    confidenceLabel: 'Confidence',
    leftDeviationMessageMild: 'Move to the right',
    leftDeviationMessageSevere: 'Move right now',
    rightDeviationMessageMild: 'Move to the left',
    rightDeviationMessageSevere: 'Move left now',
    recoveredMessage: 'Go straight',
    leftEdgeMessage: "Move to the right. You're at the edge",
    rightEdgeMessage: "Move to the left. You're at the edge",
    // T124: 영어 짧은 문장은 아직 정하지 않았다 — 기존 문장 그대로(속도만 바뀜).
    leftEdgeRapidMessage: "Move to the right. You're at the edge",
    rightEdgeRapidMessage: "Move to the left. You're at the edge",
    leftSevereRapidMessage: 'Move right now',
    rightSevereRapidMessage: 'Move left now',
    leftEdgeTurnedMessage: "You're at the left edge",
    rightEdgeTurnedMessage: "You're at the right edge",
    surfaceRoadMessage: 'Road ahead',
    surfaceDotBlockMessage: 'Stop blocks',
    surfaceLinearRightMessage: 'Guide blocks on the right',
    surfaceLinearLeftMessage: 'Guide blocks on the left',
    surfaceLinearLostMessage: 'You left the guide blocks',
    cautionManholeMessage: 'Watch your step',
    cautionTreeMessage: 'Street tree',
    // T134: 한국어와 같이 짧게. 종전 'You have entered the crosswalk.'
    enteredCrosswalkMessage: 'Entering crosswalk.',
    enteredDirectionPrefix: 'Entering.',
    crossedCrosswalkMessage: 'You have crossed the crosswalk.',
    approachAheadMessage: 'Crosswalk ahead.',
    voiceIndicatorLabel: 'Voice guidance',
    vibrationIndicatorLabel: 'Vibration alert',
    settingsButtonLabel: 'Settings',
    statusActiveValue: 'On',
    statusInactiveValue: 'Off',
    settingsTitle: 'Settings',
    settingsLanguageSectionHeader: 'Language',
    settingsLanguageKorean: 'Korean',
    settingsLanguageEnglish: 'English',
    settingsVoiceVibrationSectionHeader: 'Voice & Vibration',
    settingsTtsRateLabel: 'TTS Speed',
    settingsVibrationStrengthLabel: 'Vibration Strength',
    settingsAccessibilitySectionHeader: 'Accessibility',
    settingsScreenReaderOptimizationLabel: 'Screen Reader Optimization',
    settingsScreenReaderOptimizationNote: 'Not yet decided (coming later)',
    settingsLowLightSectionHeader: 'Low-Light Assist',
    settingsTorchLabel: 'Turn on flashlight',
    settingsTorchNote: 'Helps detection in dark areas. May increase battery '
        'use, and may not be supported on all devices.',
    settingsBatterySectionHeader: 'Battery',
    settingsPowerSaveLabel: 'Battery saver',
    settingsPowerSaveNote: 'On: shows arrows only (no camera view). '
        'Off: also shows the camera view — uses more battery.',
    settingsVehicleAlertLabel: 'Vehicle approach alerts',
    settingsVehicleAlertNote: 'Once a crosswalk is recognized (until 10 s after '
        'leaving it), announces approaching cars, motorcycles and bicycles by '
        'clock direction.',
    settingsObstacleAlertLabel: 'Obstacle vibration alerts',
    settingsObstacleAlertNote: 'While walking, vibrates for a nearby person or low '
        'obstacle (bollard, traffic cone) in your path (no voice). It can miss some.',
    settingsExperimentalSectionHeader: 'Experimental',
    settingsSurfaceGuidanceLabel: 'Surface guidance (experimental)',
    settingsSurfaceGuidanceNote: 'Announces guide blocks and roads. '
        'Silent while crosswalk guidance is active. Uses more battery.',
    settingsCautionGuidanceLabel: 'Caution zone guidance (experimental)',
    settingsCautionGuidanceNote: 'Announces manholes and gratings ("Watch your step") and '
        'street tree zones ("Street tree"). Silent while crosswalk guidance is active. '
        'Uses more battery.',
    settingsGroundPathLabel: 'Path on the ground (experimental)',
    settingsGroundPathNote: 'While navigating, draws the path to follow on the ground in the '
        'camera view. Hidden during crosswalk guidance or when heading, position or '
        'ground recognition is unstable. The path can be wrong. Uses more battery.',
    settingsFloorSignalLabel: 'Floor signal color (experimental)',
    settingsFloorSignalNote: 'When a crosswalk is ahead, says whether the floor signal is red or green. '
        'Silence does not mean green. '
        'The app cannot tell when the green light will end.',
    floorSignalRedMessage: 'Red light',
    floorSignalGreenMessage: 'Green light, time left unknown',
    floorSignalChangedGreenMessage: 'Changed to green',
    settingsCrosswalkGateLabel: 'Surface crosswalk check (dev)',
    settingsCrosswalkGateNote: 'Skips "Crosswalk ahead" when the surface model barely '
        'sees a crosswalk. Works only while surface or caution guidance is on. '
        'Paused at 0.6x ultra-wide or in landscape (the surface model was trained '
        'on portrait 1x only).',
    settingsDevLogSectionHeader: 'Developer log',
    settingsDevLogLabel: 'Keep a log',
    settingsDevLogNote: 'Records vibration, speech and detection results '
        'on this phone only. Camera images and location are not recorded.',
    settingsDevLogShare: 'Send log',
    settingsDevLogShareEmpty: 'No log to send',
    settingsDevLogShareFailed: 'Could not send the log',
    settingsScoreLabel: 'Haptic score (dev)',
    settingsScoreNote: 'Draws speech (speaking, waiting, expired) and vibration '
        'over time in the box at the bottom, for screen-recording review. '
        'Redraws the screen continuously while on.',
    settingsDevCaptureSectionHeader: 'Developer capture (ultra-wide)',
    settingsUltraWideLabel: 'Ultra-wide 0.6x',
    settingsUltraWideNote: 'Opens the camera at 0.6x. If it fails, the box at the '
        'bottom shows "failed". The current models were trained at 1x.',
    settingsMountLabel: 'Phone orientation',
    settingsMountPortrait: 'Portrait',
    settingsMountTopLeft: 'Land. top left',
    settingsMountTopRight: 'Land. top right',
    settingsMountNote: 'Which way the top of the phone points, seen from the '
        'screen. Model input is rotated to match. The screen stays portrait.',
    settingsFrameSaveLabel: 'Save frames',
    settingsFrameSaveNote: 'Saves one camera image per second, as the models see it, '
        'on this phone only (max 500 MB, oldest deleted first). '
        'Leaves the phone only when you send it.',
    settingsFrameShare: 'Send frames',
    settingsFrameShareEmpty: 'No frames to send',
    settingsFrameShareFailed: 'Could not send the frames',
    settingsVibModuleSectionHeader: 'Vibration module (developer)',
    settingsVibModuleLabel: 'Connect vibration module (developer)',
    settingsVibModuleNote: 'Vibrates the side to move toward on a BLE left/right module. '
        'Falls back to phone vibration and tells you once if it disconnects.',
    settingsVibModuleWithPhoneLabel: 'Also vibrate the phone',
    settingsVibModuleWithPhoneNote: 'When off, only the module vibrates while it is connected.',
    settingsVibModuleStrengthLabel: 'Module strength',
    settingsVibModuleStrengthLow: 'Weak',
    settingsVibModuleStrengthMid: 'Medium',
    settingsVibModuleStrengthHigh: 'Strong',
    settingsVibModuleTestLeft: 'Test left',
    settingsVibModuleTestRight: 'Test right',
    settingsVibModuleTestBoth: 'Test both',
    vibModuleStateOff: 'Off',
    vibModuleStateSearching: 'Searching',
    vibModuleStateConnected: 'Connected',
    vibModuleStateLost: 'Disconnected — using phone vibration, searching',
    vibModuleStateDenied: 'No Bluetooth permission',
    vibModuleConnectedMessage: 'Vibration module connected',
    vibModuleLostMessage: 'Vibration module disconnected. Switching to phone vibration',
    vibModuleNotFoundMessage:
        'Vibration module not connected. Using phone vibration',
    sharePickLogTitle: 'Choose logs to send',
    sharePickFramesTitle: 'Choose frame sets to send',
    sharePickSend: 'Send',
    sharePickSent: 'Sent',
    sharePickCurrent: 'Recording',
    sharePickBuild: 'Build',
    sharePickFrameUnit: ' frames',
    sharePickTooMany: 'Send 500 frames or fewer at a time',
    onboardingEyebrow: 'Before you start',
    onboardingTitle: 'Safety Guide',
    onboardingPostureHeading: 'How to Hold the Phone',
    onboardingPostureBody:
        'Hold the phone upright in one hand at chest height, facing the '
        'direction you walk. Tilt the camera slightly down so it can see the '
        'crosswalk.',
    onboardingPosturePlaceholder: 'Holding-posture diagram',
    onboardingDisclaimerHeading: 'Legal Notice',
    onboardingDisclaimerDraftBadge: 'Draft — pending legal review',
    // Design-draft copy — pending legal review. Naturally-written English
    // translation of the user-approved Korean original above
    // (docs/Tasks.md T40); not itself a separately user-approved legal text.
    onboardingDisclaimerBody:
        'This app is an assistive tool that detects when you drift off '
        'the crosswalk and alerts you by voice and vibration. It does not '
        'replace the judgment of a white cane, guide dog, or companion — '
        'final judgment and caution always rest with the pedestrian.',
    onboardingTtsNotice: 'Reading the full notice aloud',
    onboardingConfirmButton: 'I Understand',
    cameraStateDescriptions: {
      // Claude Design 1d: the arrow (shape) always points where to GO;
      // the headline names where the user has veered. This sub-line matches
      // the arrow — it is the direction to go.
      'front': '',
      'left': 'To the right',
      'right': 'To the left',
      'none': '',
      // T51: `approach` is silenced exactly like `none` (see
      // feedback_service.dart decideMessage), so this string is never spoken.
      // It exists for on-screen display and parity with the other classes.
      'approach': '',
      // T103: crossed는 음성 안내가 전이 순간 한 번뿐이라 보조 문구가 없다.
      'crossed': '',
      // T103: hold 동안은 방향 안내를 멈추므로 보조 문구가 없다.
      'hold': '',
    },
    cameraGuidanceDisclaimer:
        'This does not replace a white cane or a guide dog.',
    warnLowLightTitle: 'Low light detected',
    warnLowLightBody: 'Detection accuracy may drop',
    warnTiltTitle: 'Check mount angle',
    warnTiltBody: 'Camera is no longer facing forward',
    settingsTtsRateSlowLabel: 'Slower',
    settingsTtsRateFastLabel: 'Faster',
    settingsVibrationWeakLabel: 'Weaker',
    settingsVibrationStrongLabel: 'Stronger',
    settingsBuildLabel: 'Build',
    settingsDataCredit: 'Obstacle model training data: AI-Hub "Sidewalk walking '
        'video" (National Information Society Agency, Korea)',
  );

  factory AppStrings.of(AppLanguage language) =>
      language == AppLanguage.en ? _en : _ko;
}
