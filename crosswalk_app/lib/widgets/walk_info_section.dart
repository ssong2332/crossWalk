import 'dart:async';

import 'package:flutter/material.dart';

import '../localization/app_strings.dart';
import '../services/feedback_service.dart';
import '../services/voice_search.dart';
import '../services/walk_info.dart';

/// T198: "보행 정보" 칸(T206부터 [DestinationScreen] 안) — 켜기/끄기, 목적지 경로 안내.
/// T205: 목적지는 검색 결과 여러 곳(이름 + 거리)을 보여 주고 읽어서 고르게 한다.
///
/// 기본 꺼짐(위치·네트워크를 쓰므로 사용자가 켤 때만). 앱을 다시 켜면 꺼진다
/// (설정 화면의 다른 값처럼 저장하지 않음).
class WalkInfoSection extends StatefulWidget {
  const WalkInfoSection(
      {super.key, required this.feedback, required this.language});
  final FeedbackService feedback;
  final AppLanguage language;

  @override
  State<WalkInfoSection> createState() => _WalkInfoSectionState();
}

class _WalkInfoSectionState extends State<WalkInfoSection> {
  final _dest = TextEditingController();
  String? _status;
  bool _busy = false;
  final _flight = SingleFlight();
  List<Place> _places = const [];
  // T231: 선택 영역의 지금 항목(0번부터).
  int _pick = 0;

  WalkInfoService get _svc => WalkInfoService.instance;
  bool get _ko => widget.language == AppLanguage.ko;

  String _reason(String why) => switch (why) {
        'no_key' => _ko ? '이 빌드에는 API 키가 없습니다' : 'No API key in this build',
        'location_off' => _ko ? '휴대폰 위치가 꺼져 있습니다' : 'Location is off',
        'permission' => _ko ? '위치 권한이 없습니다' : 'Location permission denied',
        'no_position' => _ko ? '아직 위치를 받지 못했습니다' : 'No position yet',
        'no_place' => _ko ? '목적지를 찾지 못했습니다' : 'Destination not found',
        'not_running' => _ko ? '보행 정보를 먼저 켜세요' : 'Turn on walk info first',
        'mic_permission' => _ko ? '마이크 권한이 없습니다' : 'Microphone permission denied',
        'no_recognizer' => _ko
            ? '이 휴대폰에서는 음성 인식을 쓸 수 없습니다'
            : 'Speech recognition is not available',
        'no_match' => _ko
            ? '말을 알아듣지 못했습니다. 다시 눌러 말하세요'
            : "Didn't catch that. Tap and speak again",
        _ => _ko ? '연결에 실패했습니다' : 'Network error',
      };

  Future<void> _toggle(bool on) async {
    setState(() => _busy = true);
    String? why;
    if (on) {
      why = await _svc.start(widget.feedback);
    } else {
      await _svc.stop();
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = why == null ? null : _reason(why);
    });
    if (why != null) await widget.feedback.announceError(_status!);
  }

  /// T231: 선택 영역 사용법 — 처음 결과 낭독 끝에 붙이고 화면 읽기 라벨로도 쓴다.
  String get _usage => _ko
      ? '화면을 한 번 누르면 다음, 두 번 누르면 선택, 길게 누르면 취소'
      : 'Tap once for next, double tap to choose, long press to cancel';

  /// T231: 낭독은 기다리지 않고, 재생 중인 목록 낭독을 끊는다 — 읽는 동안에도 고를 수 있게.
  void _say(String msg, {bool userRequested = true}) => unawaited(widget.feedback
      .announceRoute(msg, userRequested: userRequested, supersedes: true));

  /// T205: 검색 -> 목록 표시 + 읽기. 키보드 '이동'과 버튼이 겹쳐도 [_flight]로 한 번만.
  /// T231: 낭독은 flight 밖에서 — 전에는 낭독(최대 10초)이 끝날 때까지 목록이 꺼져 있었다.
  Future<void> _search() async {
    final text = _dest.text.trim();
    if (text.isEmpty) return;
    String? msg;
    await _flight.run(() async {
      setState(() => _places = const []);
      final r = await _svc.searchPlaces(text);
      if (!mounted) return;
      final m = r.why != null
          ? _reason(r.why!)
          : '${placesSpeech(r.places, widget.language)}. $_usage';
      msg = m;
      setState(() {
        _places = r.places;
        _pick = 0;
        _status = r.why == null ? null : m;
      });
    });
    if (!mounted) return;
    setState(() {});
    // T207 ①: 사용자가 요청한 목록 낭독 — 무음 예산 밖.
    final m = msg;
    if (m != null) _say(m);
  }

  Future<void> _choose(Place p) async {
    String? msg;
    await _flight.run(() async {
      setState(() {});
      final why = await _svc.startRouteTo(p);
      // 기다리는 사이 안내를 끝냈다 — 실패가 아니므로 말하지 않는다.
      if (!mounted || why == 'stale') return;
      final geo = _svc.nav?.geo;
      final d = geo == null ? 0 : (geo.length / 10).round() * 10;
      final m = why != null
          ? _reason(why)
          : _ko
              ? '${_svc.destName}까지 $d미터, 안내 시작'
              : 'Guiding to ${_svc.destName}, $d meters';
      msg = m;
      setState(() {
        if (why == null) _places = const [];
        _status = m;
      });
    });
    if (!mounted) return;
    setState(() {});
    final m = msg;
    if (m != null) _say(m, userRequested: false);
  }

  /// T231: 말로 검색 — 앱 음성을 멈추고 한 번 들은 문장으로 바로 검색한다.
  Future<void> _voice() async {
    VoiceResult? r;
    await _flight.run(() async {
      setState(() {});
      await widget.feedback.stopSpeech();
      r = await VoiceSearch.listenOnce(_ko ? 'ko_KR' : 'en_US');
    });
    if (!mounted) return;
    setState(() {});
    final res = r;
    if (res == null) return;
    final text = res.text;
    if (text == null) {
      final msg = _reason(res.why ?? 'no_match');
      setState(() => _status = msg);
      // 방금 멈춘 뒤라 P3(announceError)는 최소 간격으로 버려진다 — P1으로 말한다.
      _say(msg);
      return;
    }
    _dest.text = text;
    await _search();
  }

  /// T231: 선택 영역에서 [step]만큼 넘긴다(끝이면 처음으로). [speak]면 그 항목을 읽는다
  /// (화면 읽기 사용 중에는 읽지 않는다 — TalkBack이 바뀐 값을 읽는다).
  void _step(int step, {bool speak = false}) {
    if (_places.isEmpty) return;
    setState(() => _pick = (_pick + step) % _places.length);
    if (speak) _say(placeLabel(_pick, _places[_pick], widget.language));
  }

  void _pickCurrent() {
    if (_pick < _places.length) _choose(_places[_pick]);
  }

  void _cancelPick() {
    final msg = _ko ? '선택을 취소했습니다' : 'Selection canceled';
    setState(() {
      _places = const [];
      _pick = 0;
      _status = msg;
    });
    _say(msg);
  }

  static ButtonStyle _button(Color bg) => FilledButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: Colors.black,
        minimumSize: const Size(48, 56),
        textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      );

  @override
  void dispose() {
    _dest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const note = TextStyle(color: Colors.white70, fontSize: 16);
    final on = _svc.running;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            value: on,
            onChanged: _busy ? null : _toggle,
            contentPadding: EdgeInsets.zero,
            title: Text(_ko ? '보행 정보 (위치 사용)' : 'Walk info (uses location)',
                style: const TextStyle(color: Colors.white)),
            subtitle: Text(
                _ko
                    ? '앞에 횡단보도가 보이면 신호등·음향신호기 정보를 말합니다. 공공데이터가 있는 지역에서만 됩니다.'
                    : 'Says signal info when a crosswalk is ahead, where public data exists.',
                style: note),
          ),
          if (on) ...[
            TextField(
              controller: _dest,
              enabled: !_busy,
              style: destInputStyle,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _search(),
              decoration: destInputDecoration(_ko),
            ),
            // T209: 배경 있는 버튼, 높이 56dp·18sp, 사이 8dp. 글자가 커지면 다음 줄로.
            // 찾기: 검정 on #3AA0FF 7.65:1, 안내 끝: 검정 on 흰색 21:1.
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton(
                style: _button(const Color(0xFF3AA0FF)),
                onPressed: _busy || _flight.busy ? null : _search,
                child: Text(_ko ? '목적지 찾기' : 'Find destination'),
              ),
              // T231: 말로 검색. 검정 on #FFD54F.
              FilledButton.icon(
                style: _button(const Color(0xFFFFD54F)),
                onPressed: _busy || _flight.busy ? null : _voice,
                icon: const Icon(Icons.mic),
                label: Text(_ko ? '말로 검색' : 'Search by voice'),
              ),
              if (_svc.nav != null)
                FilledButton(
                  style: _button(Colors.white),
                  onPressed: () => setState(_svc.stopRoute),
                  child: Text(_ko ? '경로 안내 끝' : 'Stop route'),
                ),
            ]),
            const SizedBox(height: 8),
            if (_places.isNotEmpty)
              PlacePicker(
                labels: [
                  for (var i = 0; i < _places.length; i++)
                    placeLabel(i, _places[i], widget.language)
                ],
                index: _pick,
                usage: _usage,
                onTap: () => _step(1, speak: true),
                onIncrease: () => _step(1),
                onDecrease: () => _step(-1),
                onSelect: _pickCurrent,
                onCancel: _cancelPick,
              ),
            PlaceList(
                places: _places,
                language: widget.language,
                enabled: !_flight.busy,
                onTap: _choose),
          ],
          if (_status != null)
            Text(_status!,
                style: const TextStyle(color: Colors.white70, fontSize: 16)),
        ],
      ),
    );
  }
}

/// T210: 목적지 입력 글자 18sp 흰색(21:1).
const destInputStyle = TextStyle(color: Colors.white, fontSize: 18);

/// T210: 라벨 18sp white70(10.02:1). 떠 있는 라벨은 Flutter가 0.75배로 줄여
/// 그리므로(input_decorator `_kFinalLabelScale`) 22sp로 줘서 보이는 크기 16.5sp.
InputDecoration destInputDecoration(bool ko) => InputDecoration(
      labelText: ko ? '목적지' : 'Destination',
      labelStyle: const TextStyle(color: Colors.white70, fontSize: 18),
      floatingLabelStyle: const TextStyle(color: Colors.white70, fontSize: 22),
    );

/// T205: 목적지 검색 결과 목록 — "1. 이름 … 350미터". 20km 넘는 곳은 거리를 흐리게.
class PlaceList extends StatelessWidget {
  const PlaceList(
      {super.key,
      required this.places,
      required this.language,
      required this.enabled,
      required this.onTap});
  final List<Place> places;
  final AppLanguage language;
  final bool enabled;
  final ValueChanged<Place> onTap;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      for (var i = 0; i < places.length; i++)
        // T206: 화면 읽기로 "1번, 이름, 거리" 한 덩어리 + 버튼으로 읽힌다
        // (TalkBack이 "두 번 탭하여 활성화"를 붙인다).
        Semantics(
          button: true,
          enabled: enabled,
          label: language == AppLanguage.ko
              ? '${i + 1}번, ${places[i].name}, ${placeDistance(places[i].distM, language)}'
              : '${i + 1}, ${places[i].name}, ${placeDistance(places[i].distM, language)}',
          excludeSemantics: true,
          onTap: enabled ? () => onTap(places[i]) : null,
          // T209: 줄 사이 8dp, 줄 높이 48dp 이상(dense 해제).
          child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: ListTile(
          minTileHeight: 48,
          contentPadding: EdgeInsets.zero,
          enabled: enabled,
          onTap: () => onTap(places[i]),
          title: Text('${i + 1}. ${places[i].name}',
              style: const TextStyle(color: Colors.white, fontSize: 18)),
          // T209: 먼 곳(20km 넘음)은 white70, 가까운 곳은 흰색 — 둘 다 7:1 이상.
          trailing: Text(placeDistance(places[i].distM, language),
              style: TextStyle(
                  fontSize: 18,
                  color: places[i].distM > kPlaceFarM
                      ? Colors.white70
                      : Colors.white)),
        ))),
    ]);
  }
}

/// T231: "2번, 이름, 거리" — 선택 영역이 읽고 보여 주는 한 항목.
String placeLabel(int i, Place p, AppLanguage lang) =>
    lang == AppLanguage.ko
        ? '${i + 1}번, ${p.name}, ${placeDistance(p.distM, lang)}'
        : '${i + 1}, ${p.name}, ${placeDistance(p.distM, lang)}';

/// T231: 검색 결과 위의 큰 선택 영역 — 보지 않고 고르기. 한 번 탭 = 다음(읽기),
/// 두 번 탭 = 지금 항목 선택, 길게 = 취소. 화면 읽기(TalkBack)에서는 위·아래로 밀어
/// 넘기고([onIncrease]/[onDecrease]) 두 번 탭해 선택한다. 목록([PlaceList])과 겹치지
/// 않게 위에 둔다(저시력 사용자는 목록을 그대로 누른다).
class PlacePicker extends StatelessWidget {
  const PlacePicker(
      {super.key,
      required this.labels,
      required this.index,
      required this.usage,
      required this.onTap,
      required this.onIncrease,
      required this.onDecrease,
      required this.onSelect,
      required this.onCancel});
  final List<String> labels;
  final int index;
  final String usage;
  final VoidCallback onTap, onIncrease, onDecrease, onSelect, onCancel;

  @override
  Widget build(BuildContext context) {
    final n = labels.length;
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: usage,
      value: labels[index],
      increasedValue: labels[(index + 1) % n],
      decreasedValue: labels[(index - 1) % n],
      onIncrease: onIncrease,
      onDecrease: onDecrease,
      onTap: onSelect,
      onLongPress: onCancel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: onTap,
        onDoubleTap: onSelect,
        onLongPress: onCancel,
        child: Container(
          // 결과 화면의 대부분 — 어디를 눌러도 잡히게. 큰 글자면 더 늘어난다.
          constraints: BoxConstraints(
              minHeight: MediaQuery.sizeOf(context).height * 0.5),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF1E1E1E),
            border: Border.all(color: Colors.white70, width: 2),
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: Alignment.center,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(labels[index],
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text(usage,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 18)),
          ]),
        ),
      ),
    );
  }
}

/// T206: 카메라 화면의 목적지 버튼으로 여는 화면 — 보행 정보 켜기·목적지 검색·안내 끝.
/// 설정 화면과 달리 인식을 멈추지 않는다(T190의 멈춤은 설정 화면에만).
class DestinationScreen extends StatelessWidget {
  const DestinationScreen(
      {super.key, required this.feedback, required this.language});
  final FeedbackService feedback;
  final AppLanguage language;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(language == AppLanguage.ko ? '목적지 안내' : 'Destination'),
      ),
      body: ListView(children: [
        WalkInfoSection(feedback: feedback, language: language),
      ]),
    );
  }
}
