import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import '../localization/app_strings.dart';
import '../services/dev_capture.dart';
import '../services/vib_module.dart';
import '../services/feedback_service.dart';

/// T39: language selection + TTS-rate/vibration-strength sliders + a
/// disabled "screen reader optimization" placeholder.
///
/// The screen-reader toggle is intentionally disabled: docs/Tasks.md T3
/// (accessibility standard) is still ⛔Open Q #5 (undecided by the user),
/// so there is no conformance target yet to implement against.
///
/// Values are pushed to [feedback] immediately so they take effect from
/// the next TTS utterance / vibration onward, for the remainder of the
/// current app session only. There is no persistence (e.g.
/// shared_preferences) in this task's scope — restarting the app resets
/// to the defaults in FeedbackService.
/// T45: commit SHA of the build, injected at compile time by CI
/// (`.github/workflows/build_apk.yml`: `flutter build apk --release
/// --dart-define=BUILD_SHA=${{ github.sha }}`).
///
/// MUST stay in a `const` context: `String.fromEnvironment` only reads the
/// `--dart-define` value when evaluated as a compile-time constant — called
/// as a normal (non-const) expression it silently returns [defaultValue].
///
/// `dev` is the fallback for local builds, which pass no `--dart-define`, so
/// the settings screen never shows a blank identifier.
const String kBuildSha =
    String.fromEnvironment('BUILD_SHA', defaultValue: 'dev');

/// [kBuildSha] shortened to the first 7 characters, the conventional
/// abbreviated-commit length. Shorter values (e.g. the `dev` fallback) are
/// returned unchanged rather than being padded or truncated.
String get buildShaShort =>
    kBuildSha.length > 7 ? kBuildSha.substring(0, 7) : kBuildSha;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.feedback,
    required this.language,
    required this.onLanguageChanged,
    required this.torchEnabled,
    required this.onTorchChanged,
    required this.powerSaveMode,
    required this.onPowerSaveModeChanged,
    this.surfaceGuidanceEnabled = false,
    this.onSurfaceGuidanceChanged,
    this.cautionGuidanceEnabled = false,
    this.onCautionGuidanceChanged,
    this.groundPathEnabled = false,
    this.onGroundPathChanged,
    this.floorSignalEnabled = false,
    this.onFloorSignalChanged,
    this.crosswalkGateEnabled = false,
    this.onCrosswalkGateChanged,
    this.eventLogEnabled = true,
    this.onEventLogChanged,
    this.onShareEventLog,
    this.scoreEnabled = false,
    this.onScoreChanged,
    this.ultraWideEnabled = false,
    this.onUltraWideChanged,
    this.cameraMount = CameraMount.portrait,
    this.onCameraMountChanged,
    this.frameSaveEnabled = false,
    this.onFrameSaveChanged,
    this.onShareFrames,
    this.vibModuleEnabled = false,
    this.onVibModuleChanged,
    this.vibModuleState,
    this.vibModuleWithPhone = false,
    this.onVibModuleWithPhoneChanged,
    this.vibModuleStrength = VibModuleProtocol.defaultStrength,
    this.onVibModuleStrengthChanged,
    this.onVibModuleTest,
    this.vehicleAlertEnabled = true,
    this.onVehicleAlertChanged,
    this.obstacleAlertEnabled = true,
    this.onObstacleAlertChanged,
  });

  final FeedbackService feedback;
  final AppLanguage language;
  final ValueChanged<AppLanguage> onLanguageChanged;

  // T37: current torch/flashlight state (owned by CameraScreen, which owns
  // the live CameraController) and a callback to toggle it. See
  // docs/Tasks.md T37.
  final bool torchEnabled;
  final Future<void> Function(bool enabled) onTorchChanged;

  // T63: 카메라 프리뷰 렌더링 여부(owned by CameraScreen — 프리뷰를
  // Scaffold body의 Stack에 얹는 주체가 CameraScreen이므로).
  final bool powerSaveMode;
  final ValueChanged<bool> onPowerSaveModeChanged;

  // T104: 노면 안내(실험, 기본 꺼짐). 콜백이 없으면 스위치를 그리지 않는다.
  final bool surfaceGuidanceEnabled;
  final ValueChanged<bool>? onSurfaceGuidanceChanged;

  // T105: 주의 구역 안내(실험, 기본 꺼짐, 노면 안내와 별도 스위치 — 사용자 확정 Q4).
  // 콜백이 없으면 스위치를 그리지 않는다.
  final bool cautionGuidanceEnabled;
  final ValueChanged<bool>? onCautionGuidanceChanged;

  // T246: 카메라 노면 위 길 표시(실험, 기본 꺼짐). 콜백이 없으면 스위치를 그리지 않는다.
  final bool groundPathEnabled;
  final ValueChanged<bool>? onGroundPathChanged;

  /// T256: 바닥 신호등 색 안내(실험, 기본 꺼짐). null이면 스위치를 숨긴다.
  final bool floorSignalEnabled;
  final ValueChanged<bool>? onFloorSignalChanged;

  // T125: 노면 횡단보도 확인(실험, 시험용 앱은 기본 켬 — `crosswalk_surface_gate.dart`).
  // 콜백이 없으면 스위치를 그리지 않는다.
  final bool crosswalkGateEnabled;
  final ValueChanged<bool>? onCrosswalkGateChanged;

  // T106: 개발용 기록(기본 켬, 사용자 확정 Q3). 콜백이 없으면 이 구역을 그리지 않는다.
  // [onShareEventLog]는 성공이면 null, 실패·빈 기록이면 띄울 문구를 돌려준다.
  final bool eventLogEnabled;
  final ValueChanged<bool>? onEventLogChanged;
  final Future<String?> Function()? onShareEventLog;

  // T129: 촉각 악보(개발, 기본 꺼짐). 콜백이 없으면 이 줄을 그리지 않는다.
  final bool scoreEnabled;
  final ValueChanged<bool>? onScoreChanged;

  // B안 ①: 데이터 수집용 개발 설정(모두 기본 꺼짐, `dev_capture.dart`).
  // [onUltraWideChanged]가 없으면 이 구역을 그리지 않는다.
  // [onShareFrames]는 성공이면 null, 실패·빈 저장이면 띄울 문구를 돌려준다.
  final bool ultraWideEnabled;
  final ValueChanged<bool>? onUltraWideChanged;
  final CameraMount cameraMount;
  final ValueChanged<CameraMount>? onCameraMountChanged;
  final bool frameSaveEnabled;
  final ValueChanged<bool>? onFrameSaveChanged;
  final Future<String?> Function()? onShareFrames;

  // T153: BLE 좌우 진동 모듈(개발, 기본 꺼짐). [onVibModuleChanged]가 없으면 이 구역을
  // 그리지 않는다. [vibModuleState]는 연결 상태 표시용, [onVibModuleTest]는 kind
  // (test_left/test_right/test_both)를 받아 착용 시험 진동을 낸다.
  final bool vibModuleEnabled;
  final ValueChanged<bool>? onVibModuleChanged;
  final ValueListenable<VibLinkState>? vibModuleState;
  final bool vibModuleWithPhone;
  final ValueChanged<bool>? onVibModuleWithPhoneChanged;
  final int vibModuleStrength;
  final ValueChanged<int>? onVibModuleStrengthChanged;
  final ValueChanged<String>? onVibModuleTest;

  // T232: 차량 접근 알림(기본 켬). 콜백이 없으면 스위치를 그리지 않는다.
  final bool vehicleAlertEnabled;
  final ValueChanged<bool>? onVehicleAlertChanged;

  // T233: 장애물 진동 알림(기본 켬). 콜백이 없으면 스위치를 그리지 않는다.
  final bool obstacleAlertEnabled;
  final ValueChanged<bool>? onObstacleAlertChanged;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // T38's interactive-element accent color, reused here per the approved
  // mockup guidance (docs/Tasks.md T39).
  static const _colorAccent = Color(0xFF3AA0FF);
  // T46: dark text/icons drawn on top of _colorAccent (white-on-accent
  // ~2.74:1 fails WCAG AA). T209: navy #08182A (6.52:1) -> black (7.65:1)
  // to reach AAA 7:1.
  static const _colorAccentOnText = Colors.black;

  late AppLanguage _language;
  late AppStrings _strings;
  late double _speechRate;
  late int _vibrationDurationMs;
  late bool _torchEnabled;
  late bool _powerSaveMode;
  late bool _surfaceGuidance;
  late bool _cautionGuidance;
  late bool _groundPath;
  late bool _floorSignal;
  late bool _crosswalkGate;
  late bool _eventLog;
  bool _sharingLog = false;
  late bool _score;
  late bool _ultraWide;
  late CameraMount _mount;
  late bool _frameSave;
  bool _sharingFrames = false;
  bool _devExpanded = false;
  late bool _vibModule;
  late bool _vibModuleWithPhone;
  late int _vibModuleStrength;
  late bool _vehicleAlert;
  late bool _obstacleAlert;

  @override
  void initState() {
    super.initState();
    _language = widget.language;
    _strings = AppStrings.of(_language);
    _speechRate = widget.feedback.speechRate;
    _vibrationDurationMs = widget.feedback.vibrationDurationMs;
    _torchEnabled = widget.torchEnabled;
    _powerSaveMode = widget.powerSaveMode;
    _surfaceGuidance = widget.surfaceGuidanceEnabled;
    _cautionGuidance = widget.cautionGuidanceEnabled;
    _groundPath = widget.groundPathEnabled;
    _floorSignal = widget.floorSignalEnabled;
    _crosswalkGate = widget.crosswalkGateEnabled;
    _eventLog = widget.eventLogEnabled;
    _score = widget.scoreEnabled;
    _ultraWide = widget.ultraWideEnabled;
    _mount = widget.cameraMount;
    _frameSave = widget.frameSaveEnabled;
    _vibModule = widget.vibModuleEnabled;
    _vibModuleWithPhone = widget.vibModuleWithPhone;
    _vibModuleStrength = widget.vibModuleStrength;
    _vehicleAlert = widget.vehicleAlertEnabled;
    _obstacleAlert = widget.obstacleAlertEnabled;
  }

  void _selectLanguage(AppLanguage language) {
    if (language == _language) return;
    setState(() {
      _language = language;
      _strings = AppStrings.of(language);
    });
    unawaited(widget.feedback.updateLanguage(language));
    widget.onLanguageChanged(language);
  }

  void _changeSpeechRate(double rate) {
    setState(() => _speechRate = rate);
    unawaited(widget.feedback.updateSpeechRate(rate));
  }

  void _changeVibrationDuration(double milliseconds) {
    final rounded = milliseconds.round();
    setState(() => _vibrationDurationMs = rounded);
    widget.feedback.updateVibrationDuration(rounded);
  }

  // T37: optimistic update, same convention as the other settings above —
  // if the underlying `setFlashMode` call fails (e.g. unsupported device),
  // this local toggle can end up out of sync with the real hardware state
  // until the screen is reopened; acceptable for a best-effort convenience
  // feature, not a safety-critical path.
  void _toggleTorch(bool value) {
    setState(() => _torchEnabled = value);
    unawaited(widget.onTorchChanged(value));
  }

  void _togglePowerSave(bool value) {
    setState(() => _powerSaveMode = value);
    widget.onPowerSaveModeChanged(value);
  }

  void _toggleVehicleAlert(bool value) {
    setState(() => _vehicleAlert = value);
    widget.onVehicleAlertChanged?.call(value);
  }

  void _toggleObstacleAlert(bool value) {
    setState(() => _obstacleAlert = value);
    widget.onObstacleAlertChanged?.call(value);
  }

  void _toggleSurfaceGuidance(bool value) {
    setState(() => _surfaceGuidance = value);
    widget.onSurfaceGuidanceChanged?.call(value);
  }

  void _toggleCautionGuidance(bool value) {
    setState(() => _cautionGuidance = value);
    widget.onCautionGuidanceChanged?.call(value);
  }

  void _toggleFloorSignal(bool value) {
    setState(() => _floorSignal = value);
    widget.onFloorSignalChanged?.call(value);
  }

  void _toggleGroundPath(bool value) {
    setState(() => _groundPath = value);
    widget.onGroundPathChanged?.call(value);
  }

  void _toggleCrosswalkGate(bool value) {
    setState(() => _crosswalkGate = value);
    widget.onCrosswalkGateChanged?.call(value);
  }

  void _toggleEventLog(bool value) {
    setState(() => _eventLog = value);
    widget.onEventLogChanged?.call(value);
  }

  void _toggleScore(bool value) {
    setState(() => _score = value);
    widget.onScoreChanged?.call(value);
  }

  Future<void> _shareEventLog() async {
    final share = widget.onShareEventLog;
    if (share == null || _sharingLog) return;
    setState(() => _sharingLog = true);
    final message = await share();
    if (!mounted) return;
    setState(() => _sharingLog = false);
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _toggleUltraWide(bool value) {
    setState(() => _ultraWide = value);
    widget.onUltraWideChanged?.call(value);
  }

  void _selectMount(CameraMount mount) {
    if (mount == _mount) return;
    setState(() => _mount = mount);
    widget.onCameraMountChanged?.call(mount);
  }

  void _toggleFrameSave(bool value) {
    setState(() => _frameSave = value);
    widget.onFrameSaveChanged?.call(value);
  }

  Future<void> _shareFrames() async {
    final share = widget.onShareFrames;
    if (share == null || _sharingFrames) return;
    setState(() => _sharingFrames = true);
    final message = await share();
    if (!mounted) return;
    setState(() => _sharingFrames = false);
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _toggleVibModule(bool value) {
    setState(() => _vibModule = value);
    widget.onVibModuleChanged?.call(value);
  }

  void _toggleVibModuleWithPhone(bool value) {
    setState(() => _vibModuleWithPhone = value);
    widget.onVibModuleWithPhoneChanged?.call(value);
  }

  void _selectVibModuleStrength(int value) {
    if (value == _vibModuleStrength) return;
    setState(() => _vibModuleStrength = value);
    widget.onVibModuleStrengthChanged?.call(value);
  }

  String _vibModuleStateText(VibLinkState state) {
    switch (state) {
      case VibLinkState.off:
        return _strings.vibModuleStateOff;
      case VibLinkState.searching:
        return _strings.vibModuleStateSearching;
      case VibLinkState.connected:
        return _strings.vibModuleStateConnected;
      case VibLinkState.lost:
        return _strings.vibModuleStateLost;
      case VibLinkState.denied:
        return _strings.vibModuleStateDenied;
    }
  }

  // T153: 진동 모듈 구역. 시험 버튼·세기·폰 함께는 설정을 켰을 때만 그린다.
  Widget _buildVibModuleSection() {
    const noteStyle = TextStyle(color: Colors.white70, fontSize: 16);
    final stateListenable = widget.vibModuleState;
    final buttonStyle = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: const BorderSide(color: Colors.white38),
      minimumSize: const Size(48, 48),
    );
    final levels = VibModuleProtocol.strengthLevels;
    final strengthLabels = [
      _strings.settingsVibModuleStrengthLow,
      _strings.settingsVibModuleStrengthMid,
      _strings.settingsVibModuleStrengthHigh,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            value: _vibModule,
            onChanged: _toggleVibModule,
            activeColor: _colorAccent,
            contentPadding: EdgeInsets.zero,
            title: Text(_strings.settingsVibModuleLabel,
                style: const TextStyle(color: Colors.white70)),
            subtitle: Text(_strings.settingsVibModuleNote, style: noteStyle),
          ),
          if (_vibModule && stateListenable != null)
            ValueListenableBuilder<VibLinkState>(
              valueListenable: stateListenable,
              builder: (context, state, _) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                // T209: 연결 상태가 바뀌면 화면 읽기가 알린다.
                child: Semantics(
                  liveRegion: true,
                  child: Text(_vibModuleStateText(state),
                      style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
          if (_vibModule) ...[
            if (widget.onVibModuleWithPhoneChanged != null)
              SwitchListTile(
                value: _vibModuleWithPhone,
                onChanged: _toggleVibModuleWithPhone,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(_strings.settingsVibModuleWithPhoneLabel,
                    style: const TextStyle(color: Colors.white70)),
                subtitle: Text(_strings.settingsVibModuleWithPhoneNote,
                    style: noteStyle),
              ),
            if (widget.onVibModuleStrengthChanged != null) ...[
              const SizedBox(height: 8),
              Text(_strings.settingsVibModuleStrengthLabel,
                  style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                segments: [
                  for (var i = 0; i < levels.length; i++)
                    ButtonSegment(
                        value: levels[i], label: Text(strengthLabels[i])),
                ],
                selected: {_vibModuleStrength},
                onSelectionChanged: (selection) =>
                    _selectVibModuleStrength(selection.first),
                style: SegmentedButton.styleFrom(
                  backgroundColor: Colors.black,
                  selectedBackgroundColor: _colorAccent,
                  selectedForegroundColor: _colorAccentOnText,
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white38),
                ),
              ),
            ],
            if (widget.onVibModuleTest != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => widget.onVibModuleTest!('test_left'),
                    style: buttonStyle,
                    child: Text(_strings.settingsVibModuleTestLeft),
                  ),
                  OutlinedButton(
                    onPressed: () => widget.onVibModuleTest!('test_right'),
                    style: buttonStyle,
                    child: Text(_strings.settingsVibModuleTestRight),
                  ),
                  OutlinedButton(
                    onPressed: () => widget.onVibModuleTest!('test_both'),
                    style: buttonStyle,
                    child: Text(_strings.settingsVibModuleTestBoth),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildDevCaptureSection() {
    const noteStyle = TextStyle(color: Colors.white70, fontSize: 16);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            value: _ultraWide,
            onChanged: _toggleUltraWide,
            activeColor: _colorAccent,
            contentPadding: EdgeInsets.zero,
            title: Text(_strings.settingsUltraWideLabel,
                style: const TextStyle(color: Colors.white70)),
            subtitle: Text(_strings.settingsUltraWideNote, style: noteStyle),
          ),
          if (widget.onCameraMountChanged != null) ...[
            const SizedBox(height: 8),
            Text(_strings.settingsMountLabel,
                style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 8),
            SegmentedButton<CameraMount>(
              segments: [
                ButtonSegment(
                  value: CameraMount.portrait,
                  label: Text(_strings.settingsMountPortrait),
                ),
                ButtonSegment(
                  value: CameraMount.landscapeTopLeft,
                  label: Text(_strings.settingsMountTopLeft),
                ),
                ButtonSegment(
                  value: CameraMount.landscapeTopRight,
                  label: Text(_strings.settingsMountTopRight),
                ),
              ],
              selected: {_mount},
              onSelectionChanged: (selection) => _selectMount(selection.first),
              style: SegmentedButton.styleFrom(
                backgroundColor: Colors.black,
                selectedBackgroundColor: _colorAccent,
                selectedForegroundColor: _colorAccentOnText,
                foregroundColor: Colors.white70,
                side: const BorderSide(color: Colors.white38),
              ),
            ),
            const SizedBox(height: 4),
            Text(_strings.settingsMountNote, style: noteStyle),
          ],
          if (widget.onFrameSaveChanged != null) ...[
            SwitchListTile(
              value: _frameSave,
              onChanged: _toggleFrameSave,
              activeColor: _colorAccent,
              contentPadding: EdgeInsets.zero,
              title: Text(_strings.settingsFrameSaveLabel,
                  style: const TextStyle(color: Colors.white70)),
              subtitle: Text(_strings.settingsFrameSaveNote, style: noteStyle),
            ),
            if (widget.onShareFrames != null)
              OutlinedButton.icon(
                onPressed: _sharingFrames ? null : _shareFrames,
                icon: const Icon(Icons.share_outlined, size: 18),
                label: Text(_strings.settingsFrameShare),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white38),
                  minimumSize: const Size(48, 48),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // T209: '개발자' 묶음. 머리글 56dp·18sp, 화면 읽기는 "개발자, 접힘/펼침".
  Widget _buildDevGroup(List<Widget> children) {
    final ko = _language == AppLanguage.ko;
    final title = ko ? '개발자' : 'Developer';
    final state = _devExpanded
        ? (ko ? '펼침' : 'expanded')
        : (ko ? '접힘' : 'collapsed');
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: ExpansionTile(
        minTileHeight: 56,
        iconColor: Colors.white,
        collapsedIconColor: Colors.white,
        shape: const Border(top: BorderSide(color: Colors.white38)),
        collapsedShape: const Border(top: BorderSide(color: Colors.white38)),
        onExpansionChanged: (v) => setState(() => _devExpanded = v),
        title: Semantics(
          label: '$title, $state',
          excludeSemantics: true,
          child: Text(
            title,
            style: const TextStyle(
                color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
          ),
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        // 안쪽 구역 제목이 머리글 이름에 합쳐져 읽히지 않게 각자 노드로.
        children: [for (final c in children) Semantics(container: true, child: c)],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        title,
        style: const TextStyle(
          color: _colorAccent,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(_strings.settingsTitle),
      ),
      body: ListView(
        children: [
          _buildSectionHeader(_strings.settingsLanguageSectionHeader),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<AppLanguage>(
              segments: [
                ButtonSegment(
                  value: AppLanguage.ko,
                  label: Text(_strings.settingsLanguageKorean),
                ),
                ButtonSegment(
                  value: AppLanguage.en,
                  label: Text(_strings.settingsLanguageEnglish),
                ),
              ],
              selected: {_language},
              onSelectionChanged: (selection) =>
                  _selectLanguage(selection.first),
              style: SegmentedButton.styleFrom(
                backgroundColor: Colors.black,
                selectedBackgroundColor: _colorAccent,
                selectedForegroundColor: _colorAccentOnText,
                foregroundColor: Colors.white70,
                side: const BorderSide(color: Colors.white38),
              ),
            ),
          ),
          _buildSectionHeader(_strings.settingsVoiceVibrationSectionHeader),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_strings.settingsTtsRateLabel,
                        style: const TextStyle(color: Colors.white70)),
                    Text(_speechRate.toStringAsFixed(1),
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w800)),
                  ],
                ),
                // T209: 화면 읽기가 "TTS 속도, 0.5"처럼 기능명과 값을 함께 읽게 한다.
                MergeSemantics(
                  child: Semantics(
                    label: _strings.settingsTtsRateLabel,
                    child: Slider(
                      value: _speechRate,
                      min: 0.1,
                      max: 1.0,
                      divisions: 9,
                      activeColor: _colorAccent,
                      label: _speechRate.toStringAsFixed(1),
                      semanticFormatterCallback: (v) => v.toStringAsFixed(1),
                      onChanged: _changeSpeechRate,
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_strings.settingsTtsRateSlowLabel,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 16)),
                    Text(_strings.settingsTtsRateFastLabel,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 16)),
                  ],
                ),
                const SizedBox(height: 12),
                // The slider still adjusts the vibration's actual duration
                // in milliseconds under the hood (FeedbackService's
                // `_vibrationDurationMs`) — Claude Design's imported UI
                // labels this "strength" with 약하게/강하게 sub-labels
                // rather than the raw ms unit, so the raw value is now
                // shown as a supporting detail rather than the primary
                // label (kept, not removed — still literally the unit
                // being changed).
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_strings.settingsVibrationStrengthLabel,
                        style: const TextStyle(color: Colors.white70)),
                    Text('${_vibrationDurationMs}ms',
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w800)),
                  ],
                ),
                MergeSemantics(
                  child: Semantics(
                    label: _strings.settingsVibrationStrengthLabel,
                    child: Slider(
                      value: _vibrationDurationMs.toDouble(),
                      min: 200,
                      max: 1000,
                      divisions: 8,
                      activeColor: _colorAccent,
                      label: '${_vibrationDurationMs}ms',
                      semanticFormatterCallback: (v) =>
                          _language == AppLanguage.ko
                              ? '${v.round()}밀리초'
                              : '${v.round()} milliseconds',
                      onChanged: _changeVibrationDuration,
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_strings.settingsVibrationWeakLabel,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 16)),
                    Text(_strings.settingsVibrationStrongLabel,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 16)),
                  ],
                ),
              ],
            ),
          ),
          if (widget.onVehicleAlertChanged != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SwitchListTile(
                value: _vehicleAlert,
                onChanged: _toggleVehicleAlert,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _strings.settingsVehicleAlertLabel,
                  style: const TextStyle(color: Colors.white70),
                ),
                subtitle: Text(
                  _strings.settingsVehicleAlertNote,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          if (widget.onObstacleAlertChanged != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SwitchListTile(
                value: _obstacleAlert,
                onChanged: _toggleObstacleAlert,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _strings.settingsObstacleAlertLabel,
                  style: const TextStyle(color: Colors.white70),
                ),
                subtitle: Text(
                  _strings.settingsObstacleAlertNote,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          _buildSectionHeader(_strings.settingsBatterySectionHeader),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SwitchListTile(
              value: _powerSaveMode,
              onChanged: _togglePowerSave,
              activeColor: _colorAccent,
              contentPadding: EdgeInsets.zero,
              title: Text(
                _strings.settingsPowerSaveLabel,
                style: const TextStyle(color: Colors.white70),
              ),
              subtitle: Text(
                _strings.settingsPowerSaveNote,
                style: const TextStyle(color: Colors.white70, fontSize: 16),
              ),
            ),
          ),
          if (widget.onSurfaceGuidanceChanged != null ||
              widget.onCautionGuidanceChanged != null ||
              widget.onGroundPathChanged != null ||
              widget.onFloorSignalChanged != null)
            _buildSectionHeader(_strings.settingsExperimentalSectionHeader),
          if (widget.onSurfaceGuidanceChanged != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SwitchListTile(
                value: _surfaceGuidance,
                onChanged: _toggleSurfaceGuidance,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _strings.settingsSurfaceGuidanceLabel,
                  style: const TextStyle(color: Colors.white70),
                ),
                subtitle: Text(
                  _strings.settingsSurfaceGuidanceNote,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          ],
          if (widget.onCautionGuidanceChanged != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SwitchListTile(
                value: _cautionGuidance,
                onChanged: _toggleCautionGuidance,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _strings.settingsCautionGuidanceLabel,
                  style: const TextStyle(color: Colors.white70),
                ),
                subtitle: Text(
                  _strings.settingsCautionGuidanceNote,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          ],
          if (widget.onGroundPathChanged != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SwitchListTile(
                value: _groundPath,
                onChanged: _toggleGroundPath,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _strings.settingsGroundPathLabel,
                  style: const TextStyle(color: Colors.white70),
                ),
                subtitle: Text(
                  _strings.settingsGroundPathNote,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          if (widget.onFloorSignalChanged != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SwitchListTile(
                value: _floorSignal,
                onChanged: _toggleFloorSignal,
                activeColor: _colorAccent,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _strings.settingsFloorSignalLabel,
                  style: const TextStyle(color: Colors.white70),
                ),
                subtitle: Text(
                  _strings.settingsFloorSignalNote,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          if (widget.onVibModuleChanged != null) ...[
            _buildSectionHeader(_strings.settingsVibModuleSectionHeader),
            _buildVibModuleSection(),
          ],
          // T206: 보행 정보·목적지 입력은 카메라 화면의 목적지 버튼(DestinationScreen)으로 옮김.
          _buildSectionHeader(_strings.settingsLowLightSectionHeader),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SwitchListTile(
              value: _torchEnabled,
              onChanged: _toggleTorch,
              activeColor: _colorAccent,
              contentPadding: EdgeInsets.zero,
              title: Text(
                _strings.settingsTorchLabel,
                style: const TextStyle(color: Colors.white70),
              ),
              subtitle: Text(
                _strings.settingsTorchNote,
                style: const TextStyle(color: Colors.white70, fontSize: 16),
              ),
            ),
          ),
          // T209(사용자 결정 "개발용 항목은 맨 아래 개발자 묶음으로 접어줘"): 개발용 항목을
          // 한 묶음으로, 매번 접힌 채 시작(설정은 저장하지 않음).
          // T210: 동작하지 않는 자리표시 '화면 읽기 프로그램 최적화'도 일반 화면에서 빼
          // 묶음 맨 앞에 둔다(항상 있으므로 묶음도 항상 그린다).
          _buildDevGroup([
                    _buildSectionHeader(_strings.settingsAccessibilitySectionHeader),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SwitchListTile(
                        value: false,
                        onChanged: null,
                        activeColor: _colorAccent,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          _strings.settingsScreenReaderOptimizationLabel,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        subtitle: Text(
                          _strings.settingsScreenReaderOptimizationNote,
                          style: const TextStyle(color: Colors.white70, fontSize: 16),
                        ),
                      ),
                    ),
                    if (widget.onCrosswalkGateChanged != null) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: SwitchListTile(
                          value: _crosswalkGate,
                          onChanged: _toggleCrosswalkGate,
                          activeColor: _colorAccent,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            _strings.settingsCrosswalkGateLabel,
                            style: const TextStyle(color: Colors.white70),
                          ),
                          subtitle: Text(
                            _strings.settingsCrosswalkGateNote,
                            style: const TextStyle(color: Colors.white70, fontSize: 16),
                          ),
                        ),
                      ),
                    ],
                    if (widget.onEventLogChanged != null) ...[
                      _buildSectionHeader(_strings.settingsDevLogSectionHeader),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              value: _eventLog,
                              onChanged: _toggleEventLog,
                              activeColor: _colorAccent,
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                _strings.settingsDevLogLabel,
                                style: const TextStyle(color: Colors.white70),
                              ),
                              subtitle: Text(
                                _strings.settingsDevLogNote,
                                style:
                                    const TextStyle(color: Colors.white70, fontSize: 16),
                              ),
                            ),
                            if (widget.onScoreChanged != null)
                              SwitchListTile(
                                value: _score,
                                onChanged: _toggleScore,
                                activeColor: _colorAccent,
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  _strings.settingsScoreLabel,
                                  style: const TextStyle(color: Colors.white70),
                                ),
                                subtitle: Text(
                                  _strings.settingsScoreNote,
                                  style: const TextStyle(
                                      color: Colors.white70, fontSize: 16),
                                ),
                              ),
                            if (widget.onShareEventLog != null)
                              OutlinedButton.icon(
                                onPressed: _sharingLog ? null : _shareEventLog,
                                icon: const Icon(Icons.share_outlined, size: 18),
                                label: Text(_strings.settingsDevLogShare),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(color: Colors.white38),
                                  minimumSize: const Size(48, 48),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (widget.onUltraWideChanged != null) ...[
                      _buildSectionHeader(_strings.settingsDevCaptureSectionHeader),
                      _buildDevCaptureSection(),
                    ],
          ]),
          const SizedBox(height: 24),
          _buildBuildIdentifier(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(_strings.settingsDataCredit,
                style: const TextStyle(color: Colors.white70, fontSize: 16)),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  // T45: build identifier (short commit SHA) so a user can tell which build
  // is installed on the device. Intentionally NOT hidden from screen
  // readers: this app's primary users are blind, and reporting "which build
  // am I on" is a prerequisite for support. The Semantics label carries the
  // "빌드"/"Build" context word so the SHA is not announced as a bare string.
  Widget _buildBuildIdentifier() {
    final text = '${_strings.settingsBuildLabel} $buildShaShort';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Semantics(
        label: text,
        excludeSemantics: true,
        child: Text(
          text,
          style: const TextStyle(color: Colors.white70, fontSize: 16),
        ),
      ),
    );
  }
}
