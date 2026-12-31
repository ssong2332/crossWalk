import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart'
    show CameraPlatform;
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../services/classifier.dart';
import '../services/crossing_hold.dart';
import '../services/crossing_start_gate.dart';
import '../services/crosswalk_surface_gate.dart';
import '../services/curb_front_gate.dart';
import '../services/dev_capture.dart';
import '../services/event_log.dart';
import '../services/audio_policy.dart' show VibrationPolicy;
import '../services/vib_module.dart';
import '../services/vib_module_ble.dart';
import '../services/surface_estimator.dart';
import '../services/surface_guide.dart';
import '../services/direction_resolver.dart';
import '../services/entry_angle_wait.dart';
import '../services/feedback_service.dart';
import '../services/angle_estimator.dart';
import '../services/position_estimator.dart';
import '../services/vehicle_approach.dart';
import '../services/vehicle_detector.dart';
import '../services/obstacle_alert.dart';
import '../services/floor_signal.dart';
import '../services/ground_hud.dart';
import '../services/ground_projection.dart';
import '../services/stripe_direction_estimator.dart';
import '../services/score_timeline.dart';
import '../services/share_picker.dart';
import '../services/walk_info.dart';
import '../widgets/ground_path_overlay.dart';
import '../widgets/haptic_score.dart';
import '../widgets/obstacle_overlay.dart';
import '../widgets/route_overlay.dart';
import '../widgets/walk_info_section.dart';
import '../widgets/slab_guidance.dart';
import '../localization/app_strings.dart';
import 'settings_screen.dart';
import 'share_picker_screen.dart';

/// T117: 디버그 박스의 줌 범위 줄. 최소 줌이 1 미만이면 앱이 줌으로 폰
/// 초광각 렌즈에 닿을 수 있다는 뜻이다(확인용 — 앱 동작은 바꾸지 않는다).
@visibleForTesting
String zoomProbeText(double? zoomMin, double? zoomMax, int backCameras) {
  final range = zoomMin == null || zoomMax == null
      ? '-'
      : '${zoomMin.toStringAsFixed(2)}~${zoomMax.toStringAsFixed(1)}';
  return '줌 $range · 후면 $backCameras';
}

/// T143(사용자 승인 2026-10-27): 끝에서 이미 중앙 쪽으로 틀어 "그대로"인 상태
/// (front + 끝)의 화면 제목. 아니면 null(제목은 종전대로).
///   | 상태  | 끝    | 위치 p     | 제목                |
///   | front | true  | p < 0      | '왼쪽 끝'            |
///   | front | true  | p > 0      | '오른쪽 끝'          |
///   | 그 외 | —     | —          | null                |
/// T146: 끝을 나올 때 기준이 0.8이라(|p| 0.8~1.0도 끝) 쪽은 부호로 본다.
/// 화살표는 곧은 모양(끝 각도 0) 그대로, 색은 일반 이탈 색([isEdgeTurnedDisplay]).
/// T158: 제목에서 '· 그대로'를 뺐다(끝 직진 front도 같은 제목).
@visibleForTesting
String? edgeTurnedHeadline(
    String fieldState, bool atEdge, double? position, AppStrings strings) {
  if (!isEdgeTurnedDisplay(fieldState, atEdge)) return null;
  if (position == null || position == 0) return null;
  return position < 0
      ? strings.labelLeftEdgeTurned
      : strings.labelRightEdgeTurned;
}

/// T143: 화면이 "이미 틀었음"(front + 끝)을 일반 직진과 구분해 보여 줄 상태인가.
@visibleForTesting
bool isEdgeTurnedDisplay(String fieldState, bool atEdge) =>
    fieldState == 'front' && atEdge;

/// T180: 분류기 첫 결과 전의 `_guidanceLabel` 초기값(무판정). 위(front·left·right)·
/// approach·none 어느 것도 아니라서, 첫 분류 결과 전에 온 각도·위치 결과로는
/// 이탈 판정(음성·진동)을 하지 않고, 첫 분류가 none·approach여도 hold가 시작되지
/// 않는다. 화면 상태(`_fieldState`)는 종전대로 front로 보인다.
@visibleForTesting
const String unjudgedGuidanceLabel = 'unjudged';

/// T192: 프레임을 한 번에 하나만 처리한다. 본문이 예외를 던져도 [busy]를 풀어
/// 다음 프레임을 받는다(전에는 한 번의 예외로 이후 모든 프레임을 건너뛰었다).
@visibleForTesting
class FrameGate {
  bool busy = false;

  void run(void Function() body, void Function(Object e) onError) {
    if (busy) return;
    busy = true;
    try {
      body();
    } catch (e) {
      onError(e);
    } finally {
      busy = false;
    }
  }
}

class CameraScreen extends StatefulWidget {
  // T40: language is now detected once in OnboardingScreen (which runs
  // before this screen) and passed forward via [initialLanguage], so the
  // user only sees one locale-detection point. Kept optional/nullable so
  // existing direct-construction call sites (e.g. widget tests that build
  // `CameraScreen()` on its own, without going through OnboardingScreen)
  // keep working unchanged — this screen still falls back to detecting the
  // system locale itself when no language is supplied.
  //
  // Reviewer fix (T40 follow-up): [feedback] lets OnboardingScreen (via
  // main.dart's CrosswalkApp) share its single FeedbackService instance
  // with this screen instead of each screen constructing its own
  // FlutterTts() — see the ownership comment on [_feedback] below for why.
  // Kept nullable for the same backward-compatibility reason as
  // [initialLanguage]: existing direct-construction call sites (e.g.
  // camera_screen_test.dart's `CameraScreen()`) keep working, falling back
  // to an owned instance.
  const CameraScreen({super.key, this.initialLanguage, this.feedback});

  final AppLanguage? initialLanguage;
  final FeedbackService? feedback;

  /// T220(시뮬레이터 PR1): null이 아니면 카메라를 열지 않고 이 스트림의 프레임을
  /// `_onFrame`에 넣는다. 배포 빌드에서는 항상 null(값은 시뮬레이터 진입점만 넣는다).
  static Stream<CameraImage> Function()? debugFrameSource;

  /// T271(게임 전용): 카메라 컨트롤러가 없을 때 미리보기 자리에 보일 그림과 세운 가로/세로. 배포에서는 null.
  static ({Widget child, double aspect})? debugPreview;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  CameraController? _controller;
  // T220: [CameraScreen.debugFrameSource] 구독(그때는 _controller가 null).
  StreamSubscription<CameraImage>? _debugFrameSub;
  Future<void>? _closingController;
  final Classifier _classifier = Classifier();
  // T70: 학습된 각도 회귀 모델. 분류기와 별도 세션이며, 횡단보도가
  // 보이는 상태에서만 돌린다(none이면 각도라는 개념 자체가 없다).
  final AngleEstimator _angleEstimator = AngleEstimator();
  final PositionEstimator _positionEstimator = PositionEstimator();
  // T232: 차량 검출(다가오는 차만 알림). 설정 "차량 접근 알림"(기본 켬).
  final VehicleDetector _vehicleDetector = VehicleDetector();
  final VehicleApproach _vehicleApproach = VehicleApproach();
  final VehicleSummary _vehicleSummary = VehicleSummary();
  final VehicleMode _vehicleMode = VehicleMode();
  bool _vehicleAlertEnabled = true;
  int _vehicleFrameCount = 0;
  // T233: 가까운 사람·낮은 장애물 진동. 설정 "장애물 진동 알림"(기본 켬). 상자는 차량 검출과 같이 쓴다.
  final ObstacleAlerter _obstacleAlerter = ObstacleAlerter();
  final ObstacleSummary _obstacleSummary = ObstacleSummary();
  bool _obstacleAlertEnabled = true;
  // T233: 개발용 상자 표시(마지막 검출). 화면 전체 setState 없이 이 층만 다시 그린다.
  final ValueNotifier<List<ObstacleBox>> _obstacleBoxes = ValueNotifier(const []);

  // Reviewer fix (T40 follow-up): uses widget.feedback (normally the single
  // FeedbackService instance owned by CrosswalkApp and shared via
  // OnboardingScreen) instead of always constructing a new one — see
  // main.dart's ownership comment for why sharing matters. `_ownsFeedback`
  // tracks whether this screen created its own fallback instance (true only
  // when no [FeedbackService] was supplied, e.g. camera_screen_test.dart's
  // direct `CameraScreen()` construction); only an owned instance is
  // disposed by this screen (see dispose() below).
  late final FeedbackService _feedback;

  // T133: 서 있음 판단용 가속도 구독(`StillnessDetector`). 약 15Hz(uiInterval) —
  // Android에서 200Hz 미만은 권한이 필요 없다.
  StreamSubscription<AccelerometerEvent>? _accelSub;
  late final bool _ownsFeedback;

  // Detected at startup from the system locale (T34), and changeable
  // in-session from SettingsScreen (T39) via _onLanguageChanged below.
  late AppLanguage _language;
  late AppStrings _strings;

  late String _statusLabel;
  double _confidence = 0.0;

  // Claude Design 1d: 무판정은 6번째 상태다(전체의 약 6%). 이전 구현은
  // `processFrame`이 null을 돌려주면 **아무것도 하지 않아** 직전 상태가 화면에
  // 그대로 남았다 — 모르는 것을 아는 척하는 셈이었다.
  //
  // `processFrame`은 스로틀로 건너뛴 프레임에서도 null을 돌려주므로 단일
  // null만으로는 "임계값 미달"과 구분할 수 없다. 그래서 **지속 시간**으로
  // 판단한다: 마지막 성공 판정 이후 3초가 지나면 무판정으로 표시한다.
  // 3초는 디자인 1f의 polite live region 낭독 조건과 같은 값이다.
  static const _noCallAfter = Duration(seconds: 3);
  DateTime? _lastResultAt;
  bool _noCall = false;
  Timer? _noCallTicker;
  final _frameGate = FrameGate();
  // G: 설정 화면이 떠 있는 동안 true — 프레임을 버린다(인식·경고·진동 멈춤).
  bool _pausedForSettings = false;
  bool _hasError = false;
  bool _isInitializing = false;
  bool _permissionPermanentlyDenied = false;

  // T37: manual, off-by-default low-light assist (flashlight/torch).
  // Reset to false on every _initCamera() call because a freshly created
  // CameraController always starts with flash off regardless of the
  // previous controller's state (e.g. after app resume) — this field must
  // track the real hardware state, not persist a stale "on" value across a
  // controller that no longer exists.
  bool _torchEnabled = false;

  // T65: 배터리 절약 모드. 켜면 화살표만 그리는 계기판만 표시하고, 끄면(기본값)
  // 카메라 프리뷰가 배경에 함께 보인다. 사용자 명시 요청(2026-08-24)으로
  // 기본값을 false로 변경 — 배터리 절약보다 "지금 보이는 화면"을 기본으로
  // 우선한다. 세션 한정 — 재시작 시 이 기본값(false)으로 돌아간다.
  bool _powerSaveMode = false;

  // Claude Design "Crosswalk Guide" 1e 팔레트 (Industry 디자인 시스템 기반).
  //
  // 이전 팔레트는 front=녹색 / left=빨강 / right=주황이었다. 빨강과 주황의
  // 상호 대비가 1.50:1이라 적록색약(남성 약 8%)에게 **좌우가 같은 색**으로
  // 보였다 — 안전상 절대 헷갈리면 안 되는 두 방향이 그랬다.
  //
  // 새 팔레트는 스틸(청)–앰버(황) 축 하나만 쓴다. 이 축은 protan/deutan/tritan
  // 세 유형 모두에서 명도차가 유지된다. **좌·우에 같은 색(앰버)을 쓰고**,
  // 방향은 화살표(형태) · 좌우 정렬(위치) · 문구(텍스트) 세 겹으로 전달한다.
  // 색이 전부 사라져도 형태와 위치만으로 여섯 상태가 구분되어야 한다.
  //
  // 배경 #0E1013 대비 (계산값): 본문 15.8:1 / 보조 7.4:1 / 스틸 9.9:1 /
  // 앰버 9.6:1 / 무판정 윤곽 11.6:1.
  static const _colorBg = Color(0xFF0E1013);
  static const _colorSurface = Color(0xFF171A1D);
  static const _colorText = Color(0xFFF1F3F4);
  static const _colorTextDim = Color(0xFFA9B0B6);

  /// 정렬(front/approach) · 크롬 공통색.
  static const _colorSteel = Color(0xFFA8CDE8);

  /// 이탈(left/right) 공통색. **방향을 구분하지 않는다** — 종류만 말한다.
  static const _colorAmber = Color(0xFFF2B14A);

  /// 무판정 윤곽.
  static const _colorNoCall = Color(0xFFCBD1D6);
  static const _colorAccent = _colorSteel;
  static const _colorNone = Color(0xFFA9B0B6);
  static const _colorLeft = _colorAmber;
  // T63: 심한 이탈 전용 색. amber와 상호 대비가 1.6:1로 낮아 색만으로는
  // 약/심 구분이 확실하지 않다 — 그래서 색 하나에 기대지 않는다. 텍스트
  // 라벨(labelLeftSevere/labelRightSevere)·굵은 화살표·넓은 가장자리
  // 펄스로 겹쳐 전달한다. 배경(#0E1013) 대비 6.24:1로 AA를 만족한다.
  static const _colorSevere = Color(0xFFFF5A5F);

  /// 스틸 배경 위 텍스트 (CTA).
  static const _colorAccentOnText = Color(0xFF08182A);
  static const _colorWarning = _colorAmber;

  // Claude Design import: low-light / mount-tilt warning banners are new UI
  // components from the imported design. NEITHER is wired to a real sensor
  // trigger — T37 already investigated and rejected automatic low-light
  // detection (no reliable ambient-light API), and tilt/angle detection has
  // never been investigated at all. These fields exist so the banner widget
  // can be shown once a real trigger is decided; they are never set to true
  // anywhere in this file today, so the banners are permanently hidden in
  // the shipped app until that follow-up decision is made.
  final bool _warnLowLight = false;
  final bool _warnTilt = false;

  Map<String, String> get _labelText => {
        'front': _strings.labelFront,
        'left': _strings.labelLeft,
        'right': _strings.labelRight,
        'none': _strings.labelNone,
        'approach': _strings.labelApproach,
        'crossed': _strings.labelCrossed,
        CrossingHold.holdLabel: _strings.labelCrossingHold,
      };

  // 마지막으로 받은 분류 라벨. `_fieldState`가 오류/로딩/무판정이 아닐 때
  // 이 값을 그대로 쓴다.
  // T180: 초기값은 'front'가 아니라 무판정(`unjudgedGuidanceLabel`) — 'front'였을 때
  // 첫 분류 결과보다 각도가 먼저 오면 시작 1.7~2.9초에 이탈 음성·진동이 나고,
  // 이어진 첫 분류 none으로 hold가 걸렸다(11/06·11/08·11/09 기록).
  String _guidanceLabel = unjudgedGuidanceLabel;

  // T63: 좌/우 가장자리 펄스 애니메이션. left/right 상태일 때만 반복
  // 재생하고, 그 외에는 멈춘다 (동기화는 build()의 _syncPulseAnimation에서).
  // T41의 코리도 애니메이션 컨트롤러를 재사용한다 — Claude Design 시안
  // 반영(PR #74)으로 GuidanceCorridorPainter가 사라진 뒤에도 이 컨트롤러와
  // 연결된 커브/색 트윈은 아무도 읽지 않는 채로 남아 있었다(매 프레임
  // _updateGuidanceTarget이 갱신만 하고 결과를 아무도 소비하지 않는 죽은
  // 되먹임). 그 죽은 로직을 걷어내고 실제로 쓰이는 펄스 애니메이션으로
  // 대체했다.
  late final AnimationController _pulseController;

  /// T78: 지면 화살표 위로 빛이 앞으로 흐르는 애니메이션의 구동원.
  /// 방향 정보를 바꾸지 않고 "앞으로 가라"는 인상만 더한다.
  late final AnimationController _flowController;

  @override
  void initState() {
    super.initState();
    // 무판정 감시: 마지막 성공 판정이 3초 이상 지나면 화면에 무판정을 표시한다.
    _noCallTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      final last = _lastResultAt;
      final stale = last == null
          ? false
          : DateTime.now().difference(last) >= _noCallAfter;
      if (stale != _noCall && mounted) setState(() => _noCall = stale);
      // T106: 무판정·오류·로딩처럼 프레임 밖에서 바뀌는 상태도 1초 안에 남긴다.
      _logStateIfChanged();
    });
    _feedback = widget.feedback ?? FeedbackService();
    _ownsFeedback = widget.feedback == null;
    _language = widget.initialLanguage ??
        resolveAppLanguage(WidgetsBinding.instance.platformDispatcher.locale);
    _strings = AppStrings.of(_language);
    _statusLabel = _strings.initializing;
    WidgetsBinding.instance.addObserver(this);
    WakelockPlus.enable();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    // 여기서 바로 repeat()하지 않는다 — 반복 애니메이션은 계속 프레임을
    // 예약하므로 (a) 화살표가 없을 때도 배터리를 쓰고 (b) 위젯 테스트의
    // pumpAndSettle()이 영원히 끝나지 않는다(CI 실측: 8개 실패).
    // 지면 화살표를 실제로 그리는 동안에만 _setFlowAnimating으로 돌린다.
    _flowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    _initCamera();
    _startStillness();
  }

  /// T133: 가속도 표본을 [FeedbackService.addAccelerometer]로 넘긴다. 센서가 없거나
  /// 실패하면 서 있음 판단 없이(= 종전 동작) 계속한다.
  void _startStillness() {
    _accelSub = accelerometerEventStream(
            samplingPeriod: SensorInterval.uiInterval)
        .listen(
      (e) {
        final now = DateTime.now();
        _feedback.addAccelerometer(e.x, e.y, e.z, now);
        _addGravity(e.x, e.y, e.z);
        if (_groundPathEnabled) _groundHud.addAccel(e.x, e.y, e.z, now);
      },
      onError: (Object e) {
        EventLog.instance.log('still', {'on': false, 'why': 'error'});
        _accelSub?.cancel();
        _accelSub = null;
      },
      cancelOnError: true,
    );
  }

  /// T252: 걸음 흔들림을 걸러 낸 하늘 방향(약 0.6초 평균). 센서가 없으면 null.
  PhoneUp? _phoneUp;
  void _addGravity(double x, double y, double z) {
    final m = math.sqrt(x * x + y * y + z * z);
    if (m < 7 || m > 12.5) return; // 발 디딤·흔들림
    final p = _phoneUp ?? (x: x / m, y: y / m, z: z / m);
    const k = 0.1;
    final nx = p.x + (x / m - p.x) * k;
    final ny = p.y + (y / m - p.y) * k;
    final nz = p.z + (z / m - p.z) * k;
    final n = math.sqrt(nx * nx + ny * ny + nz * nz);
    if (n > 0) _phoneUp = (x: nx / n, y: ny / n, z: nz / n);
  }

  Future<void> _initCamera() async {
    if (_isInitializing) return;
    _isInitializing = true;
    _frameGate.busy = false;

    try {
      // T67: 카메라가 새로 뜨면 이전 세션의 각도는 더 이상 유효하지 않다
      // (앱 재개 등으로 전혀 다른 장면일 수 있다). 스무딩 상태를 비워
      // 낡은 각도로 화살표가 잘못 돌아가는 것을 막는다.
      _angleSmoother.reset();
      _positionSmoother.reset();
      _edgeSide = 0;
      _stillOpposite.reset();
      // 감사 12/06 2번: 설정 복귀(_resumeAfterSettings)처럼 직전 상태도 비운다 —
      // 남아 있으면 재개 직후 첫 판정이 "횡단 중 유지"로 걸려 안내가 늦다.
      _guidanceLabel = unjudgedGuidanceLabel;
      _floorSignal.reset('camera');

      setState(() {
        _hasError = false;
        _permissionPermanentlyDenied = false;
        _torchEnabled = false;
        _statusLabel = _strings.initializing;
        _arrowStripeAngle = null;
        _smoothedPosition = null;
      });

      try {
        // TTS를 먼저 초기화해야 이후 오류 발생 시 음성 안내 가능
        await _feedback.init(language: _language);

        final status = await Permission.camera.request();
        // 감사 3: 기다리는 사이 화면이 닫혔으면 더 진행하지 않는다.
        if (!mounted) return;
        if (!status.isGranted) {
          EventLog.instance.log('error', {
            'where': 'permission',
            'permanent': status.isPermanentlyDenied,
          });
          if (status.isPermanentlyDenied) {
            await _feedback.announceError(
              _strings.cameraPermissionPermanentlyDeniedAnnouncement,
            );
            if (mounted) {
              setState(() {
                _hasError = true;
                _permissionPermanentlyDenied = true;
                _statusLabel = _strings.cameraPermissionRequiredSettingsLabel;
              });
            }
          } else {
            await _feedback
                .announceError(_strings.cameraPermissionRequiredAnnouncement);
            if (mounted) {
              setState(() {
                _hasError = true;
                _statusLabel = _strings.cameraPermissionRequiredLabel;
              });
            }
          }
          return;
        }

        setState(() => _statusLabel = _strings.loadingModel);
        final loadClock = Stopwatch()..start();
        await _classifier.init();
        EventLog.instance.log(
            'model', {'name': 'cls', 'ok': true, 'dur': loadClock.elapsedMilliseconds});
        // 각도 모델 초기화 실패는 치명적이지 않다 — 각도만 못 쓰고
        // 화살표는 기존 좌/우 표시로 동작한다. 앱 전체를 막지 않는다.
        loadClock.reset();
        // 감사 10: 각도·위치 모델 실패도 말로 알린다(둘 다 실패해도 한 번).
        var modelBroken = false;
        try {
          await _angleEstimator.init();
          EventLog.instance.log('model',
              {'name': 'angle', 'ok': true, 'dur': loadClock.elapsedMilliseconds});
        } catch (e) {
          debugPrint('[T70] 각도 모델 초기화 실패(각도 없이 계속 진행): $e');
          EventLog.instance
              .log('model', {'name': 'angle', 'ok': false, 'err': '$e'});
          modelBroken = true;
        }
        // T98: 위치 모델도 마찬가지 — 실패하면 끝 규칙만 빠지고 각도로 동작한다.
        loadClock.reset();
        try {
          await _positionEstimator.init();
          EventLog.instance.log('model',
              {'name': 'pos', 'ok': true, 'dur': loadClock.elapsedMilliseconds});
        } catch (e) {
          debugPrint('[T98] 위치 모델 초기화 실패(끝 규칙 없이 계속 진행): $e');
          EventLog.instance
              .log('model', {'name': 'pos', 'ok': false, 'err': '$e'});
          modelBroken = true;
        }
        // T232: 차량 모델도 실패하면 차량 알림·장애물 진동만 빠지고 계속 진행한다.
        loadClock.reset();
        try {
          await _vehicleDetector.init();
          EventLog.instance.log('model',
              {'name': 'veh', 'ok': true, 'dur': loadClock.elapsedMilliseconds});
        } catch (e) {
          debugPrint('[T232] 차량 모델 초기화 실패(차량 알림·장애물 진동 없이 계속 진행): $e');
          EventLog.instance.log('model', {'name': 'veh', 'ok': false, 'err': '$e'});
          modelBroken = true;
        }
        // 감사 3: 모델을 여는 사이 화면이 닫혔으면 방금 만든 세션을 닫는다.
        if (!mounted) {
          _closeModels();
          return;
        }
        if (modelBroken) {
          await _feedback.announceError(_strings.modelCorruptedAnnouncement);
          if (!mounted) return;
        }

        setState(() => _statusLabel = _strings.connectingCamera);
        final debugSource = CameraScreen.debugFrameSource;
        if (debugSource != null) {
          // 재개 때 다시 들어오므로 이전 구독을 먼저 끊는다(이중 구독 방지).
          await _debugFrameSub?.cancel();
          if (!mounted) return;
          _debugFrameSub = debugSource().listen(_onFrame);
          EventLog.instance.log('camera', {'ok': true, 'debug': true});
          setState(() => _statusLabel = _strings.detecting);
          return;
        }
        final cameras = await availableCameras();
        if (!mounted) return;
        if (cameras.isEmpty) {
          EventLog.instance.log('error', {'where': 'camera', 'msg': 'no camera'});
          await _feedback.announceError(_strings.cameraNotFoundAnnouncement);
          if (mounted) {
            setState(() {
              _hasError = true;
              _statusLabel = _strings.cameraNotFoundLabel;
            });
          }
          return;
        }

        final back = cameras.firstWhere(
          (c) => c.lensDirection == CameraLensDirection.back,
          orElse: () => cameras.first,
        );

        // 감사 4: 이전 컨트롤러(앱 일시정지 때 닫기 시작한 것 포함)가 다 닫힌 뒤 연다.
        await _closingController;
        await _dropController();
        if (!mounted) return;
        _controller = CameraController(
          back,
          ResolutionPreset.medium,
          enableAudio: false,
          imageFormatGroup: ImageFormatGroup.yuv420,
        );

        await _controller!.initialize();
        // 감사 3: 여는 사이 화면이 닫혔으면 남기지 않고 닫는다.
        if (!mounted) {
          await _dropController();
          return;
        }
        await _controller!.lockCaptureOrientation();

        // T37 (low-light v1, investigation result): explicitly request auto
        // exposure. NOTE this is a documented no-op on the currently locked
        // Android implementation (camera_android_camerax 0.6.19+1 hardcodes
        // `ExposureMode.auto` at init — verified directly from that
        // package's source, `android_camera_camerax.dart:485`), so it
        // changes no runtime behavior today. Kept explicit rather than
        // relying on the implicit platform default, and as a defensive
        // no-op ahead of a future iOS build (T33, currently paused). A
        // real brightness-boosting change (e.g. a fixed positive
        // `setExposureOffset`) was investigated and deliberately NOT added:
        // it would apply to every frame (day and night alike, since this
        // package exposes no ambient-light reading to scope it to
        // low-light only), and the shipped model has not been validated
        // against any exposure shift — the same train/inference-mismatch
        // risk already found for other unvalidated preprocessing changes
        // (see docs/Tasks.md T1/T35). See docs/Tasks.md T37 for the full
        // investigation.
        try {
          await _controller!.setExposureMode(ExposureMode.auto);
        } catch (_) {
          // 일부 기기/플랫폼에서 노출 모드 변경이 지원되지 않을 수 있음 — 무시하고 계속 진행
        }

        // T117: 줌 범위만 읽는다(설정하지 않음). 못 읽는 기기면 '-'로 둔다.
        double? zoomMin;
        double? zoomMax;
        try {
          zoomMin = await _controller!.getMinZoomLevel();
          zoomMax = await _controller!.getMaxZoomLevel();
        } catch (_) {
          zoomMin = null;
          zoomMax = null;
        }

        if (!mounted) {
          await _dropController();
          return;
        }

        _zoomMin = zoomMin;
        _zoomMax = zoomMax;
        _backCameraCount = cameras
            .where((c) => c.lensDirection == CameraLensDirection.back)
            .length;
        // B안 ①(b): 카메라를 열 때마다(앱 재개 포함) 초광각을 다시 건다. 꺼져
        // 있으면 아무것도 하지 않는다(지금 동작).
        if (_ultraWideEnabled) await _applyUltraWide(true);
        if (!mounted) {
          await _dropController();
          return;
        }
        _streamSizeLogged = false;
        _controller!.startImageStream(_onFrame);
        // B안 ①(a): 릴리스 빌드에서 `Size` 문자열 보간이 "Instance of 'Size'"로
        // 찍혀(설계 §0-3) 숫자 폭·높이로 남긴다.
        final previewSize = _controller!.value.previewSize;
        EventLog.instance.log('camera', {
          'ok': true,
          'sensor': back.sensorOrientation,
          'pw': previewSize?.width,
          'ph': previewSize?.height,
          'zoomMin': zoomMin,
          'zoomMax': zoomMax,
          'cams': [
            for (final c in cameras) '${c.name}:${c.lensDirection.name}'
          ],
        });
        setState(() => _statusLabel = _strings.detecting);
      } on ModelIntegrityException catch (e) {
        await _dropController();
        EventLog.instance
            .log('error', {'where': 'model_integrity', 'msg': e.message});
        await _feedback.announceError(_strings.modelCorruptedAnnouncement);
        if (mounted) {
          setState(() {
            _hasError = true;
            _statusLabel = _strings.modelCorruptedLabel;
          });
        }
      } catch (e) {
        // 감사 4: initialize 실패 등 — 반쯤 연 컨트롤러를 닫고 비운다(재시도 때 덮어쓰지 않게).
        await _dropController();
        EventLog.instance.log('error', {'where': 'init', 'msg': '$e'});
        await _feedback.announceError(_strings.detectionErrorAnnouncement);
        if (mounted) {
          setState(() {
            _hasError = true;
            _statusLabel = _strings.detectionErrorLabel;
          });
        }
      }
    } finally {
      _isInitializing = false;
    }
  }

  /// 감사 4: 지금 컨트롤러를 떼어 닫는다. 닫기 실패는 무시(이미 오류 처리 중일 수 있다).
  Future<void> _dropController() async {
    final c = _controller;
    _controller = null;
    try {
      await c?.dispose();
    } catch (_) {}
  }

  /// 감사 3: 화면이 닫힌 뒤 끝난 init이 만든 세션을 닫는다(dispose는 이미 지나갔다).
  void _closeModels() {
    _vehicleDetector.dispose();
    _classifier.dispose();
    _angleEstimator.dispose();
    _positionEstimator.dispose();
  }

  // T37: manual, off-by-default flashlight/torch toggle — see docs/Tasks.md
  // T37 for why this (and not an automatic/always-on
  // torch or a preprocessing brightness correction) was chosen as the
  // safe, v1 low-light aid. Fire-and-forget from SettingsScreen, matching
  // this app's existing pattern for other in-session-only settings
  // (updateSpeechRate/updateVibrationDuration in feedback_service.dart):
  // on failure (e.g. device/camera has no torch), the state is silently
  // left unchanged rather than surfaced as an error, since this is a
  // best-effort convenience feature, not a safety-critical path.
  // T63: 배터리 절약 모드 전환 — 플러그인 호출이 없으므로 동기 setState뿐이다.
  // T64(사용자 스크린샷 지적, 2026-08-24): `CameraPreview`는 내부에서
  // `AspectRatio(aspectRatio: 1/controller.value.aspectRatio, ...)`로
  // 감싸여 있다(camera 0.11.2 lib/src/camera_preview.dart). `Positioned.fill`이
  // 주는 타이트한 제약 안에서도 AspectRatio는 스트레치가 아니라 "그 안에 들어가는
  // 가장 큰 사각형"을 고른다 — 화면 비율과 카메라 센서 비율이 다르면 레터/필러박스
  // 여백이 생긴다. 스크림(0.86 불투명도)이 그 위를 덮긴 하지만, 카메라 화소가
  // 실제로 있는 영역만 14%가 비쳐 보이고 여백은 배경색과 거의 같은 색이라 —
  // 사각형 경계가 도드라져 보였다("너무 형식적으로 끊겨 있다").
  //
  // 화면을 항상 꽉 채우도록(BoxFit.cover와 동일한 효과) 이미 아스펙트비로
  // 맞춰진 CameraPreview를 균일하게 확대한다. 유도:
  //   camAspect = 1 / controller.aspectRatio  (CameraPreview가 세로 모드에서
  //     실제로 쓰는 값 — 이 앱은 portraitUp으로 고정돼 있어 가로 분기는 타지 않는다)
  //   boxAspect = 박스 너비 / 높이
  //   camAspect >= boxAspect  -> 상하 레터박스 생김 -> scale = camAspect/boxAspect
  //   camAspect <  boxAspect  -> 좌우 필러박스 생김 -> scale = boxAspect/camAspect
  // 실기기로 시각 확인은 못 했다(이 환경엔 카메라 기기가 없다) — 계산 유도만
  // 검증했고, 실기기에서 잘림·확대가 과하지 않은지 확인이 필요하다.
  Widget _buildFullBleedPreview() {
    final controller = _controller;
    final debug = controller == null ? CameraScreen.debugPreview : null;
    if (controller == null && debug == null) return const SizedBox.shrink();
    final preview = debug == null
        ? CameraPreview(controller!)
        : AspectRatio(aspectRatio: debug.aspect, child: debug.child);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) {
          return preview;
        }
        final camAspect = debug?.aspect ?? 1 / controller!.value.aspectRatio;
        final boxAspect = constraints.maxWidth / constraints.maxHeight;
        final scale = camAspect >= boxAspect
            ? camAspect / boxAspect
            : boxAspect / camAspect;
        return ClipRect(
          child: Transform.scale(
            scale: scale,
            child: Center(child: preview),
          ),
        );
      },
    );
  }

  void _setPowerSaveMode(bool enabled) {
    EventLog.instance.log('set', {'key': 'powerSave', 'value': enabled});
    if (mounted) setState(() => _powerSaveMode = enabled);
  }

  Future<void> _setTorch(bool enabled) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    try {
      await _controller!
          .setFlashMode(enabled ? FlashMode.torch : FlashMode.off);
      EventLog.instance.log('set', {'key': 'torch', 'value': enabled});
      if (mounted) setState(() => _torchEnabled = enabled);
    } catch (_) {
      // 기기가 손전등 제어를 지원하지 않을 수 있음 — 상태 변경 없이 무시
    }
  }

  // T192: 본문에서 예외가 한 번 나도 다음 프레임을 계속 받는다(경고가 멈추지 않게).
  void _onFrame(CameraImage image) {
    if (_pausedForSettings) return;
    _frameGate.run(() => _processFrame(image),
        (e) => EventLog.instance.log('error', {'where': 'frame', 'msg': '$e'}));
  }

  /// G(사용자 결정 2026-11-24): 설정 화면에 들어가면 인식을 멈추고 보류·대기 중인
  /// 안내와 진동을 버린다. 나오면 [_resumeAfterSettings]가 말없이 다시 시작한다.
  void _pauseForSettings() {
    _pausedForSettings = true;
    EventLog.instance.log('pause', {'why': 'settings'});
    unawaited(_feedback.pauseGuidance());
    if (_vibModuleEnabled) _vibModule.sendStop('settings');
  }

  /// G: 재개 — 멈추기 전 각도·위치·상태가 이어져 엉뚱한 안내(예: 멈춘 사이 시간을
  /// 위 지속으로 세어 "건넜습니다")가 나오지 않게 카메라를 새로 열 때처럼 비우고,
  /// 직전 상태는 처음 켰을 때의 무판정으로 둔다. 음성은 내지 않는다.
  void _resumeAfterSettings() {
    if (!mounted) return;
    _angleSmoother.reset();
    _positionSmoother.reset();
    _edgeSide = 0;
    _stillOpposite.reset();
    _vehicleModeOff('resume');
    _floorSignal.reset('resume');
    _obstacleAlerter.reset();
    _obstacleBoxes.value = const [];
    _guidanceLabel = unjudgedGuidanceLabel;
    setState(() {
      _arrowStripeAngle = null;
      _smoothedPosition = null;
    });
    EventLog.instance.log('resume', {'why': 'settings'});
    _pausedForSettings = false;
  }

  void _processFrame(CameraImage image) {
    // B안 ①(a): 이미지 스트림의 실제 해상도는 카메라를 열 때마다 첫 프레임에서 한 번.
    if (!_streamSizeLogged) {
      _streamSizeLogged = true;
      EventLog.instance.log('camera.frame', {
        'iw': image.width,
        'ih': image.height,
        'fmt': image.format.group.name,
      });
    }
    // B안 ①(d): 프레임 저장(개발 설정, 기본 꺼짐). 1초에 1장, 평면 복사만 여기서.
    if (_frameSaveEnabled) {
      final rotations = _modelRotations;
      _frameSaver.maybeSave(image, DateTime.now(), onDone: (r) {
        EventLog.instance.log('frame', {
          'file': r.file,
          'ok': r.ok,
          'kb': r.bytes ~/ 1024,
          'dur': r.durMs,
          'del': r.deleted,
          'rot': rotations.upright,
          'crot': rotations.classifier,
          if (r.error != null) 'err': r.error,
        });
        if (mounted) setState(() {});
      });
    }

    final runsBefore = _classifier.runCount;
    final clsClock = Stopwatch()..start();
    final result = _classifier.processFrame(image,
        rotationDegrees: _modelRotations.classifier);
    if (_classifier.runCount != runsBefore) {
      // T106: 분류기가 실제로 돈 프레임만. ok=false면 임계값 미달(무판정 쪽).
      EventLog.instance.log('cls', {
        'best': _classifier.lastBestLabel,
        'conf': _classifier.lastBestConf,
        'ok': result != null,
        'probs': _classifier.lastProbs,
        'avg': _classifier.lastAvgProbs,
        'dur': clsClock.elapsedMilliseconds,
      });
      _feedback.noteClassifierBest(_classifier.lastBestLabel); // T202: 차도 보류 끝 판단용 원값
      // T235: 기준 미달이어도 평균 1등이 crossed면 끝 장면 힌트(CrossingHold 표).
      if (_classifier.lastBestLabel == 'crossed') {
        _crossingHold.noteCrossedBest(DateTime.now());
      }
      _crossingHold.noteCrossedRaw(
          _classifier.lastProbs![5], DateTime.now()); // T253: 5 = crossed
    }
    if (result != null) {
      // T138: 같은 설정이 켜져 있으면, 아직 건너지 않았는데(직전 상태가 위·hold가
      // 아님) 위가 나와도 발밑에 횡단보도가 적고 인도·점자블록이 보이면 approach로
      // 낮춘다(CurbFrontGate 표). 낮춘 approach는 아래 노면 확인을 그대로 거친다.
      // 0.6배·가로면 노면 확인처럼 쉰다(front_skip).
      final curb = _curbFrontGate.apply(result.label,
          current: _guidanceLabel,
          enabled: _crosswalkGateEnabled,
          now: DateTime.now(),
          ultraWide: _ultraWideEnabled,
          landscape: _mount != CameraMount.portrait);
      if (curb.skipWhy != null) {
        EventLog.instance.log('cwgate', {
          'act': 'front_skip',
          'why': curb.skipWhy,
          'from': result.label,
          'prev': _guidanceLabel,
        });
      }
      if (curb.dropped) {
        EventLog.instance.log('cwgate', {
          'act': 'front_drop',
          'from': result.label,
          'prev': _guidanceLabel,
          'fg': [for (final f in curb.samples) f.ground],
          'fc': [for (final f in curb.samples) f.crosswalk],
        });
      }
      // T253: 걷는 중이고 위 점수가 확실할 때만 건너기 시작 — 아니면 approach로
      // 낮춘다(CrossingStartGate 표). 이미 건너는 중이면 건드리지 않는다.
      final avg = _classifier.lastAvgProbs!; // 2~4 = front·left·right
      final startNow = DateTime.now();
      final startMotion = _feedback.motionAt(startNow);
      final start = _crossingStartGate.apply(curb.label,
          current: _guidanceLabel,
          score: avg[2] + avg[3] + avg[4],
          motion: startMotion,
          foot: startNow.difference(_footAt) <= const Duration(seconds: 2)
              ? _footCrosswalk
              : null,
          now: startNow);
      // T260: 시작했는데 가만히 서 있으면 아직 안 건넌 것 — approach로 되돌린다.
      final undo = _crossingStartGate.shouldUndo(
          current: _guidanceLabel, motion: startMotion, now: startNow);
      if (undo) {
        EventLog.instance.log('start.gate',
            {'act': 'undo', 'mot': startMotion, 'from': _guidanceLabel});
      }
      if (start.log != null) EventLog.instance.log('start.gate', start.log!);
      // T125: 노면 횡단보도 확인(개발, 기본 꺼짐) — approach인데 최근 노면 판정에
      // 횡단보도가 거의 없으면 none으로 낮춘다(CrosswalkSurfaceGate 표). 위(front·
      // left·right) 판정은 건드리지 않는다(T138 연석 확인이 낮춘 approach는 평가한다).
      // T126: 0.6배·가로면 노면 모델이 학습 조건 밖이라 쉰다(skip).
      final gate = _crosswalkGate.apply(start.label,
          enabled: _crosswalkGateEnabled,
          now: DateTime.now(),
          ultraWide: _ultraWideEnabled,
          landscape: _mount != CameraMount.portrait);
      if (gate.verdict != null) {
        EventLog.instance.log('cwgate', {
          'v': gate.verdict,
          if (gate.why != null) 'why': gate.why,
          'cw': gate.maxRatio,
          'n': gate.samples,
          'surf': _surfaceRunning,
        });
      }
      // T87: 방향은 각도 모델이 정한다 — 분류기 결과는 "없음/앞/위"로만 쓴다.
      // 여기서 정한 상태를 문구·화살표·음성·진동이 전부 공유한다.
      // 각도는 화살표와 같은 보정값(`_arrowStripeAngle`, 최대 10프레임 전).
      // T98: 끝이면 위치 규칙이 각도보다 앞선다(DirectionResolver 표).
      // T146: 끝이면 보정각 c = 각도 ± 20으로 판정한다(끝 판정 [_edgeSide]).
      final previousLabel = _guidanceLabel;
      // T174: 끝 규칙은 상태가 위·hold이고 진입 1.5초 뒤에만(그 밖에는 끝 아님).
      final edge = _gatedEdge(_edgeSide, previousLabel);
      // T176: 끝 규칙을 껐으면(edge.off) 위치 보정(0~±20)도 끈다.
      final shiftPos =
          DirectionResolver.shiftPosition(_smoothedPosition, edge.off);
      // T164 2단계: 복귀 효과음 뒤 8초 창이면 front → 이탈 진입은 |평활각| >= 20만.
      // T243: 진입 직후 각도가 아직 없으면 분류기 좌우 대신 front(각도 모델이 꺼졌으면 그대로).
      final entryLabel = _entryAngleWait.apply(
          previousLabel, gate.label, DateTime.now(),
          hasAngle: _arrowStripeAngle != null || !_angleEstimator.isReady);
      final resolvedRaw = DirectionResolver.resolve(
          entryLabel, _arrowStripeAngle,
          edgeSide: edge.side,
          position: shiftPos,
          previous: previousLabel,
          recheck: _feedback.recoveryRecheck
              .isActive(DateTime.now(), edgeSide: edge.side));
      // T130: 끝↔각도가 1초 안에 반대로 뒤집히면 직전 상태를 유지한다.
      final flip =
          _guardFlip(resolvedRaw, _smoothedPosition, _arrowStripeAngle);
      // T146 C: 서 있으면 반대 방향 전환을 늦춘다(T162 ②: 분류기 경로는 막기만).
      final still = _delayStillOpposite(flip.label, fromAngle: false);
      final resolved = still.label;
      // T103: 횡단보도 위에서 줄무늬가 사라지면(none/approach) 10초 동안
      // "횡단 중"으로 붙잡는다(CrossingHold 표). 그동안 방향 안내는 멈추고
      // alert도 부르지 않는다 — 각도·위치 갱신은 `_guidanceLabel`이 위가
      // 아니라서 스스로 멈춘다.
      // T260: 되돌릴 때는 직전 상태도 approach로 넘겨 hold로 붙잡지 않는다.
      final label = undo
          ? _crossingHold.apply('approach', 'approach', DateTime.now())
          : _crossingHold.apply(_guidanceLabel, resolved, DateTime.now());
      final footWaited = _crossingHold.footWaited;
      if (footWaited != null) {
        EventLog.instance.log('hold.end', {
          'why': 'foot_wait',
          'to': label,
          'wait_ms': footWaited.inMilliseconds,
        });
      }
      if (_crossingHold.endedByCrossedHint) {
        EventLog.instance.log('hold.end', {'why': 'crossed_hint', 'from': resolved});
      }
      if (_crossingHold.endedByCrossedRaw) {
        EventLog.instance.log('hold.end', {'why': 'crossed_raw', 'from': resolved});
      }
      // T118: 발밑이 인도라서 일찍 풀었으면 기록하고, 이어지는 crossed의
      // "건넜습니다"를 지키도록 알린다(A2). T140: 위가 6초 이상 이어졌으면
      // 이 프레임에서 바로 "건넜습니다"(`said`=요청함, 실제 재생은 `say` 줄).
      // T157 A: 위에서 걸은 시간이 6초 안 되면(서서 줄무늬를 봄) 말하지 않는다 —
      // `said`=최종 결정, `walk_ms`=걸은 위 시간, `still_ratio`=정지 비율.
      if (_crossingHold.releasedByGround) {
        final onDur = _crossingHold.releasedOnDuration;
        final said = _feedback.noteHoldReleasedByGround(DateTime.now(),
            holdStartedAt: _crossingHold.releasedHoldStartedAt,
            crossed: _crossingHold.releasedAfterLongCrossing,
            onDuration: onDur);
        final walk = _feedback.lastReleaseWalk;
        final stillRatio = _feedback.lastReleaseStillRatio;
        EventLog.instance.log('hold.end', {
          'why': 'ground',
          'to': label,
          'said': said,
          'dur': onDur == null ? null : onDur.inMilliseconds / 1000,
          if (walk != null) 'walk_ms': walk.inMilliseconds,
          if (stillRatio != null)
            'still_ratio': double.parse(stillRatio.toStringAsFixed(3)),
        });
      }
      // T102: 끝 규칙에서 나온 상태면 끝 전용 음성·화면 문구를 쓴다.
      // (hold는 위가 아니므로 isEdge가 false다.) T130: 뒤집힘을 막았으면 끝 안내를
      // 쓰지 않는다(막은 쪽이 끝 판정일 수 있다).
      final atEdge = !flip.held &&
          !still.held &&
          DirectionResolver.isEdge(label, edge.side);
      if (label != CrossingHold.holdLabel) {
        // T84: 강도 판정용 각도 — 화살표와 같은 보정값을 넘긴다.
        final alertAngle = _alertAngle(_arrowStripeAngle, shiftPos,
            edgeSide: edge.side, flipHeld: flip.held, stillHeld: still.held);
        _feedback.alert(label, result.confidence,
            angleDegrees: alertAngle,
            levelAngleDegrees:
                DirectionResolver.stageAngle(_arrowStripeAngle, alertAngle),
            smoothedAngleDegrees: _arrowStripeAngle,
            atEdge: atEdge,
            edgeSteerClass: DirectionResolver.edgeSteerClass(edge.side),
            edgeOff: edge.off);
      } else {
        // T142: hold는 alert를 부르지 않는다 — 같은 방향 반복 진동을 바로 멈춘다.
        _feedback.stopDirectionVibration('hold');
      }
      if (mounted) {
        setState(() {
          _statusLabel = _labelText[label] ?? label;
          _atEdge = atEdge;
          // 신뢰도는 분류기가 낸 값 그대로다 — 방향은 각도가 정하므로 이
          // 숫자는 "횡단보도 위/앞/없음" 판정에 대한 확신이다.
          _confidence = result.confidence;
          _lastResultAt = DateTime.now();
          _noCall = false;
        });
        _guidanceLabel = label;
      }
    }

    _updateAngleEstimate(image);
    _updatePositionEstimate(image);
    _updateSurfaceGuidance(image);
    _updateVehicle(image);
    _updateFloorSignal(image);
    _logStateIfChanged();
    _hideGroundPathOnRed(image);
    _updateGroundPath();
  }

  void _setObstacleAlertEnabled(bool enabled) {
    EventLog.instance.log('set', {'key': 'obstacle', 'value': enabled});
    _obstacleAlerter.reset();
    _obstacleBoxes.value = const [];
    if (mounted) setState(() => _obstacleAlertEnabled = enabled);
  }

  /// T233: 가까운 사람·낮은 장애물이면 진동(걷는 내내, 횡단보도 상태와 무관).
  /// 상자는 [_updateVehicle]의 검출 결과를 같이 쓴다(모델을 따로 돌리지 않음).
  void _handleObstacles(VehicleDetection d, DateTime now,
      {required bool quiet}) {
    final boxes = obstacleBoxesOf(d.boxes, d.people, d.obstacles);
    _obstacleBoxes.value = boxes;
    final summary = _obstacleSummary.add(d.totalMs, d.infMs, d.preMs, now);
    if (summary != null) EventLog.instance.log('obs.inf', summary);
    if (quiet) return;
    // T252: 0.6배·가로 장착은 화각·방향이 달라 앞길 판정을 하지 않는다.
    final up = _ultraWideEnabled || _mount != CameraMount.portrait
        ? null
        : _phoneUp;
    final alert =
        _obstacleAlerter.pick(boxes, now, still: _isStillNow, up: up);
    final passed = _obstacleAlerter.passed;
    if (passed != null) {
      EventLog.instance.log('obs.pass', {
        'kind': obstacleClassNames[passed.alert.cls],
        'side': passed.alert.side,
        'h': double.parse(passed.alert.h.toStringAsFixed(3)),
        'off': double.parse(passed.offM.toStringAsFixed(2)),
      });
    }
    if (alert == null || !_feedback.obstacleAlert()) return;
    _obstacleAlerter.commit(alert, now);
    EventLog.instance.log('obs.alert', {
      'kind': obstacleClassNames[alert.cls],
      'side': alert.side,
      'h': double.parse(alert.h.toStringAsFixed(3)),
      's': double.parse(alert.score.toStringAsFixed(2)),
    });
  }

  void _setVehicleAlertEnabled(bool enabled) {
    EventLog.instance.log('set', {'key': 'vehicle', 'value': enabled});
    if (!enabled) _vehicleModeOff('setting');
    if (mounted) setState(() => _vehicleAlertEnabled = enabled);
  }

  /// T256: 바닥 신호등 색 안내(실험, 기본 꺼짐).
  final FloorSignal _floorSignal = FloorSignal(log: EventLog.instance.log);

  void _setFloorSignalEnabled(bool enabled) {
    EventLog.instance.log('set', {'key': 'floorSignal', 'value': enabled});
    _floorSignal.enabled = enabled;
    if (!enabled) _feedback.cancelSignal('setting');
    if (mounted) setState(() {});
  }

  /// T256: '앞에 횡단보도'일 때만 바닥 신호등 색을 보고, 새로 확정된 색을 말하게 한다.
  /// 화면 표시·진동·횡단 판정에는 쓰지 않는다.
  static bool _isYuv420(CameraImage image) =>
      image.format.group == ImageFormatGroup.yuv420 && image.planes.length >= 3;

  FloorGrid? _floorGrid(CameraImage image) => FloorGrid.fromYuv(
      width: image.width,
      height: image.height,
      y: image.planes[0].bytes,
      u: image.planes[1].bytes,
      v: image.planes[2].bytes,
      yStride: image.planes[0].bytesPerRow,
      uvStride: image.planes[1].bytesPerRow,
      uvPixelStride: image.planes[1].bytesPerPixel ?? 1,
      rotation: _modelRotations.upright);

  DateTime? _groundRedCheckedAt;

  /// 바닥 길을 그리는 동안 빨간 바닥 신호등이 보이면 길을 지운다. 색을 말하는 설정·상태와
  /// 따로 본다 — 길은 앱이 횡단보도를 못 알아본 때에만 그려지고, 그때 색 안내는 쉬고 있다.
  void _hideGroundPathOnRed(CameraImage image) {
    if (!_groundPathRunning || !_isYuv420(image)) return;
    final now = DateTime.now();
    final last = _groundRedCheckedAt;
    if (last != null &&
        now.difference(last).inMilliseconds < FloorSignal.intervalMs) {
      return;
    }
    _groundRedCheckedAt = now;
    final grid = _floorGrid(image);
    if (grid != null && judgeFloorSignal(grid).color == 'R') {
      _groundHud.seeRed(now);
    }
  }

  void _updateFloorSignal(CameraImage image) {
    if (!_floorSignal.enabled) return;
    final now = DateTime.now();
    final wasOpen = _floorSignal.isOpen;
    final cue = _floorSignal.update(
        _noCall ? 'nocall' : _guidanceLabel, // 무판정이면 보지 않는다
        now,
        () => _floorGrid(image),
        // 측정 조건 밖(화각·방향)이거나 읽을 수 없는 형식이면 판정하지 않는다.
        blocked: _ultraWideEnabled
            ? 'ultrawide'
            : _mount != CameraMount.portrait
                ? 'landscape'
                : _isYuv420(image)
                    ? null
                    : 'format');
    if (wasOpen && !_floorSignal.isOpen) _feedback.cancelSignal('state');
    if (cue == null) return;
    _feedback.announceSignal(
        red: cue.color == 'R',
        text: () {
          final at = DateTime.now();
          if (!_floorSignal.isCurrent(cue, at)) return null;
          if (cue.color == 'R') return _strings.floorSignalRedMessage;
          return cue.changed &&
                  at.millisecondsSinceEpoch - cue.at <= FloorSignal.changedMs
              ? _strings.floorSignalChangedGreenMessage
              : _strings.floorSignalGreenMessage;
        },
        dropped: () => _floorSignal.unsaid(cue));
  }

  /// T232: 차량 파악 모드를 끄고 추적 상태를 비운다. 켜져 있었으면 `veh.mode`를 남긴다.
  void _vehicleModeOff(String why) {
    final change = _vehicleMode.off(why);
    if (change != null) EventLog.instance.log('veh.mode', change);
    _vehicleApproach.reset();
  }

  /// T232: 차량 검출 → 다가옴 판정 → 알림. 다가옴 판정은 차량 파악 모드([VehicleMode] —
  /// 횡단보도 상태가 된 뒤, 벗어나고 10초·걷는 중 3초까지)에서만 한다. 검출기는 그 모드이거나
  /// 장애물 진동([_handleObstacles])이 켜져 있으면 돈다. 처리 프레임 5개 중 2번째(1·6)에
  /// 건다 — 분류기(0·5)·각도(3)·위치(7)·노면(9)과 겹치지 않게. 모델은 다른 isolate에서
  /// 돌고, 아직 돌고 있으면 이번 차례는 건너뛴다.
  void _updateVehicle(CameraImage image) {
    if (!_vehicleDetector.isReady) return;
    if (_vehicleAlertEnabled) {
      final change = _vehicleMode.update(_guidanceLabel, DateTime.now(),
          walking: !_isStillNow);
      if (change != null) {
        EventLog.instance.log('veh.mode', change);
        if (change['on'] == false) _vehicleApproach.reset();
      }
    }
    final vehicleOn = _vehicleAlertEnabled && _vehicleMode.active;
    // T246: 노면 길 표시도 사람·차 상자를 쓴다(가려진 곳을 안 그리려고).
    final groundOn = _groundPathRunning;
    if (!vehicleOn && !_obstacleAlertEnabled && !groundOn) return;
    _vehicleFrameCount++;
    if (_vehicleFrameCount % 5 != 1 || _vehicleDetector.busy) return;
    // shortcut: 가로 장착(개발 설정)도 세로 시야각을 쓴다 — 가로 장착을 다시 쓰면 긴 변 시야각으로.
    final hfov = _ultraWideEnabled
        ? VehicleApproach.hfovUltraWide
        : VehicleApproach.hfovNormal;
    final groundPose =
        groundOn ? _groundHud.poseNow(_uprightAspect(image)) : null;
    unawaited(_vehicleDetector
        .detect(image, _modelRotations.upright)
        .then((d) {
      if (d == null || !mounted || _pausedForSettings) return;
      final now = DateTime.now();
      if (groundPose != null) {
        _groundHud.setBoxes([...d.boxes, ...d.people], groundPose, now);
      }
      // 차량 알림이 먼저 — 냈으면 이번 결과로는 장애물 진동을 내지 않는다(더 낮은 순위).
      final vehicleFired = _vehicleAlertEnabled &&
          _vehicleMode.active &&
          _handleVehicles(d, now, hfov);
      if (_obstacleAlertEnabled) _handleObstacles(d, now, quiet: vehicleFired);
    }, onError: (Object e) {
      EventLog.instance.log('error', {'where': 'vehicle', 'msg': '$e'});
    }));
  }

  /// 알림을 냈으면 true.
  bool _handleVehicles(VehicleDetection d, DateTime now, double hfov) {
    final summary =
        _vehicleSummary.add(d.boxes, d.totalMs, d.infMs, d.preMs, now);
    if (summary != null) EventLog.instance.log('veh', summary);
    final state = _guidanceLabel;
    final alert = _vehicleApproach.update(d.boxes, now,
        gate: true, hfovDeg: hfov, walking: !_isStillNow);
    if (alert == null) return false;
    EventLog.instance.log('veh.alert', {
      'kind': alert.kind.name,
      'clock': alert.clock,
      'ar': double.parse(alert.areaRatio.toStringAsFixed(2)),
      'hr': double.parse(alert.heightGrow.toStringAsFixed(2)),
      'walk': !_isStillNow,
      'h': double.parse(alert.heightRatio.toStringAsFixed(3)),
      'st': state,
    });
    unawaited(_feedback.vehicleAlert(alert.kind, alert.clock));
    return true;
  }

  // T106: 화면 상태(`_fieldState`)가 바뀔 때만 한 줄 남긴다.
  String? _loggedState;
  void _logStateIfChanged() {
    final s = _fieldState;
    if (s == _loggedState) return;
    EventLog.instance.log('state', {
      'from': _loggedState,
      'to': s,
      'edge': _atEdge,
      'conf': _confidence,
    });
    _loggedState = s;
  }

  // T104: 노면 안내(실험, 설정에서 켬 — 기본 꺼짐). 판정표는
  // `docs/SurfaceGuidance.md`, 로직은 `SurfaceGuide`. 분할은 처리 프레임 10개 중
  // 9번째에 돈다 — 분류기(0·5)·각도(3)·위치(7)와 겹치지 않게.
  final SurfaceEstimator _surfaceEstimator = SurfaceEstimator();
  final SurfaceGuide _surfaceGuide = SurfaceGuide();
  bool _surfaceEnabled = false;
  int _surfaceFrameCount = 0;
  SurfaceFeatures? _lastSurface;

  // T117: 카메라를 열 때 읽은 줌 범위와 후면 카메라 수(확인용, 판정에 안 씀).
  double? _zoomMin;
  double? _zoomMax;
  int _backCameraCount = 0;

  // B안 ①: 데이터 수집용 개발 설정(`dev_capture.dart`, 설계
  // `train/phone_ultrawide/design.md`). 셋 다 기본 꺼짐·세션 한정.
  bool _ultraWideEnabled = false;
  ZoomApplyStatus _zoomStatus = ZoomApplyStatus.off;
  double? _zoomTarget;
  CameraMount _mount = CameraMount.portrait;
  bool _frameSaveEnabled = false;
  final FrameSaver _frameSaver = FrameSaver();
  bool _streamSizeLogged = false;

  // T153: BLE 좌우 진동 모듈(개발, 기본 꺼짐·세션 한정). 켜면
  // [FeedbackService.attachVibModule]로 붙이고 연결을 시작하고, 끄면 떼고 끊는다.
  // 컨트롤러는 처음 쓸 때 만든다(플러그인은 연결을 시작할 때만 부른다) — 설정 화면이
  // 켜기 전부터 같은 연결 상태를 듣게 하려고 화면 수명 동안 하나를 쓴다.
  late final VibModuleController _vibModule =
      VibModuleController(UniversalBleVibTransport());
  bool _vibModuleEnabled = false;
  bool _vibModuleWithPhone = false;
  int _vibModuleStrength = VibModuleProtocol.defaultStrength;

  // T129: 촉각 악보(개발, 기본 꺼짐). 켜면 EventLog와 같은 사건을 받아 디버그
  // 상자 안에 시간축으로 그린다. 끄면 구독을 풀어 비용이 없다.
  bool _scoreEnabled = false;
  final ScoreTimeline _score = ScoreTimeline();

  void _setScoreEnabled(bool enabled) {
    EventLog.instance.log('set', {'key': 'score', 'value': enabled});
    if (enabled) {
      _score.attach(EventLog.instance);
    } else {
      _score.detach(EventLog.instance);
      _score.clear();
    }
    if (mounted) setState(() => _scoreEnabled = enabled);
  }

  /// 모델별 입력 회전. 세로(기본)면 각도·위치·노면 = 센서 회전, 분류기 = 0으로
  /// 지금과 같다.
  CameraMountRotations get _modelRotations => CameraMountRotations.of(
      _mount, _controller?.description.sensorOrientation ?? 90);

  /// 초광각(0.6배)을 걸거나(켬) 1배로 되돌린다(끔, [atInit]이면 건너뜀).
  /// 플러그인은 줌 실패를 예외 없이 에러 스트림으로만 보낸다
  /// (`camera_android_camerax` 0.6.19+1 `android_camera_camerax.dart:885-895`)
  /// — 그 스트림을 잠깐 들어 실패를 잡는다. 조용히 1배로 돌지 않게 기록과
  /// 디버그 박스에 남긴다(설계 금지 1번).
  Future<void> _applyUltraWide(bool atInit) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (!_ultraWideEnabled) {
      if (atInit) return;
      final err = await _setZoomChecked(controller, 1.0);
      EventLog.instance.log('zoomSet', {
        'req': 1.0,
        'ok': err == null,
        if (err != null) 'err': err,
      });
      if (mounted) {
        setState(() {
          _zoomStatus = ZoomApplyStatus.off;
          _zoomTarget = null;
        });
      }
      return;
    }
    final target = ultraWideZoomTarget(_zoomMin);
    if (target == null) {
      EventLog.instance.log('zoomSet', {
        'req': ultraWideZoom,
        'ok': false,
        'why': 'unsupported',
        'zoomMin': _zoomMin,
      });
      if (mounted) {
        setState(() {
          _zoomStatus = ZoomApplyStatus.unsupported;
          _zoomTarget = null;
        });
      }
      return;
    }
    final err = await _setZoomChecked(controller, target);
    EventLog.instance.log('zoomSet', {
      'req': target,
      'ok': err == null,
      'zoomMin': _zoomMin,
      if (err != null) 'err': err,
    });
    if (mounted) {
      setState(() {
        _zoomStatus =
            err == null ? ZoomApplyStatus.applied : ZoomApplyStatus.failed;
        _zoomTarget = target;
      });
    }
  }

  /// 줌을 걸고, 예외나 그 사이 에러 스트림 이벤트가 있으면 그 내용을 돌려준다.
  /// 플러그인은 에러를 `setZoomLevel`이 끝나기 전에 넣지만 스트림 전달은 비동기라
  /// 300ms 더 듣는다(초광각 설정을 켰을 때만 드는 지연).
  Future<String?> _setZoomChecked(
      CameraController controller, double zoom) async {
    String? err;
    StreamSubscription<Object>? sub;
    try {
      sub = CameraPlatform.instance
          .onCameraError(controller.cameraId)
          .listen((e) => err ??= e.description);
    } catch (e) {
      err = 'error stream: $e';
    }
    try {
      await controller.setZoomLevel(zoom);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    } catch (e) {
      err ??= '$e';
    } finally {
      await sub?.cancel();
    }
    return err;
  }

  Future<void> _setUltraWideEnabled(bool enabled) async {
    EventLog.instance.log('set', {'key': 'ultraWide', 'value': enabled});
    if (mounted) setState(() => _ultraWideEnabled = enabled);
    await _applyUltraWide(false);
  }

  /// T153: 진동 모듈 연결(개발) 켬·끔.
  Future<void> _setVibModuleEnabled(bool enabled) async {
    EventLog.instance.log('set', {'key': 'vibModule', 'value': enabled});
    if (enabled == _vibModuleEnabled) return;
    _vibModuleEnabled = enabled;
    if (enabled) {
      _vibModule.strength = _vibModuleStrength;
      _feedback.vibModuleWithPhone = _vibModuleWithPhone;
      _feedback.attachVibModule(_vibModule);
      await _vibModule.start();
    } else {
      _feedback.attachVibModule(null);
      await _vibModule.stop();
    }
  }

  void _setVibModuleWithPhone(bool value) {
    EventLog.instance.log('set', {'key': 'vibModuleWithPhone', 'value': value});
    _vibModuleWithPhone = value;
    _feedback.vibModuleWithPhone = value;
  }

  void _setVibModuleStrength(int value) {
    EventLog.instance.log('set', {'key': 'vibModuleStrength', 'value': value});
    _vibModuleStrength = value;
    _vibModule.strength = value;
  }

  /// T153: 착용 시험 — 앱 방향 진동 1번과 같은 길이로 한쪽(또는 양쪽)만 울린다.
  /// 연결이 아니면 보내지 않고 `ble.test`에 ok=false를 남긴다.
  void _vibModuleTest(String kind) {
    final sent = _vibModuleEnabled &&
        _vibModule.send(kind, <int>[0, VibrationPolicy.directionPulseMs],
            src: 'test');
    if (!sent) EventLog.instance.log('ble.test', {'kind': kind, 'ok': false});
  }

  void _setCameraMount(CameraMount mount) {
    if (mount == _mount) return;
    final r = CameraMountRotations.of(
        mount, _controller?.description.sensorOrientation ?? 90);
    EventLog.instance.log('set', {
      'key': 'mount',
      'value': mount.name,
      'rot': r.upright,
      'crot': r.classifier,
    });
    // 방향이 바뀌면 이전 방향으로 잰 각도·위치는 뜻이 없다.
    _angleSmoother.reset();
    _positionSmoother.reset();
    _edgeSide = 0;
    _stillOpposite.reset();
    if (mounted) {
      setState(() {
        _mount = mount;
        _arrowStripeAngle = null;
        _smoothedPosition = null;
      });
    }
  }

  Future<void> _setFrameSaveEnabled(bool enabled) async {
    EventLog.instance.log('set', {'key': 'frameSave', 'value': enabled});
    if (enabled) {
      try {
        await _frameSaver.start(DateTime.now());
        EventLog.instance.log('frame.start', {
          'dir': _frameSaver.sessionDir?.path.split(RegExp(r'[\\/]')).last,
          'mb': _frameSaver.totalBytes ~/ (1024 * 1024),
        });
      } catch (e) {
        EventLog.instance.log('frame.start', {'err': '$e'});
        _frameSaver.lastError = '$e';
        if (mounted) setState(() {});
        return;
      }
    } else {
      _frameSaver.stop();
    }
    if (mounted) setState(() => _frameSaveEnabled = enabled);
  }

  // T135: 공유 창 결과가 success였던 기록 파일·프레임 묶음(앱 폴더에 기억).
  final SentRegistry _sentRegistry = SentRegistry();

  /// T135: 골라 보내기 화면을 띄우고 고른 줄만 돌려받는다(뒤로 가면 null).
  Future<Set<String>?> _pickToShare(String title, List<ShareItem> items,
      {bool frames = false}) async {
    if (!mounted) return null;
    return Navigator.of(context).push<Set<String>>(MaterialPageRoute(
      builder: (_) => SharePickerScreen(
          strings: _strings, title: title, items: items, frames: frames),
    ));
  }

  /// 저장 프레임을 공유 창으로 넘긴다. T135: 묶음(세션 폴더) 단위로 고른다.
  Future<String?> _shareFrames() => pickAndShare(
        load: () async => frameItems(
            await _frameSaver.sessionFiles(), await _sentRegistry.load(),
            relative: _sentRegistry.relative),
        pick: (items) =>
            _pickToShare(_strings.sharePickFramesTitle, items, frames: true),
        share: (files) async {
          try {
            final result = await SharePlus.instance.share(ShareParams(
              files: [
                for (final f in files) XFile(f.path, mimeType: 'image/jpeg')
              ],
              subject: 'crosswalk frames $buildShaShort',
            ));
            EventLog.instance.log('frame.share',
                {'files': files.length, 'status': result.status.name});
            return result.status;
          } catch (e) {
            EventLog.instance
                .log('frame.share', {'files': files.length, 'err': '$e'});
            rethrow;
          }
        },
        registry: _sentRegistry,
        emptyMessage: _strings.settingsFrameShareEmpty,
        failedMessage: _strings.settingsFrameShareFailed,
      );

  // T105: 주의 구역 안내(실험, 별도 스위치 — 사용자 확정 Q4). 같은 분할 결과를 쓴다.
  // 판정표는 `docs/CautionGuidance.md`, 로직은 `CautionGuide`.
  final CautionGuide _cautionGuide = CautionGuide();
  bool _cautionEnabled = false;

  // T125: 노면 횡단보도 확인(개발, 시험용 앱은 기본 켬). 노면 판정(위 두 스위치 중 하나가
  // 켜졌을 때만 돎)의 화면 전체 횡단보도 비율을 받아 approach를 거른다. 이 설정
  // 때문에 노면 모델을 따로 켜지는 않는다 — 꺼져 있으면 기록에 `na`만 남긴다.
  final CrosswalkSurfaceGate _crosswalkGate = CrosswalkSurfaceGate();
  final CurbFrontGate _curbFrontGate = CurbFrontGate();
  final CrossingStartGate _crossingStartGate = CrossingStartGate();
  double? _footCrosswalk;
  DateTime _footAt = DateTime(0);
  bool _crosswalkGateEnabled = true; // T283: 시험용 앱에서 기본 켬

  bool get _surfaceRunning =>
      (_surfaceEnabled || _cautionEnabled) && _surfaceEstimator.isReady;

  void _setCrosswalkGateEnabled(bool enabled) {
    EventLog.instance.log('set', {'key': 'cwGate', 'value': enabled});
    if (mounted) setState(() => _crosswalkGateEnabled = enabled);
  }

  // T246: 카메라 노면 위 길 표시(실험, 설정에서 켬 — 기본 꺼짐). 길 안내 중이고
  // 횡단보도 안내가 없을 때만 돈다 — 횡단보도 안내에는 관여하지 않는다.
  final GroundHud _groundHud = GroundHud();
  bool _groundPathEnabled = false;

  /// 스위치의 마지막 값 — 모델을 여는 사이 다시 끄면 켜지 않는다.
  bool _groundPathWanted = false;

  /// 이번 프레임의 노면 로짓과 찍은 순간의 자세, 그때까지 걸린 ms.
  ({List logits, GroundPose pose, int ms})? _groundPending;
  StreamSubscription<GyroscopeEvent>? _gyroSub;

  /// `hud` 기록: 마지막으로 남긴 상태와 때, 그 뒤로 돈 횟수와 가장 오래 걸린 ms.
  ({String? why, DateTime at})? _hudLogged;
  int _hudRuns = 0, _hudMaxMs = 0, _hudHeld = 0;

  /// 횡단보도 화면·안내와 겹치지 않는 상태인가(노면 안내의 상태 게이트와 같다).
  bool get _groundPathAllowed =>
      _fieldState == 'none' || _fieldState == 'crossed';

  /// 화면에 띠를 올릴 조건. 0.6배·가로는 노면 모델이 학습 조건 밖이고 화각도 모른다.
  bool get _groundPathShown =>
      _groundPathEnabled &&
      !_powerSaveMode &&
      !_ultraWideEnabled &&
      _mount == CameraMount.portrait;

  bool get _groundPathRunning =>
      _groundPathShown &&
      _groundPathAllowed &&
      _surfaceEstimator.isReady &&
      WalkInfoService.instance.routeFix != null;

  /// 똑바로 세운 화면의 가로/세로.
  double _uprightAspect(CameraImage image) {
    final d = AngleEstimator.displaySize(
        _modelRotations.upright, image.width, image.height);
    return d[0] / d[1];
  }

  GroundFrame? _nextGroundFrame(DateTime now, double frameAspect) {
    if (_pausedForSettings) return null;
    final fix = WalkInfoService.instance.routeFix;
    if (fix == null) {
      _groundHud.clear();
      return null;
    }
    _groundHud.setFix(fix.geo, fix.me, fix.acc, fix.speed, fix.at);
    final f = _groundHud.frame(now, frameAspect,
        still: _isStillNow, allowed: _groundPathAllowed);
    if (_groundPathAllowed) _logHud(now);
    return f;
  }

  /// 이번 프레임의 노면 결과로 길을 다시 정한다. 횡단보도·차량 처리가 모두 끝난 뒤에
  /// 부르고, 여기서 난 오류는 그쪽으로 새지 않는다.
  void _updateGroundPath() {
    // T268: 길·위치는 그리는 쪽([_nextGroundFrame])에서만 넣어, 미리보기가 없는 게임에서는
    // 계산이 한 번도 돌지 않았다(게임 12/30 hud 0줄). 카메라가 없으면 여기서 부른다.
    if (_controller == null && _groundPathShown) {
      _nextGroundFrame(
          DateTime.now(), _groundPending?.pose.frameAspect ?? 0.75);
    }
    final pending = _groundPending;
    if (pending == null) return;
    _groundPending = null;
    final clock = Stopwatch()..start();
    try {
      _groundHud.onMask(GroundMask.fromLogits(pending.logits, pending.pose),
          DateTime.now(),
          still: _isStillNow);
    } catch (e) {
      EventLog.instance.log('error', {'where': 'ground', 'msg': '$e'});
    }
    _hudRuns++;
    if (_groundHud.holdWhy != null) _hudHeld++;
    _hudMaxMs = math.max(_hudMaxMs, pending.ms + clock.elapsedMilliseconds);
  }

  /// 보이고 숨는 것이 바뀔 때, 그리고 5초마다 한 줄.
  void _logHud(DateTime now) {
    final why = _groundHud.hideWhy;
    final last = _hudLogged;
    if (last != null &&
        last.why == why &&
        now.difference(last.at).inSeconds < 5) {
      return;
    }
    _hudLogged = (why: why, at: now);
    EventLog.instance.log('hud', {
      'on': why == null,
      if (why != null) 'why': why,
      'clash': double.parse(_groundHud.clash.toStringAsFixed(2)),
      'n': _hudRuns,
      'ms': _hudMaxMs,
      if (_hudHeld > 0) 'held': _hudHeld,
      if (_groundHud.compassSpread case final sp?) 'sp': sp.round(),
      ..._groundHud.debugAim,
    });
    _hudRuns = 0;
    _hudHeld = 0;
    _hudMaxMs = 0;
  }

  Future<void> _setGroundPathEnabled(bool enabled) async {
    EventLog.instance.log('set', {'key': 'groundPath', 'value': enabled});
    _groundPathWanted = enabled;
    if (enabled && !_surfaceEstimator.isReady) {
      final loadClock = Stopwatch()..start();
      try {
        await _surfaceEstimator.init();
        EventLog.instance.log('model', {
          'name': 'surface',
          'ok': true,
          'dur': loadClock.elapsedMilliseconds,
        });
      } catch (e) {
        debugPrint('[T246] 노면 모델 초기화 실패: $e');
        EventLog.instance
            .log('model', {'name': 'surface', 'ok': false, 'err': '$e'});
        return;
      }
      if (!mounted || !_groundPathWanted) return;
    }
    _groundHud.clear();
    _hudLogged = null;
    unawaited(_gyroSub?.cancel());
    _gyroSub = null;
    WalkInfoService.instance.onCompass = enabled ? _groundHud.addCompass : null;
    if (enabled) {
      _gyroSub = gyroscopeEventStream(samplingPeriod: SensorInterval.gameInterval)
          .listen((e) => _groundHud.addGyro(e.x, e.y, e.z, DateTime.now()),
              onError: (Object _) {}); // 자이로가 없으면 몸을 돌리는 동안 숨는다.
    }
    if (mounted) setState(() => _groundPathEnabled = enabled);
  }

  void _updateSurfaceGuidance(CameraImage image) {
    final groundOn = _groundPathRunning;
    if (!_surfaceRunning && !groundOn) return;
    _surfaceFrameCount++;
    if (_surfaceFrameCount % 10 != 9) return;
    final rot = _modelRotations.upright;
    final surfClock = Stopwatch()..start();
    final groundPose =
        groundOn ? _groundHud.poseNow(_uprightAspect(image)) : null;
    final f = _surfaceEstimator.estimate(image, rot,
        onLogits: groundPose == null
            ? null
            : (l) => _groundPending = (
                  logits: l,
                  pose: groundPose,
                  ms: surfClock.elapsedMilliseconds
                ));
    // T246: 길 표시만 켰으면 여기까지 — 아래 확인·안내는 종전 설정에서만 돈다.
    if (!_surfaceRunning) return;
    if (f == null) {
      EventLog.instance.log('surf', {'ok': false, 'dur': surfClock.elapsedMilliseconds});
      return;
    }
    _crosswalkGate.note(f.crosswalkAll, DateTime.now());
    _feedback.noteFrontCrosswalk(f.front.crosswalk, DateTime.now(),
        left: f.left.crosswalk, right: f.right.crosswalk); // T277·T278
    _feedback.noteFarCrosswalk(
        f.crosswalkAll, f.crosswalkX, f.front.crosswalk); // T282
    // T138: 발밑(맨 아래 1/6 줄) 비율 — 연석 위 오판 확인(CurbFrontGate 표).
    final foot = _surfaceEstimator.lastFoot;
    if (foot != null) {
      _curbFrontGate.note(foot, DateTime.now());
      _footCrosswalk = foot.crosswalk; // T280
      _footAt = DateTime.now();
      _crossingHold.noteFoot(foot.ground, DateTime.now()); // T262
    }
    // T118: hold 중이면 발밑(앞 구역)이 인도·점자블록인지 센다(CrossingHold 표).
    _crossingHold.noteGround(f.front.sidewalk + f.front.linear + f.front.dot);
    // T106: 세 칸의 비율 — 순서 [인도, 차도, 선형, 점형] (docs/EventLog.md).
    // T105: 뒤에 [맨홀·그레이팅, 가로수 구역, 계단]을 붙인다(앞 4개 순서는 그대로).
    // T125: 맨 뒤에 [횡단보도]를 붙이고, 화면 전체 횡단보도 비율은 `cw`로 남긴다.
    List<double> ratios(SurfaceRegion r) => [
          r.sidewalk,
          r.road,
          r.linear,
          r.dot,
          r.manholeGrating,
          r.treeZone,
          r.stairs,
          r.crosswalk,
        ];
    EventLog.instance.log('surf', {
      'ok': true,
      'L': ratios(f.left),
      'F': ratios(f.front),
      'R': ratios(f.right),
      'cw': f.crosswalkAll,
      'cwx': f.crosswalkX,
      // T138: 발밑(맨 아래 1/6 줄, 전체 폭) [인도+선형+점형, 횡단보도] 비율.
      if (foot != null) 'foot': [foot.ground, foot.crosswalk],
      'st': _fieldState,
      'dur': surfClock.elapsedMilliseconds,
    });
    // 상태 게이트(판정표 §2): none/crossed에서만 말한다. 무판정·오류·횡단보도
    // 위·hold·approach면 SurfaceGuide가 상태를 비우고 아무것도 내지 않는다.
    final now = DateTime.now();
    final events = _surfaceEnabled
        ? _surfaceGuide.update(f, _fieldState, now)
        : const <SurfaceEvent>[];
    if (events.isNotEmpty) {
      EventLog.instance.log('surf.ev',
          {'names': [for (final e in events) e.name], 'st': _fieldState});
    }
    if (events.isNotEmpty) unawaited(_feedback.surfaceAlert(events));
    // T105: 주의 구역(C). 같은 판정에서 노면 안내(B)가 났으면 C는 말하지 않는다(C3).
    if (_cautionEnabled) {
      final cautions = _cautionGuide.update(f, _fieldState, now,
          surfaceEventFired: events.isNotEmpty);
      if (cautions.isNotEmpty) {
        EventLog.instance.log('caut.ev',
            {'names': [for (final e in cautions) e.name], 'st': _fieldState});
        unawaited(_feedback.cautionAlert(cautions));
      }
    }
    if (mounted) setState(() => _lastSurface = f);
  }

  Future<void> _setCautionEnabled(bool enabled) async {
    EventLog.instance.log('set', {'key': 'caution', 'value': enabled});
    if (enabled && !_surfaceEstimator.isReady) {
      final loadClock = Stopwatch()..start();
      try {
        await _surfaceEstimator.init();
        EventLog.instance.log('model', {
          'name': 'surface',
          'ok': true,
          'dur': loadClock.elapsedMilliseconds,
        });
      } catch (e) {
        debugPrint('[T105] 노면 모델 초기화 실패: $e');
        EventLog.instance
            .log('model', {'name': 'surface', 'ok': false, 'err': '$e'});
        return;
      }
    }
    _cautionGuide.reset();
    if (mounted) setState(() => _cautionEnabled = enabled);
  }

  Future<void> _setSurfaceEnabled(bool enabled) async {
    EventLog.instance.log('set', {'key': 'surface', 'value': enabled});
    if (enabled) {
      final loadClock = Stopwatch()..start();
      try {
        await _surfaceEstimator.init();
        EventLog.instance.log('model', {
          'name': 'surface',
          'ok': true,
          'dur': loadClock.elapsedMilliseconds,
        });
      } catch (e) {
        debugPrint('[T104] 노면 모델 초기화 실패: $e');
        // T106: 화면에는 안 보이던 실패 — 기록에는 남긴다.
        EventLog.instance
            .log('model', {'name': 'surface', 'ok': false, 'err': '$e'});
        return;
      }
    }
    _surfaceGuide.reset();
    _surfaceFrameCount = 0;
    if (mounted) {
      setState(() {
        _surfaceEnabled = enabled;
        _lastSurface = null;
      });
    }
  }

  // T70: 화살표가 따라갈 각도. **학습된 회귀 모델**(`AngleEstimator`)이 낸다.
  //
  // T66~T67에서 쓰던 고전 CV(`StripeDirectionEstimator`)를 대체했다 —
  // 사람 라벨 405장 기준 실측에서 고전 CV는 평균 오차 34.5도로 학습 없는
  // "항상 0도"(32.4도)보다도 나빴고, 학습 모델은 13.4도로 61% 줄였다
  // (docs/Tasks.md T67-2 / T69).
  int _angleFrameCount = 0;
  double? _lastRawAngle;

  // raw 추정치를 그대로 쓰면 화살표가 떨리고 한 프레임 실패에도 깜빡이므로
  // 스무딩·히스테리시스를 거친다(T67에서 만든 것을 그대로 재사용).
  // 회귀 모델은 신뢰도를 내지 않으므로 신뢰도 게이트는 쓰지 않는다 —
  // 대신 "횡단보도가 보이는 상태인지"를 분류기 결과로 판단한다(아래).
  final StripeAngleSmoother _angleSmoother =
      StripeAngleSmoother(minConfidence: 0.0, smoothingFactor: 0.6);
  double? _arrowStripeAngle;

  void _updateAngleEstimate(CameraImage image) {
    if (!_angleEstimator.isReady) return;

    _angleFrameCount++;
    // 10프레임마다 1회(약 3Hz). **분류기와 겹치지 않게 3번째 프레임에 건다** —
    // `Classifier`의 스로틀은 5프레임 주기(5,10,15...)라 0으로 두면 매번 같은
    // 프레임에서 두 모델이 연달아 돌아 프레임 콜백이 길게 막힌다.
    if (_angleFrameCount % 10 != 3) return;

    // 횡단보도가 안 보이는 상태(none)에서는 각도라는 개념 자체가 없다.
    // 모델은 그래도 숫자를 내지만 그건 의미 없는 값이므로 받지 않는다.
    final hasCrosswalk = _guidanceLabel == 'front' ||
        _guidanceLabel == 'left' ||
        _guidanceLabel == 'right' ||
        _guidanceLabel == 'approach';

    double? raw;
    int? angleMs;
    if (hasCrosswalk && !_noCall) {
      // 학습 라벨이 EXIF 보정된 화면(세로) 방향 기준이라, 센서 버퍼를 그대로
      // 넣으면 약 90도 계통 오차가 난다. sensorOrientation만큼 시계방향
      // 회전을 적용해 맞춘다(angle_estimator.dart의 sensorCoord).
      final rot = _modelRotations.upright;
      final angleClock = Stopwatch()..start();
      raw = _angleEstimator.estimate(image, rot);
      angleMs = angleClock.elapsedMilliseconds;
    }

    if (kDebugMode) {
      debugPrint('[T70 angle] label=$_guidanceLabel raw=$raw');
    }

    // T146 C: 서 있으면 더 길게 평활한다.
    final smoothed = _angleSmoother.add(
      raw == null ? null : StripeDirectionEstimate(raw, 1.0),
      factor: _stillSmoothingFactor,
    );
    if (angleMs != null) {
      EventLog.instance.log('angle', {
        'raw': raw,
        'smooth': smoothed,
        'label': _guidanceLabel,
        'dur': angleMs,
        // T160: 모델 추론만(ms, 1회 호출 — TTA 모델은 안에서 2배 연산). dur은 전처리 포함.
        'inf': _angleEstimator.lastInferenceMs,
      });
    }

    // T87: 각도가 바뀌면 방향도 다시 정한다. 분류기가 저신뢰로 결과를 안
    // 내는 동안(classifier.dart:244 -> null) 문구는 옛 방향에 멈춰 있고
    // 화살표만 돌던 실기기 #14 경로를 막는다. 상태가 실제로 바뀔 때만
    // alert를 불러 음성·진동도 같은 방향을 말하게 한다(쿨다운은 alert가
    // 알아서 건다).
    String? relabel;
    var angleFlipHeld = false;
    var angleStillHeld = false;
    // T174: 끝 규칙은 상태가 위·hold이고 진입 1.5초 뒤에만.
    final angleEdge = _gatedEdge(_edgeSide, _guidanceLabel);
    // T176: 끝 규칙을 껐으면 위치 보정도 끈다.
    final angleShiftPos =
        DirectionResolver.shiftPosition(_smoothedPosition, angleEdge.off);
    if (DirectionResolver.isOnCrosswalk(_guidanceLabel) && !_noCall) {
      final next = DirectionResolver.resolve(_guidanceLabel, smoothed,
          edgeSide: angleEdge.side,
          position: angleShiftPos,
          previous: _guidanceLabel,
          recheck: _feedback.recoveryRecheck
              .isActive(DateTime.now(), edgeSide: angleEdge.side));
      // T130: 끝↔각도 뒤집힘 막기.
      final flip = _guardFlip(next, _smoothedPosition, smoothed);
      angleFlipHeld = flip.held;
      // T146 C: 서 있으면 반대 방향 전환을 늦춘다.
      final still = _delayStillOpposite(flip.label, fromAngle: true);
      angleStillHeld = still.held;
      if (still.label != _guidanceLabel) relabel = still.label;
    }
    // T102: 끝 여부는 상태 라벨이 그대로여도 바뀔 수 있다(예: left가 일반
    // 이탈에서 끝 규칙으로). 그때도 끝 안내가 나가도록 alert를 부른다.
    final atEdge = !angleFlipHeld &&
        !angleStillHeld &&
        DirectionResolver.isEdge(relabel ?? _guidanceLabel, angleEdge.side);
    final edgeChanged = atEdge != _atEdge &&
        DirectionResolver.isOnCrosswalk(_guidanceLabel) &&
        !_noCall;
    if (relabel != null || edgeChanged) {
      final alertAngle = _alertAngle(smoothed, angleShiftPos,
          edgeSide: angleEdge.side,
          flipHeld: angleFlipHeld,
          stillHeld: angleStillHeld);
      _feedback.alert(relabel ?? _guidanceLabel, _confidence,
          angleDegrees: alertAngle,
          levelAngleDegrees: DirectionResolver.stageAngle(smoothed, alertAngle),
          smoothedAngleDegrees: smoothed,
          atEdge: atEdge,
          edgeSteerClass: DirectionResolver.edgeSteerClass(angleEdge.side),
          edgeOff: angleEdge.off);
    }

    if (mounted) {
      setState(() {
        _lastRawAngle = raw;
        _arrowStripeAngle = smoothed;
        _atEdge = atEdge;
        if (relabel != null) {
          _statusLabel = _labelText[relabel] ?? relabel;
          _guidanceLabel = relabel;
        }
      });
    }
  }

  /// T67: 상태 필드(화살표). 각도를 아는 동안에는 화살표가 감지된 횡단보도
  /// 방향을 따라 **부드럽게 회전**한다.
  ///
  /// 회전을 `TweenAnimationBuilder`로 보간하는 이유: 각도 추정은 10프레임마다
  /// 한 번(약 3Hz)만 갱신되므로, 값을 그대로 그리면 화살표가 뚝뚝 끊겨
  /// 움직인다. 목표 각도까지 애니메이션으로 이어 그려야 "횡단보도와 실시간
  /// 동기화"처럼 보인다.
  ///
  /// 접근성: `MediaQuery.disableAnimations`(모션 감소)가 켜져 있으면 보간을
  /// 끄고 즉시 목표 각도로 그린다 — 화살표가 가리키는 정보 자체는 그대로
  /// 유지되고 움직임만 사라진다.
  /// T78: 흐름 애니메이션을 지면 화살표가 그려지는 동안에만 돌린다.
  ///
  /// build 중에 컨트롤러를 건드리면 그 프레임 안에서 다시 build가 예약되므로,
  /// 프레임이 끝난 뒤로 미룬다.
  void _setFlowAnimating(bool animate) {
    if (animate == _flowController.isAnimating) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (animate) {
        if (!_flowController.isAnimating) _flowController.repeat();
      } else {
        if (_flowController.isAnimating) _flowController.stop();
      }
    });
  }

  Widget _buildStateField(Color color, bool reducedMotion) {
    // T98: 끝이면 화살표도 중앙 쪽(±20)을 가리킨다 — 문구·음성과 같은 방향.
    final angle = _effectiveAngle;
    // 지면 화살표를 실제로 그리는 상태에서만 흐름이 의미가 있다.
    final drawsGroundArrow = angle != null &&
        (_fieldState == 'front' ||
            _fieldState == 'left' ||
            _fieldState == 'right');
    _setFlowAnimating(drawsGroundArrow && !reducedMotion);

    if (angle == null) {
      // 각도 무판정 — 기존 고정 화살표로 되돌아간다.
      return CustomPaint(
        size: Size.infinite,
        painter: StateFieldPainter(
          state: _fieldState,
          color: color,
          severe: _severe,
        ),
      );
    }

    if (reducedMotion) {
      return CustomPaint(
        size: Size.infinite,
        painter: StateFieldPainter(
          state: _fieldState,
          color: color,
          severe: _severe,
          stripeAngleDegrees: angle,
        ),
      );
    }

    return TweenAnimationBuilder<double>(
      // `end`만 준다 — TweenAnimationBuilder는 end가 바뀔 때마다 **현재
      // 그려지고 있는 값**에서 새 end까지 이어서 보간한다. begin을 함께
      // 주면 매번 그 값에서 다시 시작해버려 오히려 튄다.
      tween: Tween<double>(end: angle),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (context, animatedAngle, _) => AnimatedBuilder(
        // T78: 방향 보간(위)과 흐름 애니메이션(아래)은 주기가 서로 다르므로
        // 컨트롤러를 나눠 둔다. 흐름은 정보를 바꾸지 않는 장식이라
        // 방향 보간이 끝난 뒤에도 계속 돈다.
        animation: _flowController,
        builder: (context, _) => CustomPaint(
          size: Size.infinite,
          painter: StateFieldPainter(
            state: _fieldState,
            color: color,
            severe: _severe,
            stripeAngleDegrees: animatedAngle,
            flowPhase: drawsGroundArrow ? _flowController.value : null,
          ),
        ),
      ),
    );
  }

  /// T70: 실기기 검증용 표시. 모델이 낸 값을 그대로 보여준다 —
  /// 화살표가 실제로 움직이는지, 그리고 **회전 보정이 맞는지**
  /// (틀리면 약 90도 계통 오차가 난다)를 사람이 바로 확인할 수 있게 한다.
  ///
  /// T75(2026-09-04): 문구를 "각도"에서 **"보정"** 으로 바꿨다. 이 값은
  /// 횡단보도가 실제로 몇 도 기울었는지를 재는 **측정값이 아니다** —
  /// 라벨링 시 횡단보도 내 좌우 위치에 따른 위험 가중이 더해져 있어
  /// (실측: 위치 한 단계당 +7.3도), 가장자리에서 바깥으로 향할수록 값이
  /// 실제 기하 각도보다 크게 나온다. "각도"라고 쓰면 사용자가 이를 실제
  /// 방향으로 읽어 오도된다. 자세한 근거는 docs/Tasks.md T74.
  // T98: 횡단보도 폭 안 좌우 위치(-2 왼쪽 끝 ~ +2 오른쪽 끝). 끝이면
  // 각도와 무관하게 중앙 쪽으로 보낸다(`DirectionResolver` T98 표).
  // 각도와 같은 EMA 스무더를 쓰되(신뢰도 게이트 없음) 각도(3번째)·분류기
  // (5의 배수)와 겹치지 않게 10프레임 중 7번째에 건다.
  int _positionFrameCount = 0;
  final StripeAngleSmoother _positionSmoother =
      StripeAngleSmoother(minConfidence: 0.0, smoothingFactor: 0.6);
  double? _smoothedPosition;

  // T102: 지금 상태가 끝 규칙에서 나왔는가. 화면 제목을 "왼쪽 끝"/"오른쪽 끝"
  // 으로 바꾸는 데 쓴다(음성은 alert(atEdge:)가 따로 받는다).
  bool _atEdge = false;

  // T146 B: 위치 끝 판정(−1 왼쪽 끝, +1 오른쪽 끝, 0 아님). 들어갈 때 |p| >= 1.0,
  // 나올 때 < 0.8(`DirectionResolver.edgeSide`). 위치가 갱신될 때만 바뀐다.
  int _edgeSide = 0;

  // T146 C: 서 있을 때 반대 방향 전환 늦추기(`StillOppositeDelay` 표).
  final StillOppositeDelay _stillOpposite = StillOppositeDelay();

  bool get _isStillNow => _feedback.isStillAt(DateTime.now());

  /// T146 C: 서 있으면 각도·위치 EMA 계수를 낮춘다(null이면 기본 0.6).
  double? get _stillSmoothingFactor =>
      _isStillNow ? DirectionResolver.stillSmoothingFactor : null;

  /// T162 ②: [fromAngle] = angle 경로 판정일 때만 후보·시계를 바꾼다.
  ({String label, bool held}) _delayStillOpposite(String resolved,
      {required bool fromAngle}) {
    final d = _stillOpposite.apply(resolved,
        previous: _guidanceLabel,
        still: _isStillNow,
        now: DateTime.now(),
        fromAngle: fromAngle);
    if (d.held) {
      EventLog.instance.log('still.hold', {'to': resolved, 'keep': d.label});
    }
    return d;
  }

  /// T164 L1: 진동 단계는 이 값이 아니라 `DirectionResolver.stageAngle(평활각, 이 값)`
  /// (min(|평활각|, |c|))로 정한다 — 호출부에서 `levelAngleDegrees`로 함께 넘긴다.
  /// T146: alert에 넘기는 각도 — 보정각 c(각도 + 위치에 따른 끝 보정 0~±20).
  /// 뒤집힘을 막았으면 각도 그대로(T130), 서 있어서 반대 전환을 늦추는 중이면 0(단계 0 박자).
  /// T174: [edgeSide]는 `_gatedEdge`를 거친 값(끝 규칙이 꺼졌으면 0).
  double? _alertAngle(double? angle, double? position,
      {required int edgeSide, required bool flipHeld, required bool stillHeld}) {
    if (flipHeld) return angle;
    if (stillHeld) return 0.0;
    // T158: 깊은 끝 직진이면 단계 0으로 고정한 보정각.
    return DirectionResolver.levelAngle(angle, edgeSide, position: position);
  }

  /// T174: 끝 판정 [rawSide]를 직전 상태 [state]·진입 시각(`CrossingHold.onSince`)으로
  /// 거른다(`DirectionResolver.gateEdgeSide` 표).
  ({int side, String? off}) _gatedEdge(int rawSide, String state) =>
      DirectionResolver.gateEdgeSide(rawSide,
          state: state, onSince: _crossingHold.onSince, now: DateTime.now());

  // T103: X형 교차 횡단보도처럼 줄무늬 없는 구간에서 "횡단 중"을 유지한다.
  final CrossingHold _crossingHold = CrossingHold();
  final EntryAngleWait _entryAngleWait = EntryAngleWait();

  /// 화살표·강도 판정에 실제로 쓰는 각도. T146: 보정각 c(각도 + 끝 보정 0~±20).
  double? get _effectiveAngle => DirectionResolver.correctedAngle(
      _arrowStripeAngle, _edgeSide,
      position: _smoothedPosition);

  // T130: 끝↔각도 뒤집힘 막기(`EdgeAngleFlipGuard` 표). 분류·각도·위치 세 경로가
  // 같은 기억을 쓴다. 막았으면 `flip.hold`로 남겨 실기기에서 횟수를 센다.
  // T132 ③: 기본으로 꺼져 있다(`EdgeAngleFlipGuard.enabledByDefault`) — 막지 않고
  // `flip.hold`도 남지 않는다.
  final EdgeAngleFlipGuard _flipGuard = EdgeAngleFlipGuard();

  FlipGuardDecision _guardFlip(
      String resolved, double? position, double? angleDegrees) {
    final d = _flipGuard.apply(resolved,
        previous: _guidanceLabel,
        position: position,
        angleDegrees: angleDegrees,
        now: DateTime.now());
    if (d.held) {
      EventLog.instance.log('flip.hold', {
        'from': d.from,
        'to': resolved,
        'src': d.source,
        'ms': d.sinceMs,
        'keep': d.label,
      });
    }
    return d;
  }

  void _updatePositionEstimate(CameraImage image) {
    if (!_positionEstimator.isReady) return;

    _positionFrameCount++;
    if (_positionFrameCount % 10 != 7) return;

    // 위치는 "횡단보도 위"에서만 뜻이 있다. approach·none이면 값을 받지 않고
    // 스무더를 비워 옛 끝 판정이 남지 않게 한다.
    double? raw;
    int? posMs;
    if (DirectionResolver.isOnCrosswalk(_guidanceLabel) && !_noCall) {
      final rot = _modelRotations.upright;
      final posClock = Stopwatch()..start();
      raw = _positionEstimator.estimate(image, rot);
      posMs = posClock.elapsedMilliseconds;
    }
    if (kDebugMode) {
      debugPrint('[T98 position] label=$_guidanceLabel raw=$raw');
    }
    // T146 C: 서 있으면 더 길게 평활한다.
    final smoothed = _positionSmoother.add(
      raw == null ? null : StripeDirectionEstimate(raw, 1.0),
      factor: _stillSmoothingFactor,
    );
    // T146 B: 끝 판정 떨림 방지(들어갈 때 1.0, 나올 때 0.8).
    final side = DirectionResolver.edgeSide(smoothed, previousSide: _edgeSide);
    if (posMs != null) {
      EventLog.instance.log('pos', {
        'raw': raw,
        'smooth': smoothed,
        'label': _guidanceLabel,
        'dur': posMs,
      });
    }

    // 끝 판정이 바뀌면 상태도 다시 정한다(각도 갱신 때와 같은 경로).
    _edgeSide = side;
    // T174: 끝 규칙은 상태가 위·hold이고 진입 1.5초 뒤에만. 떨림 방지 기억(_edgeSide)은
    // 그대로 두고 쓰는 쪽에서만 끈다.
    final posEdge = _gatedEdge(side, _guidanceLabel);
    // T176: 끝 규칙을 껐으면 위치 보정도 끈다.
    final posShiftPos = DirectionResolver.shiftPosition(smoothed, posEdge.off);
    String? relabel;
    var posFlipHeld = false;
    var posStillHeld = false;
    if (DirectionResolver.isOnCrosswalk(_guidanceLabel) && !_noCall) {
      final next = DirectionResolver.resolve(_guidanceLabel, _arrowStripeAngle,
          edgeSide: posEdge.side,
          position: posShiftPos,
          previous: _guidanceLabel,
          recheck: _feedback.recoveryRecheck
              .isActive(DateTime.now(), edgeSide: posEdge.side));
      // T130: 끝↔각도 뒤집힘 막기.
      final flip = _guardFlip(next, smoothed, _arrowStripeAngle);
      posFlipHeld = flip.held;
      // T146 C: 서 있으면 반대 방향 전환을 늦춘다(T162 ②: 위치 경로는 막기만).
      final still = _delayStillOpposite(flip.label, fromAngle: false);
      posStillHeld = still.held;
      if (still.label != _guidanceLabel) relabel = still.label;
    }
    // T102: 각도 경로와 같은 이유로, 라벨이 그대로여도 끝 여부가 바뀌면 alert.
    final atEdge = !posFlipHeld &&
        !posStillHeld &&
        DirectionResolver.isEdge(relabel ?? _guidanceLabel, posEdge.side);
    final edgeChanged = atEdge != _atEdge &&
        DirectionResolver.isOnCrosswalk(_guidanceLabel) &&
        !_noCall;
    if (relabel != null || edgeChanged) {
      final alertAngle = _alertAngle(_arrowStripeAngle, posShiftPos,
          edgeSide: posEdge.side,
          flipHeld: posFlipHeld,
          stillHeld: posStillHeld);
      _feedback.alert(relabel ?? _guidanceLabel, _confidence,
          angleDegrees: alertAngle,
          levelAngleDegrees:
              DirectionResolver.stageAngle(_arrowStripeAngle, alertAngle),
          smoothedAngleDegrees: _arrowStripeAngle,
          atEdge: atEdge,
          edgeSteerClass: DirectionResolver.edgeSteerClass(posEdge.side),
          edgeOff: posEdge.off);
    }

    if (mounted) {
      setState(() {
        _smoothedPosition = smoothed;
        _atEdge = atEdge;
        if (relabel != null) {
          _statusLabel = _labelText[relabel] ?? relabel;
          _guidanceLabel = relabel;
        }
      });
    }
  }

  String get _devCaptureLine => devCaptureText(
        ultraWide: _ultraWideEnabled,
        zoomStatus: _zoomStatus,
        zoomTarget: _zoomTarget,
        mount: _mount,
        frameSave: _frameSaveEnabled,
        savedFrames: _frameSaver.savedCount,
        frameError: _frameSaver.lastError,
      );

  String _stripeDebugText() {
    if (!_angleEstimator.isReady) return '보정 모델 준비 중';
    final raw = _lastRawAngle;
    if (raw == null) return '보정: 횡단보도 미검출';
    final shown = _arrowStripeAngle ?? raw;
    final pos = _smoothedPosition;
    final posText = pos == null
        ? ''
        : ' 위치 ${pos.toStringAsFixed(1)}'
            '${_edgeSide != 0 ? "(끝)" : ""}';
    return '보정 ${shown.toStringAsFixed(0)} (원시 ${raw.toStringAsFixed(0)})$posText';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    EventLog.instance.log('app.life', {'state': state.name});
    // T106: 화면에서 내려가면 곧 프로세스가 끝날 수 있다 — 모인 기록을 바로 쓴다.
    if (state != AppLifecycleState.resumed) {
      EventLog.instance.flushSync();
      // T142: 화면 꺼짐·일시정지 — 같은 방향 반복 진동을 바로 멈춘다.
      _feedback.stopDirectionVibration('pause');
      // T153: 모듈도 바로 끈다(연결은 유지 — 앱이 죽으면 기기가 3초 무응답으로 끈다).
      if (_vibModuleEnabled) _vibModule.sendStop('pause');
    }
    if (state == AppLifecycleState.inactive) {
      if (_controller != null && _controller!.value.isInitialized) {
        // 감사 4: 재개 때 _initCamera가 이 닫기를 기다린 뒤 새로 연다.
        _closingController = _controller!.dispose();
      }
      // T220: 실제 카메라처럼 멈췄다가 재개 때 _initCamera가 다시 구독한다.
      _debugFrameSub?.cancel();
      _debugFrameSub = null;
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  @override
  void dispose() {
    _noCallTicker?.cancel();
    _accelSub?.cancel();
    _gyroSub?.cancel();
    if (_groundPathEnabled) WalkInfoService.instance.onCompass = null;
    _score.detach(EventLog.instance);
    // T153: 모듈을 떼고 끈다(STOP 뒤 연결 해제).
    if (_vibModuleEnabled) {
      _vibModuleEnabled = false;
      _feedback.attachVibModule(null);
      unawaited(_vibModule.dispose());
    }
    WidgetsBinding.instance.removeObserver(this);
    WakelockPlus.disable();
    _pulseController.dispose();
    _flowController.dispose();
    _controller?.dispose();
    _debugFrameSub?.cancel();
    _vehicleDetector.dispose();
    _obstacleBoxes.dispose();
    _classifier.dispose();
    _angleEstimator.dispose();
    _positionEstimator.dispose();
    _surfaceEstimator.dispose();
    // Reviewer fix (T40 follow-up): only dispose the instance this screen
    // created itself. A shared instance is owned by CrosswalkApp (see
    // main.dart) and must outlive this screen — e.g. across
    // didChangeAppLifecycleState's resumed -> _initCamera() re-entry, which
    // does not recreate this screen.
    if (_ownsFeedback) {
      _feedback.dispose();
    } else {
      // T142: 공유 인스턴스는 살아 있으므로 반복 진동만 멈춘다.
      _feedback.stopDirectionVibration('dispose');
    }
    super.dispose();
  }

  // Claude Design 1a: 상태 색·아이콘 판단은 `_fieldColor`/`StateFieldPainter`로
  // 옮겼다. 이전 `_statusColor`/`_statusIcon`은 표시 문자열을 되짚어 상태를
  // 역추론했는데(`_statusLabel == _strings.labelFront` 비교), 문구가 바뀌면
  // 조용히 깨지는 구조였다. 지금은 분류 라벨(`_guidanceLabel`)을 직접 쓴다.

  bool get _isLoading =>
      !_hasError &&
      _debugFrameSub == null &&
      (_controller == null || !_controller!.value.isInitialized);

  /// T106: 기록 파일을 안드로이드 공유 창으로 넘긴다(Q2). 성공이면 null,
  /// 아니면 설정 화면이 띄울 안내 문구. T135: 파일을 골라서 보낸다.
  Future<String?> _shareEventLog() => pickAndShare(
        load: () async => logItems(await EventLog.instance.filesForExport(),
            await _sentRegistry.load(),
            relative: _sentRegistry.relative,
            current: EventLog.instance.currentFile),
        pick: (items) => _pickToShare(_strings.sharePickLogTitle, items),
        // 고르는 사이 모인 기록까지 지금 파일에 쓴다.
        beforeShare: () => EventLog.instance.filesForExport(),
        share: (files) async {
          try {
            final result = await SharePlus.instance.share(ShareParams(
              files: [
                for (final f in files) XFile(f.path, mimeType: 'text/plain')
              ],
              subject: 'crosswalk log $buildShaShort',
            ));
            EventLog.instance.log('log.share',
                {'files': files.length, 'status': result.status.name});
            return result.status;
          } catch (e) {
            EventLog.instance
                .log('log.share', {'files': files.length, 'err': '$e'});
            rethrow;
          }
        },
        registry: _sentRegistry,
        emptyMessage: _strings.settingsDevLogShareEmpty,
        failedMessage: _strings.settingsDevLogShareFailed,
      );

  // T38: 음성/진동 활성 상태를 나타내는 아이콘 pill. 활성 시 강조색(#3aa0ff)
  // 배경 + 흰 아이콘, 비활성 시 흐린 테두리만 있는 투명 배경으로 구분.
  Widget _buildStatusPill({
    required IconData icon,
    required bool active,
    required String semanticLabel,
    required double order,
  }) {
    return Semantics(
      // T129: 상단 크롬 안 읽기 순서(음성 0 → 진동 0.5 → 설정 1).
      sortKey: OrdinalSortKey(order),
      label: semanticLabel,
      // Reviewer fix: announce the actual on/off state as the Semantics
      // `value` (read after the label, e.g. "음성 안내, 켜짐"), so a screen
      // reader user can tell an active indicator from an idle one — the
      // label text alone no longer implies state.
      value: active ? _strings.statusActiveValue : _strings.statusInactiveValue,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          // T129: 노란 면 위에서는 반투명 바탕이 노랑에 섞여 아이콘이 안 보인다.
          // T209: 카메라 영상 위에서도 불투명 바탕. 켜짐은 하늘색 위 검정 아이콘.
          color: active ? _colorAccent : _colorBg,
          border: Border.all(
            color: active ? _colorAccent : Colors.white70,
            width: 1.5,
          ),
        ),
        child: Icon(
          icon,
          size: 20,
          color: active ? Colors.black : Colors.white,
        ),
      ),
    );
  }

  // T39: 언어가 SettingsScreen에서 바뀌면 CameraScreen의 표시 언어(_language/
  // _strings)와 FeedbackService 양쪽에 반영한다. FeedbackService 자체 업데이트는
  // SettingsScreen이 직접 호출하므로(feedback.updateLanguage), 여기서는 이
  // 화면의 표시 상태만 갱신하면 된다.
  void _onLanguageChanged(AppLanguage language) {
    if (!mounted) return;
    setState(() {
      _language = language;
      _strings = AppStrings.of(language);
    });
  }

  // Claude Design import: full-screen centered error card, replacing the
  // previous red-tint overlay + error text crammed into the bottom glass
  // tray. Same underlying error logic/state as before (ordinary vs
  // permanently-denied permission, retry vs "open settings" CTA) — only the
  // presentation changed, matching the imported design's dedicated error
  // state (icon circle, title, body, single 52dp CTA on a scrim
  // background).
  // Claude Design 1a: 화면이 Stack에서 Column(계기판)으로 바뀌면서
  // `Positioned.fill`을 쓸 수 없게 됐다 — Positioned는 Stack 자식일 때만
  // 유효하고, Column 안에서는 ParentData 타입 불일치로 즉시 assert가 터진다.
  // 오류 카드는 이제 Column의 Expanded 자식으로 화면을 채운다.
  Widget _buildErrorCard() {
    return SizedBox.expand(
      child: ColoredBox(
        color: _colorBg,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.fromBorderSide(
                      BorderSide(color: _colorLeft, width: 3),
                    ),
                  ),
                  child: const Icon(Icons.priority_high,
                      color: _colorLeft, size: 30),
                ),
                const SizedBox(height: 16),
                Text(
                  _statusLabel,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _isInitializing
                        ? null
                        : (_permissionPermanentlyDenied
                            ? openAppSettings
                            : _initCamera),
                    icon: Icon(
                      _permissionPermanentlyDenied
                          ? Icons.settings
                          : Icons.refresh,
                    ),
                    label: Text(
                      _permissionPermanentlyDenied
                          ? _strings.openSettingsButton
                          : _strings.retryButton,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                      backgroundColor: _colorAccent,
                      foregroundColor: _colorAccentOnText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Claude Design import: low-light / mount-tilt warning banner. See the
  // "UI ONLY" comment on `_warnLowLight`/`_warnTilt` above — currently
  // unreachable in the shipped app (both fields are always false), kept as
  // a ready-to-use component for when a real trigger is decided.
  Widget _buildWarningBanner({required String title, required String body}) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: _colorWarning,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Semantics(
        liveRegion: true,
        label: '$title. $body',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.warning_rounded,
                color: Color(0xFF3A2C00), size: 20),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style: const TextStyle(
                          color: Color(0xFF3A2C00),
                          fontSize: 18,
                          fontWeight: FontWeight.w700)),
                  Text(body,
                      style: const TextStyle(
                          color: Color(0xFF3A2C00), fontSize: 16)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // T206: 목적지 안내 화면 버튼. 설정과 달리 인식을 멈추지 않는다.
  Widget _buildDestinationButton() {
    return Semantics(
      container: true,
      sortKey: const OrdinalSortKey(0.75),
      label: _language == AppLanguage.ko ? '목적지 안내' : 'Destination',
      button: true,
      child: Material(
        // T209: 카메라 영상 위에서도 불투명 바탕, 흰 아이콘.
        color: _colorBg,
        shape: const CircleBorder(
          side: BorderSide(color: Colors.white70, width: 1.5),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) =>
                DestinationScreen(feedback: _feedback, language: _language),
          )),
          child: const Padding(
            padding: EdgeInsets.all(14),
            child: Icon(Icons.place_outlined, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }

  // T38/T39: 설정 화면 진입 버튼. SettingsScreen으로 라우팅한다.
  Widget _buildSettingsButton() {
    return Semantics(
      // T129: 설정 버튼이 알약보다 커서 위치 순으로는 먼저 읽혔다 —
      // 음성·진동 상태 다음에 읽게 한다.
      // 상단 크롬 묶음(container)에 흡수되지 않고 제 노드를 갖게 한다.
      container: true,
      sortKey: const OrdinalSortKey(1),
      label: _strings.settingsButtonLabel,
      button: true,
      child: Material(
        // T209: 카메라 영상 위에서도 불투명 바탕, 흰 아이콘.
        color: _colorBg,
        shape: const CircleBorder(
          side: BorderSide(color: Colors.white70, width: 1.5),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () {
            _pauseForSettings();
            Navigator.of(context)
                .push(
              MaterialPageRoute(
                builder: (_) => SettingsScreen(
                  feedback: _feedback,
                  language: _language,
                  onLanguageChanged: _onLanguageChanged,
                  torchEnabled: _torchEnabled,
                  onTorchChanged: _setTorch,
                  powerSaveMode: _powerSaveMode,
                  onPowerSaveModeChanged: _setPowerSaveMode,
                  surfaceGuidanceEnabled: _surfaceEnabled,
                  onSurfaceGuidanceChanged: _setSurfaceEnabled,
                  cautionGuidanceEnabled: _cautionEnabled,
                  onCautionGuidanceChanged: _setCautionEnabled,
                  groundPathEnabled: _groundPathEnabled,
                  onGroundPathChanged: _setGroundPathEnabled,
                  floorSignalEnabled: _floorSignal.enabled,
                  onFloorSignalChanged: _setFloorSignalEnabled,
                  crosswalkGateEnabled: _crosswalkGateEnabled,
                  onCrosswalkGateChanged: _setCrosswalkGateEnabled,
                  eventLogEnabled: EventLog.instance.enabled,
                  onEventLogChanged: EventLog.instance.setEnabled,
                  onShareEventLog: _shareEventLog,
                  scoreEnabled: _scoreEnabled,
                  onScoreChanged: _setScoreEnabled,
                  ultraWideEnabled: _ultraWideEnabled,
                  onUltraWideChanged: _setUltraWideEnabled,
                  cameraMount: _mount,
                  onCameraMountChanged: _setCameraMount,
                  frameSaveEnabled: _frameSaveEnabled,
                  onFrameSaveChanged: _setFrameSaveEnabled,
                  onShareFrames: _shareFrames,
                  vibModuleEnabled: _vibModuleEnabled,
                  onVibModuleChanged: _setVibModuleEnabled,
                  vibModuleState: _vibModule.state,
                  vibModuleWithPhone: _vibModuleWithPhone,
                  onVibModuleWithPhoneChanged: _setVibModuleWithPhone,
                  vibModuleStrength: _vibModuleStrength,
                  onVibModuleStrengthChanged: _setVibModuleStrength,
                  onVibModuleTest: _vibModuleTest,
                  vehicleAlertEnabled: _vehicleAlertEnabled,
                  onVehicleAlertChanged: _setVehicleAlertEnabled,
                  obstacleAlertEnabled: _obstacleAlertEnabled,
                  onObstacleAlertChanged: _setObstacleAlertEnabled,
                ),
              ),
            )
                .then((_) => _resumeAfterSettings());
          },
          child: const Padding(
            // Reviewer fix: 8 -> 14 so the tappable circle (icon 20 + 2x
            // padding) grows from 36dp to ~48dp, meeting the recommended
            // minimum touch-target size for an accessibility-focused app.
            padding: EdgeInsets.all(14),
            child:
                Icon(Icons.settings_outlined, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }

  /// 현재 표시할 상태 키. 무판정이 최우선이다 — 모르는 것을 아는 척하지 않는다.
  String get _fieldState {
    if (_hasError) return 'error';
    if (_isLoading) return 'loading';
    if (_noCall) return 'nocall';
    // T180: 첫 분류 결과 전 화면은 종전과 같이 front로 보인다.
    if (_guidanceLabel == unjudgedGuidanceLabel) return 'front';
    return _guidanceLabel;
  }

  // T63: 이 분류기는 좌표·기하 정보를 내지 않으므로 "얼마나 벗어났는지"를
  // 직접 재지 못한다. left/right 확신도를 이탈 정도의 **근사치**로 쓴다
  // (T84부터 각도 기준 — FeedbackService.severeAngleDegrees 문서 참조).
  //
  // T82(2026-09-08): 신뢰도를 매 프레임 그대로 비교하던 것을
  // `FeedbackService.isSevere`(= SeverityLatch를 거친 값)로 바꿨다. 사용자가
  // "가만히 서 있는데 '크게 벗어남'과 '이탈'이 번갈아 나온다"고 보고했고,
  // 이 getter가 색·문구·가장자리 펄스·화살표 굵기를 전부 좌우하므로 화면이
  // 매 프레임 흔들렸다. 음성과 같은 값을 읽으므로 화면과 소리가 서로 다른
  // 강도를 말하는 일도 없어진다.
  bool get _severe =>
      (_guidanceLabel == 'left' || _guidanceLabel == 'right') &&
      _feedback.isSevere;

  Color get _fieldColor {
    switch (_fieldState) {
      case 'left':
      case 'right':
        return _severe ? _colorSevere : _colorAmber;
      // T143: 끝에서 이미 틀었음은 일반 이탈 색(진동도 보통 단계 박자).
      case 'front':
        return isEdgeTurnedDisplay(_fieldState, _atEdge)
            ? _colorAmber
            : _colorSteel;
      case 'approach':
        return _colorSteel;
      case 'nocall':
        return _colorNoCall;
      default:
        return _colorNone;
    }
  }

  /// 화면 제목 — 관측형 문장(Claude Design 1g의 C안). 화면은 보호자·심사자가
  /// 읽으므로 단정하지 않는 관측 문장이 정직하다. 음성은 지시형(B안)으로
  /// 따로 나간다("오른쪽으로 조금").
  String get _fieldHeadline {
    switch (_fieldState) {
      case 'nocall':
        return _strings.labelNoCall;
      case 'loading':
      case 'error':
        return _statusLabel;
      // T63: 심한 이탈은 별도 라벨을 쓴다 — 색만으로 강도를 구분하지 않기
      // 위한 텍스트 겹침. 화면은 관측형 문장을 유지한다(1g).
      // T102: 끝 규칙에서 나온 이탈은 "틀어짐"이 아니라 서 있는 위치를 말한다.
      // 끝 각도(±20)는 심함 기준(25) 밑이라 강도 라벨보다 먼저 본다.
      case 'left':
        if (_atEdge) return _strings.labelLeftEdge;
        return _severe ? _strings.labelLeftSevere : _strings.labelLeft;
      case 'right':
        if (_atEdge) return _strings.labelRightEdge;
        return _severe ? _strings.labelRightSevere : _strings.labelRight;
      // T143: 끝에서 이미 틀었음은 일반 직진과 다른 제목.
      case 'front':
        return edgeTurnedHeadline(
                _fieldState, _atEdge, _smoothedPosition, _strings) ??
            _labelText[_fieldState] ??
            _statusLabel;
      default:
        return _labelText[_fieldState] ?? _statusLabel;
    }
  }

  /// 보조 한 줄 — 화살표와 같은 편, 즉 **가야 할 방향**.
  String get _fieldSubline {
    if (_fieldState == 'nocall') return _strings.noCallBody;
    return _strings.cameraStateDescriptions[_fieldState] ?? '';
  }

  /// T129: 시안 A "큰 글씨 슬랩" 표현. 표는 `SlabSpec` 문서.
  ///
  /// 이전의 가장자리 번짐(T63/T64 `_buildEdgePulse`)을 대신한다 — 가야 할 쪽을
  /// 가리키는 역할은 노란 면이 붙는 쪽이 맡는다.
  SlabSpec get _slabSpec =>
      SlabSpec.from(_fieldState, severe: _severe, atEdge: _atEdge);

  /// 큰 글자: 이탈이면 **가야 할 방향**("왼쪽으로"), 아니면 화면 제목.
  String get _slabBigText {
    final sub = _fieldSubline;
    return _slabSpec.deviating && sub.isNotEmpty ? sub : _fieldHeadline;
  }

  /// 작은 글자: 이탈이면 관측 문구("오른쪽 끝"), 아니면 보조 한 줄.
  String get _slabSmallText =>
      _slabSpec.deviating ? _fieldHeadline : _fieldSubline;

  /// 위험 막대 밝기 흔들기를 켜고 끈다. build()마다 호출해도 안전하다 —
  /// isAnimating을 먼저 확인해 중복 repeat()/stop() 호출을 막는다.
  /// 900ms 왕복이라 밝기 변화는 1.8초에 한 번(초당 0.56회, WCAG 2.3.1의 3회 이하).
  void _syncPulseAnimation(bool reducedMotion) {
    final active = _slabSpec.level == SlabLevel.edge && !reducedMotion;
    if (active && !_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    } else if (!active && _pulseController.isAnimating) {
      _pulseController.stop();
    }
  }

  /// 화살표: 노란 면 위면 검정, 보통 이탈이면 노랑, 그 외는 상태 색.
  /// 즉시(62%)면 화살표도 면 안에만 그린다 — 면 경계에 걸치면 반은 노랑 위,
  /// 반은 어두운 바탕 위라 어느 색이든 한쪽에서 안 보인다.
  Widget _buildSlabArrow(SlabSpec spec, Color color, bool reducedMotion) {
    final ink = spec.onSlab
        ? kSlabInk
        : spec.deviating
            ? kSlabYellow
            : color;
    final field = _buildStateField(ink, reducedMotion);
    if (spec.level != SlabLevel.severe) return field;
    return Align(
      alignment: spec.goSide == SlabSide.right
          ? Alignment.centerRight
          : Alignment.centerLeft,
      child: FractionallySizedBox(widthFactor: spec.coverage, child: field),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Claude Design 1l: 200%에서 살아남는 방법은 크기를 줄이는 것이 아니라
    // **내용을 버리는 것**이다. 확대 시 확신도 같은 2차 정보는 화면에서 빠지고
    // 음성으로만 남는다. 어떤 컨테이너에도 고정 높이를 주지 않는다.
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final dense = scale > 1.5;
    // T209: 디버그 상자(신뢰도·줄무늬·빌드·줌·노면 %)는 '개발용 기록'을 켰을 때만.
    // 설정에서만 바뀌고, 돌아올 때 _resumeAfterSettings의 setState로 다시 그린다.
    final devInfo = EventLog.instance.enabled;
    final color = _fieldColor;
    final reducedMotion = MediaQuery.of(context).disableAnimations;
    final slab = _slabSpec;
    _syncPulseAnimation(reducedMotion);

    // T63/T65: 배터리 절약 모드가 꺼져 있으면(T65부터 기본값) 카메라 프리뷰를
    // 배경에 보여준다. Claude Design 1a가 프리뷰를 없앤 이유(배경이 매 프레임
    // 바뀌어 전경 텍스트의 대비를 보장할 수 없음)는 여전히 유효하다.
    //
    // T65(사용자 명시 요청, 2026-08-24 "화면이 너무 어두워"): 이전에는
    // 화면 전체에 0.86 스크림을 깔아 텍스트 대비를 보장했는데, 그 결과 상태
    // 필드(화살표) 영역까지 함께 어두워져 프리뷰가 거의 안 보였다. 지금은
    // 텍스트가 실제로 놓이는 상단 칩/하단 판독부에만 각자 불투명 배경을 주고
    // (상단 칩·경고 배너는 이미 자체 배경 보유), 화면 전체 스크림은 없앴다 —
    // 상태 필드는 카메라 원본 밝기 그대로 보인다.
    final debugPreview = _controller == null ? CameraScreen.debugPreview : null;
    final showPreview = !_powerSaveMode &&
        (debugPreview != null || (_controller?.value.isInitialized ?? false));
    final previewAspect = !showPreview
        ? 1.0
        : debugPreview?.aspect ?? 1 / _controller!.value.aspectRatio;

    return Scaffold(
      backgroundColor: _colorBg,
      body: Stack(
        children: [
          if (showPreview) Positioned.fill(child: _buildFullBleedPreview()),
          // T246: 노면 위 길 — 미리보기 바로 위, 글자·노란 면 아래.
          if (showPreview && _groundPathShown)
            Positioned.fill(
              child: GroundPathOverlay(
                nextFrame: _nextGroundFrame,
                frameAspect: previewAspect,
                reducedMotion: reducedMotion,
              ),
            ),
          // T233: 검출 상자(개발용 — '개발용 기록'을 켰을 때만). 가로 장착(개발 설정)은
          // 모델 입력 방향이 미리보기와 달라 그리지 않는다.
          if (showPreview && devInfo && _mount == CameraMount.portrait)
            Positioned.fill(
              child: ValueListenableBuilder<List<ObstacleBox>>(
                valueListenable: _obstacleBoxes,
                builder: (context, boxes, _) => ObstacleOverlay(
                  boxes: boxes,
                  // 미리보기와 같은 비율(`_buildFullBleedPreview`의 camAspect).
                  // build 때 값으로 잡는다(builder가 컨트롤러를 닫은 뒤 불릴 수 있다).
                  frameAspect: previewAspect,
                ),
              ),
            ),
          // T129: 노란 면 + 위험 막대(화면 전체 높이). 오류 카드 뒤에는 그리지 않는다.
          if (!_hasError)
            Positioned.fill(
              child: SlabBackdrop(
                spec: slab,
                reducedMotion: reducedMotion,
                pulse: _pulseController,
              ),
            ),
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── 상단 크롬: 음성/진동 표시 + 설정 ──────────────────────────
                // T129: 화면에서는 맨 위지만 TalkBack은 안내 문장(0) → 판독부(1)
                // 다음에 읽는다(2).
                if (!_hasError)
                  Semantics(
                    container: true,
                    sortKey: const OrdinalSortKey(2),
                    child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            ValueListenableBuilder<bool>(
                              valueListenable: _feedback.isSpeaking,
                              builder: (context, active, _) => _buildStatusPill(
                                icon: Icons.volume_up,
                                active: active,
                                semanticLabel: _strings.voiceIndicatorLabel,
                                order: 0,
                              ),
                            ),
                            const SizedBox(width: 8),
                            ValueListenableBuilder<bool>(
                              valueListenable: _feedback.isVibrating,
                              builder: (context, active, _) => _buildStatusPill(
                                icon: Icons.vibration,
                                active: active,
                                semanticLabel: _strings.vibrationIndicatorLabel,
                                order: 0.5,
                              ),
                            ),
                            const SizedBox(width: 8),
                            _buildDestinationButton(),
                            const SizedBox(width: 8),
                            _buildSettingsButton(),
                          ],
                        ),
                        if (_warnLowLight)
                          _buildWarningBanner(
                            title: _strings.warnLowLightTitle,
                            body: _strings.warnLowLightBody,
                          ),
                        if (_warnTilt)
                          _buildWarningBanner(
                            title: _strings.warnTiltTitle,
                            body: _strings.warnTiltBody,
                          ),
                      ],
                    ),
                  ),
                  ),

                // ── 상태 필드 ────────────────────────────────────────────────
                //
                // Claude Design 1a(권장안): **카메라 프리뷰를 렌더링하지 않는다.**
                // 주 사용자는 화면을 보지 않고, 프리뷰를 깔면 배경이 매 프레임 바뀌어
                // 그 위 텍스트의 대비를 보장할 수 없다(흰 줄무늬 위와 아스팔트 위가
                // 다르다). 카메라 스트림은 그대로 돌아가며 분류에 쓰인다 —
                // 화면에만 그리지 않는다.
                //
                // 형태 + 위치가 방향을 말하고, 색은 "이탈인가 아닌가"만 말한다.
                //
                // T129(시안 A): 큰 글자 한 줄이 먼저, 화살표가 그 아래. 안내 문장
                // 라이브 영역도 하단 판독부에서 이 큰 글자로 옮겼다(낭독 문장은 같다).
                if (!_hasError)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Claude Design 1f: 상태 변화는 사용자가 찾아 들어가지
                          // 않아도 자동으로 낭독되어야 한다.
                          Semantics(
                            container: true,
                            sortKey: const OrdinalSortKey(0),
                            child: SlabHeadline(
                              spec: slab,
                              // T201: '횡단보도 없음'은 글자만 숨긴다(음성·화면 읽기는 그대로).
                              visuallyHidden: _fieldState == 'none',
                              bigText: _slabBigText,
                              smallText: _slabSmallText,
                              semanticsLabel: _fieldSubline.isEmpty
                                  ? _fieldHeadline
                                  : '$_fieldHeadline. $_fieldSubline',
                              color: color,
                              dimColor: _colorText,
                              reducedMotion: reducedMotion,
                              backing: showPreview
                                  ? _colorBg.withValues(alpha: 0.86)
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: _isLoading
                                ? const Center(
                                    child: SizedBox(
                                      width: 32,
                                      height: 32,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 3,
                                        color: _colorSteel,
                                      ),
                                    ),
                                  )
                                : RepaintBoundary(
                                    child: _buildSlabArrow(
                                        slab, color, reducedMotion),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),

                // T204/T206/T209: 미니맵 + "OO까지 N미터". 큰 안내 글자와 겹치지 않게
                // 아래 카드 바로 위(경로가 없으면 빈 칸). 읽기 순서는 판독부 앞.
                if (!_hasError)
                  Semantics(
                    container: true,
                    sortKey: const OrdinalSortKey(0.5),
                    child: RouteOverlay(
                      language: _language,
                      onSpeak: (t) => _feedback.announceRoute(t),
                    ),
                  ),

                // ── 하단 판독부 ──────────────────────────────────────────────
                // 오류 상태에서는 전용 오류 카드가 화면 전체를 채우므로 그리지 않는다.
                //
                // T65: 이 블록만 자체 배경(0.86)을 가진다 — 화면 전체 스크림을
                // 없앤 대신, 실제 텍스트가 놓이는 이 영역에만 이전과 동일한
                // 수학적 보장(계산: 텍스트 #F1F3F4(휘도 0.92) vs 스크림 후
                // 최악 휘도(순백 프레임 가정) (1-0.86)*1.0 + 0.86*L(#0E1013)
                // ≈ 0.15 -> 대비 4.85:1, AA 4.5:1 충족)을 남긴다.
                if (!_hasError)
                  Semantics(
                    container: true,
                    sortKey: const OrdinalSortKey(1),
                    child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      decoration: BoxDecoration(
                        // T129: 노란 면이 판독부 뒤까지 오면 흐린 글자가 노랑 위에
                        // 놓이므로 불투명 바탕을 깐다.
                        color: slab.onSlab
                            ? _colorBg
                            : showPreview
                                ? _colorBg.withValues(alpha: 0.86)
                                : Colors.transparent,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 2차 정보 — 200% 확대 시 화면에서 버린다 (음성으로만 남는다).
                        // T89: 무판정("판정 없음")일 때는 숨긴다 — 이 값은
                        // 3초 전 마지막 유효 판정의 신뢰도라, "판정 없음 65%"
                        // 처럼 보이면 오도한다(실기기 #15).
                        if (devInfo && !dense && _confidence > 0 && !_hasError && !_noCall) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 0),
                            child: Text(
                              '${_strings.confidenceLabel} '
                              '${(_confidence * 100).toStringAsFixed(0)}%',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: _colorTextDim, fontSize: 16),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: LayoutBuilder(
                              builder: (context, constraints) => Stack(
                                children: [
                                  Container(
                                    height: 3,
                                    width: constraints.maxWidth,
                                    color: _colorSurface,
                                  ),
                                  Container(
                                    height: 3,
                                    width: constraints.maxWidth *
                                        _confidence.clamp(0.0, 1.0),
                                    color: color,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        // T66: 실험적 프로토타입 표시 — 화살표·안내와 무관.
                        // 컴퓨터 연결 없이 release APK를 폰에 설치해도 바로
                        // 볼 수 있게 화면에 직접 낸다(2026-08-24 요청). 정식
                        // 기능처럼 보이지 않도록 점선 테두리 + "실험적" 라벨로
                        // 구분한다.
                        if (!dense && !_hasError && (devInfo || _scoreEnabled))
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: _colorTextDim.withValues(alpha: 0.4),
                                  width: 1,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                if (devInfo)
                                Text(
                                  // T99: 어느 커밋의 APK인지 실기기 테스트
                                  // 중 메인 화면에서 바로 보이게 한다
                                  // (설정 화면의 T45 값과 같은 출처).
                                  '${_stripeDebugText()}  ·  빌드 $buildShaShort'
                                  // T117: 폰 초광각 접근 가능 여부(최소 줌 < 1).
                                  '\n${zoomProbeText(_zoomMin, _zoomMax, _backCameraCount)}'
                                  // B안 ①: 개발 설정이 하나라도 켜졌을 때만 한 줄.
                                  '${_devCaptureLine.isEmpty ? '' : '\n$_devCaptureLine'}'
                                  // T104: 노면 안내가 켜져 있으면 발 앞 칸 비율(%).
                                  '${_surfaceEnabled || _cautionEnabled ? '\n노면 앞: ${_lastSurface?.front ?? '-'}' : ''}',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: _colorTextDim,
                                    fontSize: 16,
                                  ),
                                ),
                                // T129: 촉각 악보(개발 설정에서 켬). 위 글자 줄은
                                // 그대로 두고 그 아래에 붙인다.
                                if (_scoreEnabled)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: HapticScoreView(
                                      timeline: _score,
                                      reducedMotion: reducedMotion,
                                    ),
                                  ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: Text(
                            _strings.cameraGuidanceDisclaimer,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: _colorTextDim,
                                fontSize: 16,
                                height: 1.4),
                          ),
                        ),
                      ],
                      ),
                    ),
                  ),
                  ),

                if (_hasError) Expanded(child: _buildErrorCard()),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 상태를 **형태와 위치**로 그린다 — 색이 전부 사라져도 여섯 상태가 구분되도록.
///
/// 정직성 제약: `Classifier`는 좌표·기하 정보를 내지 않는다. 여기 그려지는
/// 화살표는 실제로 감지된 횡단보도의 위치가 아니라 **분류 결과를 옮긴 안내
/// 기호**다. 화살표는 항상 **가야 할 방향**을 가리키고, 문구가 틀어진 방향을
/// 말한다 (Claude Design 1d).
class StateFieldPainter extends CustomPainter {
  const StateFieldPainter({
    required this.state,
    required this.color,
    this.severe = false,
    this.stripeAngleDegrees,
    this.flowPhase,
    this.projection = const GroundProjection(),
  });

  /// 'front' | 'left' | 'right' | 'approach' | 'none' | 'crossed' | 'nocall' | 'error'
  /// (T103: crossed는 none과 같은 기본 도형·색으로 그린다)
  final String state;
  final Color color;

  /// T63: 심한 이탈일 때 굵고 큰 화살표를 그린다 — 색만으로 강도를 구분하지
  /// 않기 위한 비-색 겹침(redundancy). left/right가 아니면 무시된다.
  final bool severe;

  /// T67: 실시간으로 추정한 횡단보도 줄무늬 기울기(도, 수평 기준).
  ///
  /// 값이 있으면 화살표가 **실제 감지된 횡단보도가 뻗은 방향**(진행 방향)을
  /// 가리키도록 회전한다. null이면(무판정·저신뢰) 회전하지 않고 기존의 고정
  /// 화살표로 되돌아간다 — 모르는 각도를 지어내지 않는다.
  ///
  /// 기하: 줄무늬는 진행 방향과 **수직**이다. 줄무늬 선의 방향이
  /// (cos θ, sin θ)이므로 진행 방향은 (sin θ, −cos θ)이고, 캔버스 회전각은
  /// atan2(−cos θ, sin θ) = θ − π/2 가 된다. θ=0(줄무늬가 화면에서 수평)일 때
  /// −π/2(위쪽) — 기존 'front' 화살표와 정확히 일치한다.
  final double? stripeAngleDegrees;

  /// T78: 0~1을 반복하는 애니메이션 위상. 화살표 몸통을 따라 밝은 띠가
  /// **앞으로 흐르도록** 만든다. null이면 움직임 없이 균일하게 그린다
  /// (모션 감소 설정이 켜졌을 때) — 방향 정보 자체는 그대로 유지된다.
  final double? flowPhase;

  /// T78: 지면 투영 파라미터. 테스트에서 다른 카메라 가정을 넣을 수 있게
  /// 주입 가능하게 둔다.
  final GroundProjection projection;

  static const _pi = 3.1415926535897932;

  /// 몸통을 몇 조각으로 나눠 그릴지 — 조각마다 밝기를 달리해 흐름을 만든다.
  static const _shaftSlices = 14;

  /// T79 -> T85 -> T87: 이전에는 분류기 상태와 각도 부호가 모순이면 각도를
  /// 버리고 평면 화살표로 되돌아갔다. 지금은 방향 자체를 각도가 정하므로
  /// (`DirectionResolver`, T87) 여기 들어오는 상태와 각도는 모순일 수 없다.
  /// 각도만 있으면 지면 화살표를 그 각도로 그린다.
  ///
  /// 화살표가 실제로 회전 가능한 상태인지 — left/right/front에서만,
  /// 각도를 알 때만.
  bool get _tracksStripe =>
      stripeAngleDegrees != null &&
      (state == 'front' || state == 'left' || state == 'right');

  /// 추정 각도를 캔버스 회전각(라디안)으로 바꾼다.
  double get _stripeRotation => stripeAngleDegrees! * _pi / 180 - _pi / 2;

  /// 캔버스에 실제로 그려진 픽셀을 검사하기는 어려우므로, 회전 조건과
  /// 회전각 계산을 테스트에서 직접 확인할 수 있게 노출한다.
  @visibleForTesting
  bool get tracksStripeForTest => _tracksStripe;

  @visibleForTesting
  double get stripeRotationForTest => _stripeRotation;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (state == 'left' || state == 'right') && severe ? 14 : 10
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;

    final baseUnit = size.shortestSide * 0.30;
    final unit = (state == 'left' || state == 'right') && severe
        ? baseUnit * 1.2
        : baseUnit;
    // T67: 각도를 알면 세 상태 모두 화살표가 **감지된 횡단보도가 뻗은
    // 방향**을 가리킨다(실시간 동기화).
    //
    // T72(2026-09-04, 사용자 지시): 화살표를 **세 상태 모두 화면 중앙**에
    // 고정하고 방향(회전)만 바꾼다. 이전에는 이탈 방향으로 위치를 옮겼으나
    // (좌 0.30 / 우 0.70), 사용자가 위치 이동 없이 방향만 바뀌기를 요청했다.
    // 위치라는 채널 하나가 빠지는 대신, 이탈 정보는 색·문구·가장자리
    // 펄스(`CameraScreen._buildEdgePulse`)·음성·진동이 계속 전달하므로
    // 색각이상에서도 중복 채널은 유지된다.
    //
    // T78(2026-09-05, 사용자 지시): 각도를 알면 화살표를 **지면에 눕혀**
    // 그린다. 평면 회전은 원근이 없어 장면과 어긋나 보이기 때문이다
    // (같은 yaw의 지면 직선은 소실점 하나로 모여야 횡단보도와 나란해진다).
    // 투영이 불가능한 경우(수평선 위로 넘어가는 등)에는 아래 기존 평면
    // 화살표로 그대로 되돌아간다 — 모르는 것을 지어내지 않는다.
    if (_paintGroundArrow(canvas, size)) return;

    final center = Offset(size.width / 2, size.height / 2);
    switch (state) {
      case 'front':
        _arrow(canvas, stroke, center, unit,
            _tracksStripe ? _stripeRotation : -_pi / 2);
        break;
      // T79(2026-09-07, 사용자 지시로 T63 결정을 뒤집음): 각도를 모르거나
      // 각도가 경고와 모순될 때의 화살표도 **가야 할 방향**을 가리킨다.
      //
      // T63에서는 이 경우 화살표가 **현재 이탈 방향**(왼쪽 이탈 -> 왼쪽)을
      // 가리켰다. 그런데 T78에서 각도를 알 때의 지면 화살표는 라벨 규약대로
      // **가야 할 방향**(왼쪽 이탈 -> 오른쪽)을 가리키므로, 같은 상태인데도
      // 각도 유무에 따라 화살표가 180도 뒤집히는 모순이 생겼다. 문구
      // ("왼쪽으로 틀어짐 / 오른쪽으로")와도 어긋난다. 그래서 의미를
      // "가야 할 방향" 하나로 통일한다.
      //
      // 이탈 방향 자체는 문구와 색이 계속 전달한다. 가장자리 펄스
      // (`CameraScreen._buildEdgePulse`)도 같은 방향을 가리키게 되어,
      // 목표 방향이 화살표·펄스 두 채널로 겹쳐 전달된다.
      case 'left': // 왼쪽으로 이탈 -> 오른쪽으로 가야 한다
        _arrow(canvas, stroke, center, unit,
            _tracksStripe ? _stripeRotation : 0);
        break;
      case 'right': // 오른쪽으로 이탈 -> 왼쪽으로 가야 한다
        _arrow(canvas, stroke, center, unit,
            _tracksStripe ? _stripeRotation : _pi);
        break;
      case 'approach':
        _thresholdBar(canvas, stroke, size, unit);
        break;
      case 'nocall':
        _hatchedSquare(canvas, stroke, size, unit);
        break;
      default:
        _dashedCircle(canvas, stroke, size, unit);
    }
  }

  /// T78: 지면에 누운 화살표를 그린다. 그렸으면 true.
  ///
  /// 각도를 모르거나(무판정) 상태가 front/left/right가 아니면 그리지 않고,
  /// 투영이 실패해도 그리지 않는다 — 두 경우 모두 호출자가 기존 평면
  /// 화살표로 되돌아간다.
  bool _paintGroundArrow(Canvas canvas, Size size) {
    if (!_tracksStripe) return false;
    if (size.width <= 0 || size.height <= 0) return false;

    final yaw = projection.yawForScreenAngle(stripeAngleDegrees!, size);
    // T63과 같은 취지 — 심한 이탈은 색뿐 아니라 굵기로도 구분한다.
    final widthScale =
        (state == 'left' || state == 'right') && severe ? 1.35 : 1.0;

    final slices = projection.shaftSlices(yaw, size, _shaftSlices,
        widthScale: widthScale);
    final head = projection.headPolygon(yaw, size, widthScale: widthScale);
    if (slices == null || head == null) return false;

    // T209: 밝은 낮 영상 위에서도 화살표 경계가 보이게 어두운 외곽선을 먼저 깐다
    // (모양·색은 그대로, 바깥으로 3px 드러남 — 흰 바탕 대비 21:1).
    var outline = _polygonPath(head);
    for (final sl in slices) {
      outline = Path.combine(PathOperation.union, outline, _polygonPath(sl));
    }
    canvas.drawPath(outline, _outlinePaint(6));

    for (var i = 0; i < slices.length; i++) {
      final t = (i + 0.5) / slices.length;
      canvas.drawPath(
        _polygonPath(slices[i]),
        Paint()
          ..style = PaintingStyle.fill
          ..color = color.withValues(alpha: _shaftAlpha(t)),
      );
    }
    canvas.drawPath(
      _polygonPath(head),
      Paint()
        ..style = PaintingStyle.fill
        ..color = color.withValues(alpha: 0.95),
    );
    return true;
  }

  /// 몸통 조각의 불투명도. [flowPhase]가 있으면 그 위치에 밝은 띠가 생기고,
  /// 위상이 커질수록 띠가 꼬리 -> 머리 방향으로 움직인다.
  double _shaftAlpha(double t) {
    const base = 0.68;
    final phase = flowPhase;
    if (phase == null) return 0.86;
    var d = (t - phase) % 1.0;
    if (d < 0) d += 1.0;
    // 1.0 근처는 다시 0에 가까우므로 양쪽을 더해 띠가 끊기지 않게 한다.
    final glow = math.exp(-(d * d) / 0.02) +
        math.exp(-((d - 1.0) * (d - 1.0)) / 0.02);
    final a = base + 0.30 * glow;
    return a > 1.0 ? 1.0 : a;
  }

  Path _polygonPath(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }

  static Paint _outlinePaint(double width) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeJoin = StrokeJoin.round
    ..color = Colors.black;

  void _arrow(Canvas canvas, Paint p, Offset c, double unit, double rot) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(rot);
    // T209: 어두운 외곽선(선 굵기 + 6) 먼저 — 밝은 영상 위에서도 3:1 이상.
    final o = _outlinePaint(p.strokeWidth + 6)..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(-unit, 0), Offset(unit, 0), o);
    canvas.drawLine(Offset(unit, 0), Offset(unit - unit * 0.5, -unit * 0.5), o);
    canvas.drawLine(Offset(unit, 0), Offset(unit - unit * 0.5, unit * 0.5), o);
    canvas.drawLine(Offset(-unit, 0), Offset(unit, 0), p);
    canvas.drawLine(Offset(unit, 0), Offset(unit - unit * 0.5, -unit * 0.5), p);
    canvas.drawLine(Offset(unit, 0), Offset(unit - unit * 0.5, unit * 0.5), p);
    canvas.restore();
  }

  /// 문턱 막대 — "여기서부터 횡단보도" (중앙 상단).
  void _thresholdBar(Canvas canvas, Paint p, Size size, double unit) {
    final y = size.height * 0.34;
    final cx = size.width / 2;
    canvas.drawLine(Offset(cx - unit, y), Offset(cx + unit, y), p);
    final thin = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = p.color.withValues(alpha: 0.55);
    for (var i = 1; i <= 3; i++) {
      final yy = y + i * (unit * 0.32);
      final w = unit * (1 - i * 0.2);
      canvas.drawLine(Offset(cx - w, yy), Offset(cx + w, yy), thin);
    }
  }

  /// 사선 해칭 사각 — "판정 없음". 채우지 않는다: 비어 있음을 보여준다.
  void _hatchedSquare(Canvas canvas, Paint p, Size size, double unit) {
    final r = Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: unit * 1.8,
      height: unit * 1.8,
    );
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..color = p.color;
    canvas.drawRect(r, outline);
    canvas.save();
    canvas.clipRect(r);
    final hatch = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = p.color.withValues(alpha: 0.6);
    for (var x = r.left - r.height; x < r.right + r.height; x += 16) {
      canvas.drawLine(Offset(x, r.bottom), Offset(x + r.height, r.top), hatch);
    }
    canvas.restore();
  }

  /// 점선 원 — "횡단보도 없음".
  void _dashedCircle(Canvas canvas, Paint p, Size size, double unit) {
    final c = Offset(size.width / 2, size.height / 2);
    final dash = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..color = p.color;
    const segments = 16;
    for (var i = 0; i < segments; i++) {
      final start = (i * 2 * _pi) / segments;
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: unit),
        start,
        (2 * _pi / segments) * 0.55,
        false,
        dash,
      );
    }
  }

  @override
  bool shouldRepaint(covariant StateFieldPainter oldDelegate) {
    return oldDelegate.state != state ||
        oldDelegate.color != color ||
        oldDelegate.severe != severe ||
        oldDelegate.stripeAngleDegrees != stripeAngleDegrees ||
        oldDelegate.flowPhase != flowPhase;
  }
}
