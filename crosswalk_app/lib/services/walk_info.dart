import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:geolocator/geolocator.dart';
import 'package:meta/meta.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../localization/app_strings.dart';
import 'audio_policy.dart';
import 'crossing_start_gate.dart';
import 'event_log.dart';
import 'feedback_service.dart';
import 'route_nav.dart';

/// T198(사용자 결정 2026-11-24): 보행 정보 — 주변 횡단보도의 신호등·음향신호기
/// 정보와 티맵 보행자 경로의 "앞 횡단보도" 안내.
///
/// 키는 CI 비밀값을 `--dart-define`으로 넣는다(build_apk.yml). APK에서 꺼낼 수
/// 있다는 위험은 사용자가 감수했다(공개 저장소, Free 요금제라 과금 없음).
/// shortcut: 키가 앱 안에 있다, 출시 전에 서버 경유로 바꾼다.
const String kTmapKey = String.fromEnvironment('TMAP_KEY');
const String kDataGoKrKey = String.fromEnvironment('DATA_GO_KR_KEY');
const String kGgKey = String.fromEnvironment('GG_KEY');

/// 주변 횡단보도 정보 판정 반경(m) — 판정표 1·2행.
const double kCrosswalkInfoRadiusM = 30;

/// 위치가 이보다 오래되면 주변 정보를 말하지 않는다(엉뚱한 곳 정보 방지).
const Duration kPositionMaxAge = Duration(seconds: 20);

/// 지도·공공데이터의 횡단보도 한 곳. null = 정보 없음.
@immutable
class CrosswalkInfo {
  final double lat;
  final double lon;
  final bool? signal;
  final bool? sound;
  final String src;
  const CrosswalkInfo(this.lat, this.lon,
      {this.signal, this.sound, required this.src});
}

bool? ynOrNull(Object? v) {
  final s = v?.toString().trim().toUpperCase();
  if (s == 'Y') return true;
  if (s == 'N') return false;
  return null;
}

/// 두 좌표 사이 거리(m, 하버사인).
double distanceM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLon = rad(lon2 - lon1);
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(rad(lat1)) *
          math.cos(rad(lat2)) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.asin(math.sqrt(a));
}

/// [maxM] 안에서 가장 가까운 지점. 없으면 null.
CrosswalkInfo? nearestWithin(
    Iterable<CrosswalkInfo> items, double lat, double lon, double maxM) {
  CrosswalkInfo? best;
  var bestD = maxM;
  for (final c in items) {
    final d = distanceM(lat, lon, c.lat, c.lon);
    if (d <= bestD) {
      best = c;
      bestD = d;
    }
  }
  return best;
}

double? _num(Object? v) => v == null ? null : double.tryParse(v.toString());

/// 전국횡단보도표준데이터 한 행.
CrosswalkInfo? parseStdRow(Map<String, dynamic> r) {
  final lat = _num(r['latitude']);
  final lon = _num(r['longitude']);
  if (lat == null || lon == null) return null;
  return CrosswalkInfo(lat, lon,
      signal: ynOrNull(r['tfclghtYn']),
      sound: ynOrNull(r['sondSgngnrYn']),
      src: 'std');
}

/// 경기데이터드림 Signlamp 한 행 — 신호등 자리이므로 signal은 true.
CrosswalkInfo? parseSignlampRow(Map<String, dynamic> r) {
  final lat = _num(r['REFINE_WGS84_LAT']);
  final lon = _num(r['REFINE_WGS84_LOGT']);
  if (lat == null || lon == null) return null;
  return CrosswalkInfo(lat, lon,
      signal: true,
      sound: ynOrNull(r['BLINDPSN_SOUND_MACHIN_YN']),
      src: 'signlamp');
}

/// 보행 정보 문장(한국어·영어). app_strings의 고정 문장과 달리 숫자가 들어가서
/// 여기 함수로 둔다.
class WalkStrings {
  final AppLanguage lang;
  const WalkStrings(this.lang);
  bool get _ko => lang == AppLanguage.ko;

  /// 판정표: 신호등 없음이면 음향신호기는 말하지 않는다. 음향신호기 값이
  /// 비었으면 "정보 없음"(조사: 신호등 있는 곳의 58%가 비어 있음).
  String info(CrosswalkInfo c) {
    final parts = <String>[];
    if (c.signal == true) parts.add(_ko ? '신호등 있음' : 'signal');
    if (c.signal == false) parts.add(_ko ? '신호등 없음' : 'no signal');
    if (c.signal != false) {
      parts.add(c.sound == true
          ? (_ko ? '음향신호기 있음' : 'audible signal')
          : c.sound == false
              ? (_ko ? '음향신호기 없음' : 'no audible signal')
              : (_ko ? '음향신호기 정보 없음' : 'audible signal unknown'));
    }
    return parts.join(', ');
  }
}

/// T205: 목적지 검색 결과 수.
const int kPlaceCount = 5;

/// T254: 가까운 곳 검색 반경(km) — 티맵 허용 최댓값.
const int kPlaceRadiusKm = 33;

/// T205: 이보다 먼 검색 결과(m)는 목록에서 거리를 흐리게 보인다.
const double kPlaceFarM = 20000;

/// T205: 목적지 검색 결과 한 곳. [distM] = 현재 위치에서 직선 거리(m).
@immutable
class Place {
  final String name;
  final double lat;
  final double lon;
  final double distM;
  const Place(this.name, this.lat, this.lon, this.distM);
}

/// T254: 검색어의 낱말이 이름에 모두 들어 있는지(대소문자·띄어쓰기 무시).
bool nameMatches(Place p, String keyword) {
  final name = p.name.toLowerCase().replaceAll(' ', '');
  return keyword.toLowerCase().trim().split(RegExp(r'\s+')).every(name.contains);
}

/// T254: 가까운 곳([near])부터 [kPlaceCount]곳. 이름이 맞는 곳을 먼저 — 티맵은 주소·업종이
/// 맞는 곳도 준다. 이름 맞는 가까운 곳이 없으면 전국 결과([wide])에 두 자리 이상 남긴다.
List<Place> orderPlaces(List<Place> near, List<Place> wide, String keyword) {
  final close = [...near]..sort((a, b) => a.distM.compareTo(b.distM));
  final named = close.where((p) => nameMatches(p, keyword));
  if (named.isNotEmpty) {
    return [...named, ...close.where((p) => !nameMatches(p, keyword))]
        .take(kPlaceCount)
        .toList();
  }
  final out = close.take(wide.isEmpty ? kPlaceCount : kPlaceCount - 2).toList();
  for (final p in wide) {
    if (out.length < kPlaceCount &&
        !out.any((o) => o.name == p.name && o.distM == p.distM)) {
      out.add(p);
    }
  }
  return out..sort((a, b) => a.distM.compareTo(b.distM));
}

/// T205: 거리 말·글자 — 1km 미만은 10m 단위, 이상은 0.1km 단위.
String placeDistance(double m, AppLanguage lang) {
  final ko = lang == AppLanguage.ko;
  if (m < 1000) {
    final r = math.max(10, (m / 10).round() * 10);
    return ko ? '$r미터' : '$r meters';
  }
  final km = (m / 100).round() / 10;
  return ko ? '$km킬로미터' : '$km kilometers';
}

/// T205: 검색 결과를 읽는 문장. "검색 결과 2곳. 1번, 시청역, 350미터. 2번, …"
String placesSpeech(List<Place> ps, AppLanguage lang) {
  final ko = lang == AppLanguage.ko;
  final items = [
    for (var i = 0; i < ps.length; i++)
      ko
          ? '${i + 1}번, ${ps[i].name}, ${placeDistance(ps[i].distM, lang)}'
          : '${i + 1}, ${ps[i].name}, ${placeDistance(ps[i].distM, lang)}',
  ];
  final head = ko ? '검색 결과 ${ps.length}곳' : '${ps.length} results';
  final tail = ko ? '안내할 곳을 고르세요' : 'Choose one to start';
  return '$head. ${items.join('. ')}. $tail';
}

/// T205: 진행 중이면 새 요청을 버린다 — 키보드 '이동'과 버튼이 같이 눌려도 한 번만.
class SingleFlight {
  bool _busy = false;
  bool get busy => _busy;

  /// 이미 진행 중이면 [f]를 부르지 않고 null.
  Future<T?> run<T>(Future<T> Function() f) async {
    if (_busy) return null;
    _busy = true;
    try {
      return await f();
    } finally {
      _busy = false;
    }
  }
}

/// T204: 카메라 화면 미니맵이 그릴 것. 경로가 없으면 null.
@immutable
class RouteView {
  final RouteGeometry geo;
  final math.Point<double> me;
  final double s;

  /// 진행 방향(진북 0 · 시계방향 +, [gpsHeading]). null이면 북쪽 위.
  final double? heading;

  /// 미니맵 밑 짧은 글자(예: "20m 왼쪽"). 없으면 null.
  final String? caption;

  /// T206: 목적지 이름(미니맵 밑 "OO까지 N미터").
  final String? dest;
  const RouteView(this.geo, this.me, this.s, this.heading, this.caption,
      [this.dest]);
}

/// 위치를 받아 주변 횡단보도 정보를 모으고, 경로 안내를 돌린다.
class WalkInfoService {
  WalkInfoService._();
  static final WalkInfoService instance = WalkInfoService._();

  StreamSubscription<Position>? _sub;
  FeedbackService? _feedback;
  Position? _last;
  DateTime? _lastAt;
  String? _area;
  DateTime? _areaCheckedAt;
  // null = 지금 지역 자료를 아직 못 받음(1분마다 다시 받는다).
  List<CrosswalkInfo>? _std;
  List<CrosswalkInfo>? _signlamp;
  NavGuide? _nav;
  ({double lat, double lon, String name})? _dest;
  final _offRoute = OffRouteDetector();
  final _leaving = LeavingDetector();
  RerouteLimiter _limiter = RerouteLimiter();
  bool _rerouting = false;
  // 감사 12/06 5번: 경로 요청 번호. 요청·안내 끝마다 올려, 늦게 온 옛 응답은 버린다.
  int _routeGen = 0;
  double? _heading;

  // T230: 나침반(경로 안내 중에만 구독). 최근 표본 10개.
  StreamSubscription<AccelerometerEvent>? _accSub;
  StreamSubscription<MagnetometerEvent>? _magSub;
  List<double>? _gravity;
  final _compass = <double>[];
  DateTime? _viewAt;
  DateTime? _posLogAt;
  var _headingCheck = HeadingCheck();

  /// T276: 도착을 말하고 끝낸 경로(목적지 좌표용). 다시 멀어지는지만 본다.
  NavGuide? _arrivedNav;
  ArrivedWatch _arrivedWatch = ArrivedWatch(DateTime(0));
  bool _wasOnCw = false;

  /// T204: 카메라 화면 미니맵이 듣는다(RouteOverlay).
  final ValueNotifier<RouteView?> view = ValueNotifier(null);

  /// T246: 나침반 표본을 하나씩 넘겨받을 곳(노면 길 표시). 없으면 null.
  void Function(double heading)? onCompass;

  /// T246: 경로 안내 중의 경로와 마지막 위치. 안내 중이 아니거나 위치가 없으면 null.
  ({
    RouteGeometry geo,
    math.Point<double> me,
    double acc,
    double speed,
    DateTime at
  })? get routeFix {
    final geo = _nav?.geo, pos = _last, at = _lastAt;
    if (geo == null || pos == null || at == null) return null;
    return (
      geo: geo,
      me: geo.frame.toXY(pos.latitude, pos.longitude),
      acc: pos.accuracy,
      speed: pos.speed,
      at: at
    );
  }

  bool get running => _sub != null;
  NavGuide? get nav => _nav;
  String? get destName => _dest?.name;

  /// T220(시뮬레이터 PR1): 덮어쓰기 자리. 배포 빌드에서는 항상 null(값은 시뮬레이터
  /// 진입점만 넣는다). 위치: null이 아니면 Geolocator 대신 이 스트림을 듣는다.
  static Stream<Position> Function()? debugPositionSource;

  /// HTTP: null이 아니면 [_getJson]·[_postForm]이 망 대신 이것을 부른다.
  /// shortcut: POST 본문(form)은 넘기지 않는다, 본문별 응답이 필요해지면 인자를 늘린다.
  static Future<Map<String, dynamic>> Function(
      Uri uri, Map<String, String> headers)? debugHttpGet;

  static bool get keysReady =>
      kTmapKey.isNotEmpty && kDataGoKrKey.isNotEmpty;

  /// 켠다. 실패하면 이유(화면 표시용), 성공하면 null.
  Future<String?> start(FeedbackService feedback) async {
    if (running) return null;
    // T220: 위치·HTTP를 둘 다 덮어쓰면 실제 GPS·키를 쓰지 않으므로 키·권한 확인을 건너뛴다.
    final fakeIo = debugPositionSource != null && debugHttpGet != null;
    if (!fakeIo) {
      if (!keysReady) return 'no_key';
      if (!await Geolocator.isLocationServiceEnabled()) return 'location_off';
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.denied ||
          p == LocationPermission.deniedForever) {
        return 'permission';
      }
    }
    _feedback = feedback;
    feedback.approachInfo = () => approachInfo(feedback.language);
    feedback.onLeftCrosswalk = _onLeftCrosswalk;
    feedback.onApproach = _onApproach;
    _sub = (debugPositionSource?.call() ??
            Geolocator.getPositionStream(
              locationSettings: const LocationSettings(
                  accuracy: LocationAccuracy.best, distanceFilter: 3),
            ))
        .listen(_onPosition, onError: (Object e) {
      EventLog.instance.log('walk.error', {'where': 'gps', 'e': '$e'});
    });
    EventLog.instance.log('walk.start', const {});
    return null;
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _feedback?.approachInfo = null;
    _feedback?.onLeftCrosswalk = null;
    _feedback?.onApproach = null;
    _feedback = null;
    stopRoute();
    // 감사 12/06 8번: 다시 켰을 때 옛 위치로 검색·경로를 잡지 않게.
    _last = null;
    _headingCheck = HeadingCheck(); // 다시 켠 뒤에 앞 걷기의 15초 간격이 이어지지 않게.
    EventLog.instance.log('walk.stop', const {});
  }

  void _onPosition(Position pos) {
    _last = pos;
    final now = DateTime.now();
    _lastAt = now;
    final checked = _areaCheckedAt;
    if (checked == null || now.difference(checked).inSeconds >= 60) {
      _areaCheckedAt = now;
      unawaited(refreshArea(pos.latitude, pos.longitude));
    }
    _updateRoute(pos, now);
    _watchArrived(pos, now);
  }

  /// T276: 도착을 말한 뒤 목적지에서 다시 멀어지면 쪽을 한 번 더 말한다(최대 3번).
  void _watchArrived(Position pos, DateTime now) {
    final nav = _arrivedNav, fb = _feedback;
    if (nav == null || fb == null) return;
    final m = nav.geo.pts.last
        .distanceTo(nav.geo.frame.toXY(pos.latitude, pos.longitude));
    final say = _arrivedWatch.update(m, pos.accuracy, now);
    if (_arrivedWatch.done) {
      _arrivedNav = null;
      _stopCompass();
      return;
    }
    // 쪽을 모르면 "목적지 근처"만 되풀이하게 되므로 말하지 않는다.
    if (!say || fb.onCrosswalk || _pickHeading().src != 'compass') return;
    _arrivedWatch.noteSaid(now);
    final msg = _arrivedNow(nav, fb);
    EventLog.instance.log('walk.turn',
        {'text': msg, 'hsrc': 'compass', 'why': 'arrived_away'});
    fb.announceTurn(
        msg,
        () => identical(nav, _arrivedNav) && !fb.onCrosswalk
            ? _arrivedNow(nav, fb)
            : null,
        ({required again}) {});
    unawaited(fb.vibrateUrgency(Urgency.info, 'nav'));
  }

  void _updateRoute(Position pos, DateTime now) {
    final nav = _nav;
    final fb = _feedback;
    if (nav == null || fb == null) return;
    final fix = nav.geo.locate(nav.geo.frame.toXY(pos.latitude, pos.longitude));
    _logPos(fix, pos, _pickHeading(), now);
    nav.noteBack(fix.s, fix.d);
    final guided = _announceGuide(nav, fb, fix.s, now);
    if (nav.arrived) return;
    // 기다리는 꺾기 안내가 있으면 쉰다(announceTurn은 앞의 것을 대신한다).
    if (_leaving.update(fix, pos.accuracy, now,
        back: _backRel(nav, pos),
        hold: guided || fb.onCrosswalk || _rerouting || nav.asking != null)) {
      _announceLeaving(nav, fb);
    } else if (!guided) {
      _checkHeading(nav, fix.s, now, walking: pos.speed >= 0.5);
    }
    final heading = _pickHeading().heading;
    final headingOff = heading != null &&
        pos.speed >= 0.5 &&
        angleDiff(nav.targetBearing(fix.s), heading).abs() > HeadingCheck.offDeg;
    if (!fb.onCrosswalk &&
        !_rerouting &&
        _offRoute.update(fix.d, pos.accuracy, now, headingOff: headingOff)) {
      final dest = _dest;
      // T254: 30초 제한에 걸리면 판정을 지우지 않는다 — 풀리는 다음 위치에서 바로 다시 찾게.
      if (dest != null && _limiter.tryAcquire(now)) {
        _offRoute.reset();
        _leaving.reset();
        EventLog.instance.log('walk.offroute', {'n': _limiter.count});
        unawaited(fb.announceRoute(offRouteMessage(fb.language)));
        unawaited(fb.vibrateUrgency(Urgency.route, 'nav'));
        unawaited(_reroute(dest));
      }
    }
    _publish();
  }

  /// T265: 몸 기준 돌아갈 방향(도, 오른쪽 +). 나침반을 못 믿으면 null.
  double? _backRel(NavGuide nav, Position pos) {
    final h = _pickHeading();
    if (h.src != 'compass') return null;
    return angleDiff(
        nav.geo.bearingBack(nav.geo.frame.toXY(pos.latitude, pos.longitude)),
        h.heading!);
  }

  /// T265: 말하기 직전에 지금 몸 방향으로 숫자를 다시 정한다. 그사이 길 쪽으로 돌았으면 버린다.
  /// [minDeg]: 돌아갈 쪽이 이보다 덜 어긋나면 이미 돌아가는 중이라 말하지 않는다.
  void _announceLeaving(NavGuide nav, FeedbackService fb,
      {double minDeg = LeavingDetector.awayDeg}) {
    String? text() {
      final pos = _last;
      if (!identical(nav, _nav) || pos == null || fb.onCrosswalk) return null;
      final back = _backRel(nav, pos);
      return back == null || back.abs() < minDeg
          ? null
          : leavingMessage(clockOf(back), fb.language);
    }

    final msg = text();
    if (msg == null) return;
    EventLog.instance.log('walk.leave', {'text': msg});
    nav.noteLeft();
    fb.announceTurn(msg, text, ({required again}) {});
    unawaited(fb.vibrateUrgency(Urgency.route, 'nav'));
  }

  /// 진행 거리 [s]에서 말할 안내가 있으면 말하고 true. 목적지 근처면 다 말한 뒤 경로를 끝낸다.
  /// [afterCrossing]: 횡단이 끝난 순간이면 true([_onLeftCrosswalk]).
  bool _announceGuide(NavGuide nav, FeedbackService fb, double s, DateTime now,
      {bool afterCrossing = false}) {
    final h = _pickHeading();
    final pos = _last;
    final askedBefore = nav.asking;
    final msg = nav.message(s, fb.language,
        onCrosswalk: fb.onCrosswalk,
        heading: h.src == 'compass' ? h.heading : null,
        afterCrossing: afterCrossing,
        crossed: afterCrossing && fb.justCrossed,
        atKerb: fb.atKerb && _kerbReady && fb.crosswalkInFront(now),
        toEnd: pos == null
            ? null
            : nav.geo.pts.last.distanceTo(
                nav.geo.frame.toXY(pos.latitude, pos.longitude)));
    if (msg == null) return false;
    // 기록에는 위치를 남기지 않는다(docs/EventLog.md).
    EventLog.instance.log('walk.turn', {
      'text': msg,
      'hsrc': h.src,
      if (afterCrossing) 'why': 'left_cw',
    });
    final at = nav.asking;
    if (nav.arrived) {
      // T266: 끊기거나 밀리면 다시 말한다. 전에는 요청하자마자 경로를 끝내, 못 들으면
      // 그대로 지나쳤다(게임 12/30 voice3_A2 0.2초, B3 0.5초에 끊김).
      fb.announceTurn(msg, () {
        if (!identical(nav, _nav)) return null;
        if (!fb.onCrosswalk) return _arrivedNow(nav, fb);
        nav.arrived = false; // 다 건너면 다시 정한다.
        return null;
      }, ({required again}) {
        if (again) {
          nav.arrived = false;
        } else if (identical(nav, _nav)) {
          stopRoute();
          _arrivedNav = nav;
          _arrivedWatch = ArrivedWatch(DateTime.now());
          _startCompass();
        }
      }, skipGap: afterCrossing, retries: 5);
      unawaited(fb.vibrateUrgency(Urgency.info, 'nav'));
    } else if (at != null && at != askedBefore) {
      fb.announceTurn(msg, () => _turnNow(nav, fb, at, msg, now),
          ({required again}) => nav.finishAt(at, again: again),
          skipGap: afterCrossing);
      unawaited(fb.vibrateUrgency(Urgency.info, 'nav'));
    } else {
      // T281: 평소 예고도 끊기면 지금 거리로 다시 말한다. 전에는 "차도 주의"에 끊긴 뒤 다시
      // 말하지 않아 횡단보도를 그냥 지나쳤다(게임 12/31 recs602~604에서 끊김 4번, 다시 말함 0번).
      final i = nav.lastPre!;
      fb.announceTurn(msg, () => _preNow(nav, fb, i), ({required again}) {
        if (again) nav.redoPre(i);
      }, skipGap: afterCrossing, mustSay: afterCrossing);
    }
    return true;
  }

  /// T267: 도착 말. 목적지가 GPS 오차보다 충분히 멀고 나침반을 믿을 수 있으면 쪽도 말한다.
  String _arrivedNow(NavGuide nav, FeedbackService fb) {
    final pos = _last, h = _pickHeading();
    int? clock;
    if (pos != null && h.src == 'compass') {
      final me = nav.geo.frame.toXY(pos.latitude, pos.longitude);
      final to = nav.geo.pts.last;
      if (me.distanceTo(to) >= pos.accuracy * kArriveDirAcc) {
        clock = clockOf(angleDiff(
            math.atan2(to.x - me.x, to.y - me.y) * 180 / math.pi,
            h.heading!));
      }
    }
    return arrivedMessage(fb.language, clock: clock);
  }

  /// T241: 꺾기 안내 [i]를 말하기 직전에 부른다 — 지금 말할 문장, 더는 맞지 않으면 null.
  String? _turnNow(NavGuide nav, FeedbackService fb, int i, String asked,
      DateTime askedAt) {
    final pos = _last;
    if (!identical(nav, _nav) || pos == null) return null;
    if (fb.onCrosswalk ||
        isCrosswalkType(nav.geo.guides[i].turnType) &&
            !(_kerbReady && fb.crosswalkInFront(DateTime.now()))) {
      // 다 건너면 [_onLeftCrosswalk], 몸을 다 돌리면 [onHeading]이 다시 정한다.
      nav.finishAt(i, again: true);
      return null;
    }
    final now = DateTime.now();
    final h = _pickHeading();
    final heading = h.src == 'compass' ? h.heading : null;
    final s = nav.geo.locate(nav.geo.frame.toXY(pos.latitude, pos.longitude)).s;
    // 나침반이 없으면 이미 돌았는지 모르므로 종전 대기 상한까지만 말한다.
    final text = heading == null &&
            now.difference(askedAt) > AudioPolicy.maxPendingWait
        ? null
        : nav.atNow(i, s, fb.language, heading: heading, asked: asked);
    if (text == null) {
      nav.finishAt(i);
    } else {
      _headingCheck.noteTurn(now);
      _leaving.noteDirection();
    }
    return text;
  }

  /// T257: [_turnNow]의 예고용 — 횡단 직후의 예고 [i]를 지금 거리로.
  String? _preNow(NavGuide nav, FeedbackService fb, int i) {
    final pos = _last;
    if (!identical(nav, _nav) || pos == null) return null;
    if (fb.onCrosswalk) {
      nav.redoPre(i);
      return null;
    }
    // T279: 방향을 안 넘겨 '왼쪽·오른쪽'이 빠졌다(게임 12/31 recr4 "10미터 앞 왼쪽 횡단보도").
    final h = _pickHeading();
    return nav.preNow(
        i,
        nav.geo.locate(nav.geo.frame.toXY(pos.latitude, pos.longitude)).s,
        fb.language,
        heading: h.src == 'compass' ? h.heading : null);
  }

  /// T239: 횡단 중이라 막힌 안내를 횡단이 끝나는 순간 마지막 위치로 다시 정한다. 위치는
  /// 3m 움직여야 와서, 모퉁이에 서 있으면 안내가 끝내 안 나왔다(시뮬 12/23 auto_m1_9).
  /// T257: 예고도 낸다 — 12/26 17:28:32에 꺾는 곳이 24m 앞이라 "건넜습니다" 뒤 11초
  /// 동안 아무 말이 없었다. 예고도 대기 칸을 쓰지 않는 길([FeedbackService.announceTurn])로
  /// 내므로, 뒤따르는 지점 안내를 막지 않고 자리를 내준다(T239에서 뺀 까닭이 없어짐).
  void _onLeftCrosswalk() => _announceHere(afterCrossing: true);

  /// T261: 카메라가 연석에 닿은 것을 본 순간. 서 있으면 새 위치가 안 오므로 마지막 위치로
  /// 건너는 방향을 정한다.
  void _onApproach() => _announceHere();

  void _announceHere({bool afterCrossing = false}) {
    final nav = _nav, fb = _feedback, pos = _last;
    if (nav == null || fb == null || pos == null) return;
    final s = nav.geo.locate(nav.geo.frame.toXY(pos.latitude, pos.longitude)).s;
    if (_announceGuide(nav, fb, s, DateTime.now(),
        afterCrossing: afterCrossing)) {
      _publish();
    }
  }

  /// T263: 건너는 방향을 말해도 될 만큼 몸 방향이 자리 잡았는가. 티맵의 "왼쪽"은 이미 돌아선
  /// 사람에게 틀린 말이라, 나침반이 흔들리면 말하지 않고 [onHeading]에서 다시 본다.
  bool get _kerbReady =>
      _compass.length >= 10 &&
      (circularStats(_compass)?.spread ?? double.infinity) <= kKerbMaxSpreadDeg;

  /// T230: 나침반이 안정적이면 나침반, 아니면 GPS 진행 방향.
  ({double? heading, String src}) _pickHeading() {
    final pos = _last;
    if (pos != null) _heading = gpsHeading(pos.speed, pos.heading, _heading);
    return pickHeading(circularStats(_compass), _heading);
  }

  /// T230: 방향 확인 — 위치 갱신 사이(나침반만 바뀔 때)에도 부른다.
  void _checkHeading(NavGuide nav, double s, DateTime now,
      {required bool walking}) {
    final fb = _feedback;
    if (fb == null) return;
    final h = _pickHeading();
    final pos = _last;
    final msg = _headingCheck.update(now,
        heading: h.src == 'compass' ? h.heading : null,
        target: nav.targetBearing(s),
        walking: walking,
        // T284: 횡단보도 앞에서 신호를 기다리는 동안은 쉰다.
        standing: !walking && !fb.atKerb,
        course: pos != null && pos.speed >= 0.7 && pos.heading >= 0
            ? pos.heading
            : null,
        hold: fb.onCrosswalk || nav.turnPending(s) || _leaving.saidRecently(now),
        lang: fb.language);
    if (msg == null) return;
    if (msg != headingOkMessage(fb.language)) {
      _leaving.noteDirection();
      // T267(사용자 승인 2026-12-30): 길에서 먼 사람에게 길이 뻗은 쪽을 말하면 더 멀어진다
      // (게임 12/30 voice3_A1: 14m → 30m). 돌아갈 쪽을 말한다.
      final d = pos == null
          ? 0.0
          : nav.geo
              .locate(nav.geo.frame.toXY(pos.latitude, pos.longitude))
              .d;
      if (pos != null && d > LeavingDetector.minM && d > pos.accuracy) {
        _leaving.noteSaid(now);
        _announceLeaving(nav, fb, minDeg: HeadingCheck.offDeg);
        return;
      }
    }
    EventLog.instance.log('walk.heading', {'text': msg});
    unawaited(fb.announceRoute(msg));
    unawaited(fb.vibrateUrgency(
        msg == headingOkMessage(fb.language) ? Urgency.info : Urgency.route,
        'nav'));
  }

  /// T230: 안내가 안 나온 까닭을 나중에 볼 수 있게 5초마다 진행 상태(좌표 없음).
  void _logPos(RouteFix fix, Position pos,
      ({double? heading, String src}) h, DateTime now,
      {String? why}) {
    final last = _posLogAt;
    if (why == null) {
      if (last != null && now.difference(last).inSeconds < 5) return;
      _posLogAt = now;
    }
    final nav = _nav;
    final turn = nav?.nextTurn(fix.s);
    final target = nav?.targetBearing(fix.s);
    final comp = circularStats(_compass);
    final fixAt = _lastAt;
    final rival = nav?.geo.rival(
        nav.geo.frame.toXY(pos.latitude, pos.longitude), fix, pos.accuracy);
    EventLog.instance.log('walk.pos', {
      's': fix.s.round(),
      'd': fix.d.round(),
      'acc': pos.accuracy.round(),
      'spd': double.parse(pos.speed.toStringAsFixed(1)),
      'hdg': h.heading?.round(),
      'hsrc': h.src,
      if (turn != null) 'next': (turn.s - fix.s).round(),
      if (turn != null) 'type': turn.turnType,
      // T257: 위치·나침반 오차를 나중에 재려고. 판정에는 쓰지 않는다.
      if (why != null) 'why': why,
      if (fixAt != null) 'age': now.difference(fixAt).inMilliseconds,
      if (target != null && comp != null)
        'rel': angleDiff(target, comp.mean).round(),
      if (comp != null) 'sp': comp.spread.round(),
      if (target != null && pos.speed >= 0.7)
        'grel': angleDiff(target, pos.heading).round(),
      if (rival != null) 's2': rival.s.round(),
      if (rival != null) 'd2': rival.d.round(),
    });
  }

  /// 그렸으면 true.
  bool _publish({bool force = true}) {
    final nav = _nav;
    final pos = _last;
    if (nav == null || pos == null) {
      view.value = null;
      return false;
    }
    final now = DateTime.now();
    final last = _viewAt;
    // 나침반은 초당 수십 번 — 그리기는 초당 5번까지만.
    if (!force && last != null && now.difference(last).inMilliseconds < 200) {
      return false;
    }
    _viewAt = now;
    final heading = _pickHeading().heading;
    final me = nav.geo.frame.toXY(pos.latitude, pos.longitude);
    final fix = nav.geo.locate(me);
    // T257: 횡단이 시작·끝난 순간 앱이 생각한 자리(판정에는 쓰지 않는다).
    final onCw = _feedback?.onCrosswalk ?? false;
    if (onCw != _wasOnCw) {
      _wasOnCw = onCw;
      _logPos(fix, pos, _pickHeading(), now, why: onCw ? 'cw_on' : 'cw_off');
    }
    final turn = nav.nextTurn(fix.s);
    final ahead = turn == null ? null : math.max(0.0, turn.s - fix.s);
    final lang = _feedback?.language ?? AppLanguage.ko;
    view.value = RouteView(
      nav.geo,
      me,
      fix.s,
      heading,
      turn == null || ahead == null || ahead > kTurnPreM
          ? null
          : '${roundTo10(ahead)}m ${turnPhrase(turn.turnType, lang)}',
      _dest?.name,
    );
    return true;
  }

  Future<void> _reroute(({double lat, double lon, String name}) dest) async {
    _rerouting = true;
    try {
      final why = await _routeTo(dest);
      EventLog.instance.log('walk.reroute', {'ok': why == null});
      // 감사 12/06 7번: 실패를 말로 알린다(그사이 안내를 껐으면 조용히).
      final fb = _feedback;
      if (why != null && why != 'stale' && fb != null) {
        unawaited(fb.announceRoute(rerouteFailedMessage(fb.language)));
      }
    } finally {
      _rerouting = false;
    }
  }

  /// 판정표 1·2행: 표준데이터 30m 안 -> 없으면 Signlamp 30m 안 -> 없으면 침묵.
  String? approachInfo(AppLanguage lang) {
    final pos = _last;
    if (pos == null ||
        DateTime.now().difference(pos.timestamp) > kPositionMaxAge) {
      return null;
    }
    final hit = nearestWithin(
            _std ?? const [], pos.latitude, pos.longitude, kCrosswalkInfoRadiusM) ??
        nearestWithin(
            _signlamp ?? const [], pos.latitude, pos.longitude, kCrosswalkInfoRadiusM);
    if (hit == null) return null;
    final msg = WalkStrings(lang).info(hit);
    EventLog.instance.log('walk.info', {'src': hit.src, 'text': msg});
    return msg;
  }

  @visibleForTesting
  Future<void> refreshArea(double lat, double lon) async {
    try {
      final geo = await _getJson(
          Uri.https('apis.openapi.sk.com', '/tmap/geo/reversegeocoding', {
            'version': '1',
            'lat': '$lat',
            'lon': '$lon',
            'coordType': 'WGS84GEO',
            'addressType': 'A10',
          }),
          headers: {'appKey': kTmapKey});
      final a = geo['addressInfo'] as Map<String, dynamic>? ?? const {};
      final city = (a['city_do'] ?? '').toString();
      final gu = (a['gu_gun'] ?? '').toString();
      final area = '$city|$gu';
      if (gu.isEmpty) return;
      if (area != _area) {
        _area = area;
        _std = null;
        _signlamp = null;
        EventLog.instance.log('walk.area', {'area': area});
      }
      if (_std != null && _signlamp != null) return;
      // T249: 한쪽이 실패해도 다른 쪽은 받는다 — 11/24~12/24 기록에서 표준데이터가 매번
      // HTTP 500이라 경기도 자료를 요청조차 못 했다.
      // T254: 못 받은 쪽만 1분 뒤 다시 받는다 — 12/26에 표준데이터가 0건으로 성공하자
      // HTTP 500이던 경기도 자료를 다시 받지 않았다.
      final std = _std ?? await _tryFetch('std', () => _fetchStd(city, gu));
      final signlamp = _signlamp ??
          (city == '경기도' && kGgKey.isNotEmpty
              ? await _tryFetch('signlamp', () => _fetchSignlamp(gu))
              : const <CrosswalkInfo>[]);
      if (area != _area) return; // 받는 사이 다른 지역으로 넘어갔다.
      _std = std;
      _signlamp = signlamp;
      EventLog.instance.log('walk.data',
          {'area': area, 'std': std?.length, 'signlamp': signlamp?.length});
    } catch (e) {
      EventLog.instance.log('walk.error', {'where': 'area', 'e': '${e.runtimeType}'});
    }
  }

  /// 실패하면 기록하고 null. 상태 코드(`HTTP 500`)를 남기되, 주소(키)가 붙는 toString은
  /// 쓰지 않는다.
  Future<List<CrosswalkInfo>?> _tryFetch(
      String where, Future<List<CrosswalkInfo>> Function() fetch) async {
    try {
      return await fetch();
    } catch (e) {
      EventLog.instance.log('walk.error', {
        'where': where,
        'e': e is HttpException ? e.message : '${e.runtimeType}',
      });
      return null;
    }
  }

  Future<List<CrosswalkInfo>> _fetchStd(String city, String gu) async {
    final out = <CrosswalkInfo>[];
    // shortcut: 시군구당 10,000건까지만 받는다, 넘는 곳이 생기면 쪽수를 늘린다.
    for (var page = 1; page <= 10; page++) {
      final d = await _getJson(Uri.https(
          'api.data.go.kr', '/openapi/tn_pubr_public_crosswalk_api', {
        'serviceKey': kDataGoKrKey,
        'pageNo': '$page',
        'numOfRows': '1000',
        'type': 'json',
        'ctprvnNm': city,
        'signguNm': gu,
      }));
      final body = (d['response']?['body'] ?? d['body']) as Map? ?? const {};
      final items = (body['items'] is Map ? body['items']['item'] : null)
              as List? ??
          const [];
      for (final r in items) {
        final c = parseStdRow(Map<String, dynamic>.from(r as Map));
        if (c != null) out.add(c);
      }
      final total = int.tryParse('${body['totalCount']}') ?? 0;
      if (items.isEmpty || out.length >= total) break;
    }
    return out;
  }

  Future<List<CrosswalkInfo>> _fetchSignlamp(String gu) async {
    // "성남시 분당구" -> "성남시" (Signlamp는 시군 단위).
    final sigun = gu.split(' ').first;
    final out = <CrosswalkInfo>[];
    for (var page = 1; page <= 10; page++) {
      final d = await _getJson(Uri.https('openapi.gg.go.kr', '/Signlamp', {
        'KEY': kGgKey,
        'Type': 'json',
        'pIndex': '$page',
        'pSize': '1000',
        'SIGUN_NM': sigun,
      }));
      final parts = d['Signlamp'] as List?;
      if (parts == null || parts.length < 2) break; // INFO-200 = 데이터 없음
      final rows = parts[1]['row'] as List? ?? const [];
      for (final r in rows) {
        final c = parseSignlampRow(Map<String, dynamic>.from(r as Map));
        if (c != null) out.add(c);
      }
      if (rows.length < 1000) break;
    }
    return out;
  }

  /// T205: 목적지 검색 — 티맵 POI 최대 [kPlaceCount]곳을 현재 위치에서 거리와 함께
  /// [orderPlaces] 순서로. T254: [kPlaceRadiusKm] 안을 거리순으로 먼저 찾고, 이름 맞는 곳이
  /// 없을 때만 전국을 정확도순으로 한 번 더 찾는다. 실패하면 이유(`not_running`/`no_position`/`no_place`/`network`).
  Future<({List<Place> places, String? why})> searchPlaces(String keyword) async {
    final pos = _last;
    if (!running) return (places: const <Place>[], why: 'not_running');
    if (pos == null) return (places: const <Place>[], why: 'no_position');
    try {
      var near = const <Place>[];
      try {
        near = await _fetchPois(pos, keyword, {
          'count': '50',
          'searchtypCd': 'R',
          'radius': '$kPlaceRadiusKm',
          'centerLon': '${pos.longitude}',
          'centerLat': '${pos.latitude}',
        });
      } on HttpException catch (e) {
        // 결과가 없을 때의 응답은 문서에 없다(204 추정) — 전국 검색으로 넘어간다.
        EventLog.instance.log('walk.error', {'where': 'poi_near', 'e': e.message});
      }
      final wide = near.any((p) => nameMatches(p, keyword))
          ? const <Place>[]
          : await _fetchPois(pos, keyword, {'count': '$kPlaceCount'});
      final out = orderPlaces(near, wide, keyword);
      EventLog.instance.log('walk.search', {'n': out.length});
      if (out.isEmpty) return (places: const <Place>[], why: 'no_place');
      return (places: out, why: null);
    } catch (e) {
      EventLog.instance.log('walk.error', {'where': 'poi', 'e': '${e.runtimeType}'});
      return (places: const <Place>[], why: 'network');
    }
  }

  Future<List<Place>> _fetchPois(
      Position pos, String keyword, Map<String, String> query) async {
    final poi = await _getJson(
        Uri.https('apis.openapi.sk.com', '/tmap/pois', {
          'version': '1',
          'searchKeyword': keyword,
          'resCoordType': 'WGS84GEO',
          'reqCoordType': 'WGS84GEO',
          ...query,
        }),
        headers: {'appKey': kTmapKey});
    final pois = poi['searchPoiInfo']?['pois']?['poi'] as List? ?? const [];
    final out = <Place>[];
    for (final p in pois) {
      final m = p as Map;
      final lat = _num(m['frontLat']), lon = _num(m['frontLon']);
      if (lat == null || lon == null) continue;
      out.add(Place('${m['name']}', lat, lon,
          distanceM(pos.latitude, pos.longitude, lat, lon)));
    }
    return out;
  }

  /// 고른 [place]까지 경로 안내를 시작한다. 성공하면 null, 실패하면 이유.
  Future<String?> startRouteTo(Place place) {
    if (!running) return Future.value('not_running');
    _limiter = RerouteLimiter();
    return _routeTo((lat: place.lat, lon: place.lon, name: place.name));
  }

  /// 현재 위치에서 [dest]까지 경로를 받아 안내를 (다시) 시작한다.
  Future<String?> _routeTo(({double lat, double lon, String name}) dest) async {
    final pos = _last;
    if (pos == null) return 'no_position';
    final gen = ++_routeGen;
    try {
      final geo = await _postForm(
          Uri.https('apis.openapi.sk.com', '/tmap/routes/pedestrian',
              {'version': '1'}),
          {
            'startX': '${pos.longitude}',
            'startY': '${pos.latitude}',
            'endX': '${dest.lon}',
            'endY': '${dest.lat}',
            'startName': 'start',
            'endName': dest.name,
            // 30 = 최단거리 + 계단 제외(시각장애 사용자).
            'searchOption': '30',
          },
          headers: {'appKey': kTmapKey});
      // 기다리는 사이 안내를 끝냈거나 새 경로를 요청했다.
      if (gen != _routeGen) return 'stale';
      final g = RouteGeometry.fromTmap(geo);
      if (g.pts.length < 2) return 'network';
      _dest = dest;
      _nav = NavGuide(g);
      _arrivedNav = null;
      _offRoute.reset();
      _leaving.reset();
      EventLog.instance.log('walk.route_start', {
        'dest': dest.name,
        'm': g.length.round(),
        'guides': g.guides.length,
      });
      _startCompass();
      _publish();
      return null;
    } catch (e) {
      EventLog.instance.log('walk.error', {'where': 'route', 'e': '${e.runtimeType}'});
      return 'network';
    }
  }

  void stopRoute() {
    _routeGen++;
    _nav = null;
    _arrivedNav = null;
    _dest = null;
    _heading = null;
    _stopCompass();
    view.value = null;
  }

  void _startCompass() {
    // 시뮬레이터·테스트(가짜 위치)에는 실제 몸 방향이 없고 센서 채널도 없다.
    if (debugPositionSource != null) return;
    _accSub ??=accelerometerEventStream().listen((e) {
      // 저역 통과로 중력만 남긴다(걸음 흔들림 제거).
      final g = _gravity;
      _gravity = g == null
          ? [e.x, e.y, e.z]
          : [
              g[0] * 0.9 + e.x * 0.1,
              g[1] * 0.9 + e.y * 0.1,
              g[2] * 0.9 + e.z * 0.1,
            ];
    }, onError: (Object _) {});
    _magSub ??= magnetometerEventStream().listen((e) {
      final g = _gravity;
      if (g == null) return;
      final h = compassHeading(g, [e.x, e.y, e.z]);
      if (h == null) return;
      onHeading(h);
    }, onError: (Object _) {});
  }

  /// 나침반 표본 하나.
  @visibleForTesting
  void onHeading(double h) {
    onCompass?.call(h);
    _compass.add(h);
    if (_compass.length > 10) _compass.removeAt(0);
    // 방향 확인도 그리기와 같은 초당 5번까지.
    if (!_publish(force: false)) return;
    final nav = _nav;
    final pos = _last;
    final fb = _feedback;
    if (nav == null || pos == null || nav.arrived) return;
    final now = DateTime.now();
    final s = nav.geo.locate(nav.geo.frame.toXY(pos.latitude, pos.longitude)).s;
    // T263: 연석에 서서 몸을 다 돌린 순간.
    if (fb != null && fb.atKerb && _kerbReady && _announceGuide(nav, fb, s, now)) {
      return;
    }
    if (fb != null && _announceSide(nav, fb, now, s)) return;
    _checkHeading(nav, s, now, walking: pos.speed >= 0.5);
  }

  DateTime? _sideAt;

  /// T278: 연석에 서 있는데 횡단보도가 옆에만 보이면 그쪽을 말한다(기존 문장, 15초 간격).
  /// 카메라로 본 것이라 GPS 오차와 상관없다. 실제 12/27에서는 두 번 해당했고 둘 다 맞았다.
  /// T282: 분류기 판정과 상관없이(횡단보도 위만 빼고) 경로 횡단보도가 12m 안이면 화면 전체로 본 쪽을
  /// 말한다(게임 12/31 recm602·604: 2~3m 옆에 두고 60초 말이 없었음).
  bool _announceSide(
      NavGuide nav, FeedbackService fb, DateTime now, double s) {
    int side() {
      final t = DateTime.now();
      final m = fb.motionAt(t);
      if (m == null || m >= CrossingStartGate.minMotion) return 0;
      final close = fb.atKerb ? fb.crosswalkSide(t) : 0;
      if (close != 0) return close;
      return !fb.onCrosswalk && nav.crosswalkNear(s)
          ? fb.farCrosswalkSide(t)
          : 0;
    }

    final at = _sideAt;
    if (side() == 0 ||
        nav.asking != null ||
        at != null && now.difference(at) < const Duration(seconds: 15)) {
      return false;
    }
    _sideAt = now;
    String? text() {
      final d = side();
      return d == 0 || !identical(nav, _nav)
          ? null
          : turnAtMessage(d < 0 ? 212 : 213, fb.language);
    }

    final msg = text()!;
    EventLog.instance.log('walk.turn', {'text': msg, 'hsrc': 'cam', 'why': 'side'});
    fb.announceTurn(msg, text, ({required again}) {
      if (again) _sideAt = null;
    });
    unawaited(fb.vibrateUrgency(Urgency.info, 'nav'));
    return true;
  }

  void _stopCompass() {
    unawaited(_accSub?.cancel());
    unawaited(_magSub?.cancel());
    _accSub = null;
    _magSub = null;
    _gravity = null;
    _compass.clear();
  }

  // 감사 12/06 6번: 연결 뒤 응답 머리를 기다리는 단계에도 시간 제한(망이 멈추면 재탐색이 영영 안 풀림).
  static const _responseTimeout = Duration(seconds: 20);

  static Future<Map<String, dynamic>> _getJson(Uri uri,
      {Map<String, String> headers = const {}}) async {
    final fake = debugHttpGet;
    if (fake != null) return fake(uri, headers);
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await c.getUrl(uri);
      headers.forEach(req.headers.set);
      req.headers.set('Accept', 'application/json');
      return _readJson(await req.close().timeout(_responseTimeout));
    } finally {
      c.close();
    }
  }

  static Future<Map<String, dynamic>> _postForm(
      Uri uri, Map<String, String> form,
      {Map<String, String> headers = const {}}) async {
    final fake = debugHttpGet;
    if (fake != null) return fake(uri, headers);
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await c.postUrl(uri);
      headers.forEach(req.headers.set);
      req.headers.set('Accept', 'application/json');
      req.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.write(Uri(queryParameters: form).query);
      return _readJson(await req.close().timeout(_responseTimeout));
    } finally {
      c.close();
    }
  }

  static Future<Map<String, dynamic>> _readJson(HttpClientResponse res) async {
    final body = await res
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      // 키가 들어간 주소는 남기지 않는다 — 상태 코드만.
      throw HttpException('HTTP ${res.statusCode}');
    }
    return jsonDecode(body) as Map<String, dynamic>;
  }
}
