import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../localization/app_strings.dart';

/// T198 턴 안내(사용자 결정 2026-11-24): 티맵 보행자 경로를 따라 회전·시설을
/// 예고한다. 플러그인에 의존하지
/// 않는 순수 로직이라 단위 테스트로 판정표를 전수 확인한다.

/// 예고 거리(m). 보행 1.4m/s 기준 약 30초 전.
const double kTurnPreM = 40;

/// 지점 안내 거리(m). PRD GPS 오차 5~15m라 이보다 가까운 판정은 믿기 어렵다(추정).
const double kTurnAtM = 12;

/// 목적지 근처(m).
const double kArriveM = 20;

/// T266: 목적지 앞에 아직 안 지난 꺾는 곳이 있어도 도착을 말할 거리 — 남은 길 5m, 또는 길 끝까지
/// 직선 10m(꺾는 곳을 질러간 사람). 추정값 — 실기기로 조정.
const double kArriveLeftM = 5, kArriveStraightM = 10;

/// T266: 길에서 멀어졌다가 돌아온 것으로 볼 옆 거리(m). 추정값 — 게임 12/30에서 돌아온 사람은
/// 대개 0~3m까지 왔다.
const double kBackM = 5;

/// 지나간 안내점으로 볼 거리(m, 진행 거리 기준 뒤쪽).
const double kPassedM = 5;

/// 경로 이탈: 남은 경로선까지 거리(m). GPS 오차 15m × 2.
const double kOffRouteM = 30;

/// T254: 다른 쪽으로 계속 멀어질 때의 이탈 거리(m). 12/26 실기기에서 맞게 걷는 동안에도
/// 옆 거리가 20m까지 나왔다(17:38:55, GPS 오차 9m). 추정값 — 실기기로 조정.
const double kLeavingM = 20;

/// 경로 이탈 판정에 쓰는 GPS 정확도 상한(m).
const double kOffRouteMaxAccuracyM = 25;

/// 위경도 -> 기준점 둘레 평면(m, x 동쪽 · y 북쪽).
@immutable
class LocalFrame {
  final double lat0;
  final double lon0;
  const LocalFrame(this.lat0, this.lon0);

  math.Point<double> toXY(double lat, double lon) => math.Point(
      (lon - lon0) * math.cos(lat0 * math.pi / 180) * 111320,
      (lat - lat0) * 110540);
}

@immutable
class GuidePoint {
  /// 경로 시작부터의 진행 거리(m).
  final double s;
  final int turnType;
  const GuidePoint(this.s, this.turnType);
}

/// 경로선 위 위치: 진행 거리 [s], 경로선까지 옆 거리 [d].
@immutable
class RouteFix {
  final double s;
  final double d;
  const RouteFix(this.s, this.d);
}

class RouteGeometry {
  final LocalFrame frame;
  final List<math.Point<double>> pts;
  final List<double> cum;
  final List<GuidePoint> guides;
  RouteGeometry._(this.frame, this.pts, this.cum, this.guides);

  double get length => cum.isEmpty ? 0 : cum.last;

  /// 티맵 보행자 경로(GeoJSON): LineString을 순서대로 이어 경로선을, Point의
  /// turnType을 안내점으로.
  factory RouteGeometry.fromTmap(Map<String, dynamic> geo) {
    final feats = (geo['features'] as List? ?? const []).cast<Map>();
    LocalFrame? frame;
    final pts = <math.Point<double>>[];
    final raw = <(int, double, double)>[];
    for (final f in feats) {
      final g = f['geometry'] as Map?;
      final c = g?['coordinates'] as List?;
      if (g == null || c == null) continue;
      if (g['type'] == 'LineString') {
        for (final p in c.cast<List>()) {
          final lon = (p[0] as num).toDouble();
          final lat = (p[1] as num).toDouble();
          frame ??= LocalFrame(lat, lon);
          final xy = frame.toXY(lat, lon);
          if (pts.isEmpty || pts.last.distanceTo(xy) > 0.01) pts.add(xy);
        }
      } else if (g['type'] == 'Point') {
        final t = (f['properties'] as Map?)?['turnType'];
        if (t is int) {
          raw.add((t, (c[1] as num).toDouble(), (c[0] as num).toDouble()));
        }
      }
    }
    frame ??= const LocalFrame(0, 0);
    final cum = <double>[];
    for (var i = 0; i < pts.length; i++) {
      cum.add(i == 0 ? 0 : cum[i - 1] + pts[i - 1].distanceTo(pts[i]));
    }
    final geom = RouteGeometry._(frame, pts, cum, const []);
    final guides = [
      for (final r in raw) GuidePoint(geom.locate(frame.toXY(r.$2, r.$3)).s, r.$1)
    ]..sort((a, b) => a.s.compareTo(b.s));
    return RouteGeometry._(frame, pts, cum, guides);
  }

  /// [p]를 경로선에 내린 가장 가까운 점.
  RouteFix locate(math.Point<double> p) {
    if (pts.isEmpty) return const RouteFix(0, double.infinity);
    if (pts.length == 1) return RouteFix(0, pts.first.distanceTo(p));
    var best = const RouteFix(0, double.infinity);
    for (var i = 0; i < pts.length - 1; i++) {
      final a = pts[i], b = pts[i + 1];
      final abx = b.x - a.x, aby = b.y - a.y;
      final len2 = abx * abx + aby * aby;
      final t = len2 == 0
          ? 0.0
          : (((p.x - a.x) * abx + (p.y - a.y) * aby) / len2).clamp(0.0, 1.0);
      final q = math.Point(a.x + abx * t, a.y + aby * t);
      final d = q.distanceTo(p);
      if (d < best.d) best = RouteFix(cum[i] + math.sqrt(len2) * t, d);
    }
    return best;
  }

  /// T257(기록용): [fix]에서 진행 거리로 20m 넘게 떨어졌는데 [p]까지 거리는 [slack]m 안으로
  /// 비슷한 경로 위 다른 점 — 있으면 어느 갈래인지 위치만으로는 모른다. 없으면 null.
  RouteFix? rival(math.Point<double> p, RouteFix fix, double slack) {
    RouteFix? best;
    for (var s = 0.0; s <= length; s += 2) {
      if ((s - fix.s).abs() <= 20) continue;
      final d = pointAt(s).distanceTo(p);
      if (d <= fix.d + slack && (best == null || d < best.d)) {
        best = RouteFix(s, d);
      }
    }
    return best;
  }

  /// 진행 거리 [s]의 경로 위 점(경로 밖이면 양 끝).
  math.Point<double> pointAt(double s) {
    if (pts.length < 2) return pts.isEmpty ? const math.Point(0, 0) : pts.first;
    var i = 0;
    while (i < pts.length - 2 && cum[i + 1] < s) {
      i++;
    }
    final seg = cum[i + 1] - cum[i];
    final t = seg <= 0 ? 0.0 : ((s - cum[i]) / seg).clamp(0.0, 1.0);
    final a = pts[i], b = pts[i + 1];
    return math.Point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
  }

  /// T265: [p]에서 가장 가까운 경로 점을 보는 방위(도).
  double bearingBack(math.Point<double> p) {
    final q = pointAt(locate(p).s);
    return normDeg(math.atan2(q.x - p.x, q.y - p.y) * 180 / math.pi);
  }

  /// T230: [s]에서 [ahead]m 앞 경로 점을 보는 방위(도, 진북 0 · 시계방향 +).
  /// 꺾이는 곳 바로 앞뒤에서 한 꼭짓점 방위가 튀지 않게 앞 점을 본다.
  double bearingAhead(double s, double ahead) {
    final a = pointAt(s), b = pointAt(s + ahead);
    if (a.distanceTo(b) < 0.5) return 0;
    return normDeg(math.atan2(b.x - a.x, b.y - a.y) * 180 / math.pi);
  }
}

double normDeg(double deg) => (deg % 360 + 360) % 360;

/// [a] - [b]를 -180~180으로.
double angleDiff(double a, double b) => (a - b + 540) % 360 - 180;

/// 한국의 자기 편각(진북 기준, 서쪽 음수).
/// shortcut: 전국 고정값 -8.5도(추정, T198 때와 같음), 지역별 오차가 문제되면 위경도로 계산한다.
const double kMagneticDeclinationDeg = -8.5;

/// T230(사용자 결정 2026-12-11, T203에서 뺀 것 복원): 중력·자기장(기기 좌표)으로
/// 후면 카메라가 보는 방향의 방위(진북, 도). 계산 불가면 null.
double? compassHeading(List<double> g, List<double> m) {
  // Android SensorManager.getRotationMatrix와 같은 방식: E = m × g, N = g × E.
  var ex = m[1] * g[2] - m[2] * g[1];
  var ey = m[2] * g[0] - m[0] * g[2];
  var ez = m[0] * g[1] - m[1] * g[0];
  final en = math.sqrt(ex * ex + ey * ey + ez * ez);
  final gn = math.sqrt(g[0] * g[0] + g[1] * g[1] + g[2] * g[2]);
  if (en < 0.1 || gn < 0.1) return null;
  ex /= en;
  ey /= en;
  ez /= en;
  final ax = g[0] / gn, ay = g[1] / gn;
  // N = g × E. 후면 카메라 방향은 기기 -Z라 E·N의 z 성분만 쓴다.
  final nz = ax * ey - ay * ex;
  final east = -ez, north = -nz;
  return normDeg(
      math.atan2(east, north) * 180 / math.pi + kMagneticDeclinationDeg);
}

/// 방위 표본들의 원형 평균(도)과 퍼짐(도). 표본이 없으면 null.
({double mean, double spread})? circularStats(List<double> degs) {
  if (degs.isEmpty) return null;
  var c = 0.0, s = 0.0;
  for (final d in degs) {
    c += math.cos(d * math.pi / 180);
    s += math.sin(d * math.pi / 180);
  }
  final r = math.sqrt(c * c + s * s) / degs.length;
  final spread = r >= 1 ? 0.0 : math.sqrt(-2 * math.log(r)) * 180 / math.pi;
  return (mean: normDeg(math.atan2(s, c) * 180 / math.pi), spread: spread);
}

/// 나침반을 믿는 퍼짐 상한(도). 넘으면(흔들림·자기 교란) GPS 방향으로.
const double kCompassMaxSpreadDeg = 25;

/// T263: 연석에서 건너는 방향을 말할 때의 퍼짐 상한(도, 추정값). 12/27 실제 폰은 서 있을 때
/// 13번 중 8번이 15 이하, 5번이 10 이하였다. 넘으면 내려갈 때까지 기다린다.
const double kKerbMaxSpreadDeg = 15;

/// T230: 상대 각도(도, 오른쪽 +)를 시계 방향 1~12시로(0도 = 12시).
int clockOf(double rel) {
  final h = (normDeg(rel) / 30).round() % 12;
  return h == 0 ? 12 : h;
}

String clockPhrase(int h, AppLanguage lang) =>
    lang == AppLanguage.ko ? '$h시 방향' : "$h o'clock";

/// 회전 안내인 turnType(12~19, 15 없음). 지점 안내까지 두 번 말한다.
bool isTurnType(int t) => t == 12 || t == 13 || t == 14 || (t >= 16 && t <= 19);

/// T230: 횡단보도 안내점(211~217). 예고만 하던 것을 도착 때도 말한다(12/11 실기기:
/// 횡단보도 앞 80초 동안 건널지 안내 없음).
bool isCrosswalkType(int t) => t >= 211 && t <= 217;

/// 판정표: turnType -> 말할 이름. null이면 말하지 않는다(11 직진, 1~7, 233,
/// 184~189 경유지, 200 출발, 201 목적지 — 목적지는 거리로 따로).
String? turnPhrase(int t, AppLanguage lang) {
  final ko = lang == AppLanguage.ko;
  return switch (t) {
    12 => ko ? '왼쪽' : 'left',
    13 => ko ? '오른쪽' : 'right',
    14 => ko ? '뒤로 돌기' : 'turn around',
    16 => ko ? '8시 방향' : "8 o'clock",
    17 => ko ? '10시 방향' : "10 o'clock",
    18 => ko ? '2시 방향' : "2 o'clock",
    19 => ko ? '4시 방향' : "4 o'clock",
    125 => ko ? '육교' : 'overpass',
    126 => ko ? '지하보도' : 'underpass',
    127 => ko ? '계단' : 'stairs',
    128 => ko ? '경사로' : 'ramp',
    129 => ko ? '계단과 경사로' : 'stairs and ramp',
    218 => ko ? '엘리베이터' : 'elevator',
    211 => ko ? '횡단보도' : 'crosswalk',
    212 => ko ? '왼쪽 횡단보도' : 'crosswalk on the left',
    213 => ko ? '오른쪽 횡단보도' : 'crosswalk on the right',
    214 => ko ? '8시 방향 횡단보도' : "crosswalk at 8 o'clock",
    215 => ko ? '10시 방향 횡단보도' : "crosswalk at 10 o'clock",
    216 => ko ? '2시 방향 횡단보도' : "crosswalk at 2 o'clock",
    217 => ko ? '4시 방향 횡단보도' : "crosswalk at 4 o'clock",
    _ => null,
  };
}

int roundTo10(double m) => math.max(10, (m / 10).round() * 10);

String turnPreMessage(double ahead, int t, AppLanguage lang) {
  final p = turnPhrase(t, lang)!;
  final r = roundTo10(ahead);
  return lang == AppLanguage.ko ? '$r미터 앞 $p' : '$p in $r meters';
}

/// 지점 안내. T230: [clock](나침반으로 잰, 지금 몸 기준 갈 방향)이 있으면 티맵의
/// 왼쪽·오른쪽 대신 그것을 말한다 — 12/11 실기기에서 "오른쪽으로 도세요" 뒤 가게로 들어감.
String turnAtMessage(int t, AppLanguage lang, {int? clock}) {
  final ko = lang == AppLanguage.ko;
  // T236: 횡단보도는 위치만 알린다 — 앱은 신호를 확인하지 않으므로 "건너세요"(횡단
  // 허가로 들림)를 쓰지 않는다(Astra 판정 R1, `train/field_1214/ASTRA_PRIORITY.md`).
  if (isCrosswalkType(t)) {
    if (clock != null) {
      return ko
          ? '건너는 방향은 $clock시'
          : "The crossing direction is ${clockPhrase(clock, lang)}";
    }
    final p = turnPhrase(t, lang)!;
    if (!ko) return '$p here';
    // 211은 방향을 모른다. 나머지는 '왼쪽 횡단보도' -> '왼쪽에 횡단보도'.
    return t == 211
        ? '경로상 횡단보도 근처'
        : p.replaceFirst(' 횡단보도', '에 횡단보도');
  }
  if (clock != null) {
    // T255: 한국어는 명령 대신 경로가 있는 쪽을 말한다(걷는 방향이 다를 때와 같은 문장).
    if (ko) return headingOffMessage(clock, lang);
    return clock == 12 ? 'Go this way' : 'Turn to ${clockPhrase(clock, lang)}';
  }
  if (t == 14) return ko ? '경로는 뒤쪽' : 'Turn around now';
  final p = turnPhrase(t, lang)!;
  return ko ? '경로는 $p' : 'Turn $p now';
}

/// T230: 돈 뒤 맞는 방향을 보고 있을 때.
String headingOkMessage(AppLanguage lang) =>
    lang == AppLanguage.ko ? '경로 맞아요' : 'Right direction';

/// T230: 걷는 방향이 경로와 크게 다를 때.
String headingOffMessage(int clock, AppLanguage lang) => lang == AppLanguage.ko
    ? '경로는 ${clockPhrase(clock, lang)}'
    : "The route is at ${clockPhrase(clock, lang)}";

/// T265(사용자 승인 2026-12-29): 길에서 옆으로 멀어지는 중일 때.
String leavingMessage(int clock, AppLanguage lang) => lang == AppLanguage.ko
    ? '길에서 멀어짐. 돌아갈 방향은 $clock시'
    : 'Leaving the route. The way back is at ${clockPhrase(clock, lang)}';

/// T267(사용자 승인 2026-12-30): [clock]은 몸 기준 목적지 쪽. 게임 12/30에서 세 번 모두 목적지를
/// 7~8m 옆에 두고 지나갔다.
String arrivedMessage(AppLanguage lang, {int? clock}) {
  final ko = lang == AppLanguage.ko;
  final near = ko ? '목적지 근처' : 'Near your destination';
  if (clock == null) return near;
  return ko ? '$near, $clock시 방향' : '$near, at ${clockPhrase(clock, lang)}';
}

/// T267: 목적지 쪽을 말할 최소 거리 = GPS 정확도의 이 배수. 12/26·12/27 실제 폰은 정확도 가운데
/// 8m — 8m 앞이면 방향이 45도 안에 맞을 확률이 74%, 15m 앞이면 96%(모의 계산). 추정값.
const double kArriveDirAcc = 1.5;

String offRouteMessage(AppLanguage lang) => lang == AppLanguage.ko
    ? '경로 이탈, 다시 찾는 중'
    : 'Off route. Finding a new route';

String rerouteFailedMessage(AppLanguage lang) => lang == AppLanguage.ko
    ? '새 경로 찾기 실패'
    : 'Could not find a new route';

/// 지점 안내를 하는 안내점(회전·횡단보도).
bool _hasAt(int t) => isTurnType(t) || isCrosswalkType(t);

/// 진행 거리로 안내 문장을 정한다. 같은 지점의 예고·지점 안내는 한 번씩.
/// T230: 다음 안내점 **하나만** 본다 — 그 점을 지나기 전엔 뒤 점을 말하지 않는다
/// (12/11 실기기: 19초에 예고 4개, 두 번째 횡단보도 건너기 전에 "오른쪽으로 도세요").
class NavGuide {
  final RouteGeometry geo;
  final _pre = <int>{};
  final _at = <int>{};

  /// T261: 12m 안에서 한 번이라도 말한 횡단보도 안내점 번호.
  final _near = <int>{};

  /// T257: 횡단 뒤에 한 번 더 예고한 안내점 번호.
  final _preAgain = <int>{};

  /// T257: 카메라로 다 건넌 것을 본 횡단보도 안내점 번호.
  final _crossed = <int>{};

  /// T266: "길에서 멀어짐"을 말한 뒤 아직 길로 돌아오지 않았다.
  bool _left = false;

  /// T241: 지점 안내를 요청했지만 아직 말하지 못한 안내점 번호. 실제로 말해야 [_at]에
  /// 들어간다([finishAt]) — 전에는 요청만 하고 버려져도 말한 것으로 쳐서 다시 안 나왔다
  /// (시뮬 12/23 auto_m1_22 s53.4 "9시 방향으로 도세요" budget, 15초 멈춤).
  int? asking;
  bool arrived = false;

  /// 마지막으로 지점 안내를 한 안내점 번호(방향 확인용).
  int? lastAt;

  /// T257: 마지막으로 예고한 안내점 번호.
  int? lastPre;
  NavGuide(this.geo);

  /// 이번 위치에서 말할 문장. 횡단 중이면 보류(표시하지 않으므로 다음 위치에서
  /// 남은 거리로 다시 정한다 — 늦은 말을 쌓지 않는다).
  /// [heading]: 지금 몸이 보는 방위(나침반). 있으면 지점 안내를 시계 방향으로.
  /// [afterCrossing](T257): 카메라가 횡단이 끝났다고 본 순간. 다음 안내점은 전에 예고했어도
  /// 한 번만 더 말한다. [crossed]: 그 끝이 '다 건넘'이면 true — 이미 안내한 횡단보도는 GPS가
  /// 아직 그 둘레여도 지난 것으로 친다. 연석에서 잘못 시작한 횡단이 풀린 것(none)이면 아직
  /// 안 건넜으므로 그 횡단보도에 머문다.
  /// [atKerb](T261): 카메라가 횡단보도를 바로 앞에서 보고 있다. 시계 방향은 건너는 길의
  /// 방향이라 연석에 닿기 전에 말하면 그쪽으로 돌아선다(게임 12/28: 연석 12m 안 29번 중
  /// 20번이 연석 쪽과 45도 넘게 다름). 그 전에는 거리만 말한다.
  /// [toEnd](T266): 지금 자리에서 길 끝까지 직선 거리(m). 위치를 모르면 null.
  String? message(double s, AppLanguage lang,
      {bool onCrosswalk = false,
      double? heading,
      bool afterCrossing = false,
      bool crossed = false,
      bool atKerb = false,
      double? toEnd}) {
    // T241: 도착도 횡단 중에는 말하지 않는다(말하면서 안내를 끝내 버린다).
    if (arrived || onCrosswalk) return null;
    if (crossed) {
      for (final i in _near) {
        final ahead = geo.guides[i].s - s;
        if (ahead >= -kPassedM && ahead <= kTurnAtM) _crossed.add(i);
      }
    }
    // T266: 남은 꺾는 곳·횡단보도를 먼저 말한다. 전에는 마지막 꺾는 곳을 말하기 전에 도착이
    // 안내를 끝냈다(게임 12/30 도착 말 4번 모두).
    final left = geo.length - s;
    // T272: 길을 따라 남은 거리만 보면 옆으로 벗어난 사람에게도 도착을 말하고 안내를 끝낸다
    // (게임 12/30: 길에서 23~25m 옆, 목적지까지 33m). 직선 거리도 같은 거리 안이어야 한다.
    if (left <= kArriveM &&
        (toEnd ?? 0) <= kArriveM &&
        (left <= kArriveLeftM ||
            (toEnd ?? double.infinity) <= kArriveStraightM ||
            !_guideLeft(s))) {
      arrived = true;
      return arrivedMessage(lang);
    }
    for (var i = 0; i < geo.guides.length; i++) {
      final g = geo.guides[i];
      if (turnPhrase(g.turnType, lang) == null) continue;
      final ahead = g.s - s;
      if (ahead < -kPassedM || _crossed.contains(i)) continue;
      if (_hasAt(g.turnType) && ahead <= kTurnAtM) {
        // 이 점을 지날 때까지 다음 점은 기다린다.
        if (asking == i || _at.contains(i)) return null;
        _pre.add(i);
        if (isCrosswalkType(g.turnType)) {
          final first = _near.add(i);
          // 위치만으로는 말하지 않는다: 안내점이 연석보다 2m쯤 앞이라, 걷거나 도는 중에
          // 말해 틀렸다(게임 12/28 rc2 5번 중 4번, 최대 59도).
          if (!atKerb) {
            if (!first) return null;
            lastPre = i;
            return _preText(g, ahead, lang, heading: heading);
          }
        }
        lastAt = i;
        asking = i;
        return _atText(g, _clock(g, heading), lang);
      }
      if (ahead <= kTurnPreM && (_pre.add(i) || afterCrossing && _preAgain.add(i))) {
        lastPre = i;
        return _preText(g, ahead, lang);
      }
      return null;
    }
    return null;
  }

  /// T266: 길 끝까지 아직 지나지 않은 꺾는 곳이나 건너지 않은 횡단보도가 있는가.
  bool _guideLeft(double s) {
    for (var i = 0; i < geo.guides.length; i++) {
      final g = geo.guides[i];
      final ahead = g.s - s;
      if (isTurnType(g.turnType) && ahead > 0) return true;
      if (isCrosswalkType(g.turnType) &&
          ahead >= -kPassedM &&
          !_crossed.contains(i)) {
        return true;
      }
    }
    return false;
  }

  /// T266: "길에서 멀어짐"을 말했다.
  void noteLeft() => _left = true;

  /// T266: 멀어졌던 사람이 길로 돌아왔으면 앞의 꺾는 곳을 다시 말하게 한다. 전에는 한 번
  /// 말한 곳이라 말없이 또 지나쳤다(게임 12/30 voice3_B1: 한 모퉁이에서 14분).
  /// 횡단보도는 다시 말하지 않는다 — 횡단보도 옆으로 돌아온 사람이 그 자리에서 건넌다
  /// (게임 12/30 voice4_603_new: 두 번 다시 말한 뒤 두 번 다 4m·8m 옆에서 출발).
  void noteBack(double s, double d) {
    if (!_left || d > kBackM) return;
    _left = false;
    for (var i = 0; i < geo.guides.length; i++) {
      final g = geo.guides[i];
      if (!_hasAt(g.turnType) || g.s - s < -kPassedM || _crossed.contains(i)) {
        continue;
      }
      if (isTurnType(g.turnType)) {
        _at.remove(i);
        redoPre(i);
      }
      return;
    }
  }

  /// T257: 횡단 직후 차례를 기다린 예고 [i]를 말하기 직전에 지금 거리로 다시 정한다.
  /// 이미 지났으면 null.
  String? preNow(int i, double s, AppLanguage lang, {double? heading}) {
    final g = geo.guides[i];
    return g.s < s ? null : _preText(g, g.s - s, lang, heading: heading);
  }

  /// T261: 12m 안의 횡단보도는 방향 없이 말한다. 5m 안이면 "10미터 앞"이 틀린 말이다.
  /// T267(사용자 승인 2026-12-30): 몸이 길을 따라가고 있으면 5~12m에서도 왼쪽·오른쪽을 말한다.
  /// 티맵의 왼쪽은 길을 따라온 사람 기준이라, 몸이 다른 쪽이거나 나침반이 없으면 전처럼 뺀다.
  String _preText(GuidePoint g, double ahead, AppLanguage lang,
      {double? heading}) {
    final from = math.max(0.0, g.s - kTurnAtM);
    final along = heading != null &&
        g.s - from > 1 &&
        angleDiff(geo.bearingAhead(from, g.s - from), heading).abs() <= 45;
    if (!isCrosswalkType(g.turnType) ||
        ahead > kTurnAtM ||
        along && ahead >= 5) {
      return turnPreMessage(ahead, g.turnType, lang);
    }
    return ahead < 5 ? turnAtMessage(211, lang) : turnPreMessage(ahead, 211, lang);
  }

  /// T257: 예고 [i]를 말하지 못했다 — 다음에 다시 정한다.
  void redoPre(int i) {
    _pre.remove(i);
    _preAgain.remove(i);
    _near.remove(i);
  }

  /// T282: 다음 안내점이 아직 안 건넌 횡단보도이고 [kTurnAtM] 안인가.
  bool crosswalkNear(double s) {
    for (var i = 0; i < geo.guides.length; i++) {
      final g = geo.guides[i];
      if (g.s - s < -kPassedM || _crossed.contains(i)) continue;
      if (turnPhrase(g.turnType, AppLanguage.ko) == null) continue;
      return isCrosswalkType(g.turnType) && g.s - s <= kTurnAtM;
    }
    return false;
  }

  int? _clock(GuidePoint g, double? heading) => heading == null
      ? null
      : clockOf(angleDiff(geo.bearingAhead(g.s, 10), heading));

  String _atText(GuidePoint g, int? clock, AppLanguage lang) =>
      turnAtMessage(g.turnType, lang, clock: g.turnType == 14 ? null : clock);

  /// T241: 기다리던 지점 안내 [i]를 말하기 직전에 지금 위치·방향으로 다시 정한다.
  /// 이미 지났거나 돌았으면 null. [asked]는 처음 요청한 문장.
  String? atNow(int i, double s, AppLanguage lang,
      {double? heading, required String asked}) {
    final g = geo.guides[i];
    if (g.s - s < -kPassedM) return null;
    final clock = _clock(g, heading);
    if (clock == 12 &&
        isTurnType(g.turnType) &&
        asked != turnAtMessage(g.turnType, lang, clock: 12)) {
      return null;
    }
    return _atText(g, clock, lang);
  }

  /// T241: 지점 안내 [i]가 끝났다. [again]이면 말하지 못했으니 다음에 다시 정한다.
  void finishAt(int i, {bool again = false}) {
    if (asking == i) asking = null;
    if (!again) _at.add(i);
  }

  /// T230: 방향 확인의 목표 방위. 지점 안내를 한 점을 아직 지나지 않았으면 그 점 뒤
  /// 경로, 아니면 지금 위치 앞 15m.
  double targetBearing(double s) {
    final i = lastAt;
    if (i != null && geo.guides[i].s - s >= -kPassedM) {
      return geo.bearingAhead(geo.guides[i].s, 10);
    }
    return geo.bearingAhead(s, 15);
  }

  /// T230: 아직 말하지 않은 지점 안내가 20m 안에 있으면 방향 확인을 쉰다(곧 꺾일
  /// 길을 "벗어났다"고 하지 않게).
  bool turnPending(double s) {
    for (var i = 0; i < geo.guides.length; i++) {
      final g = geo.guides[i];
      final ahead = g.s - s;
      if (ahead < -kPassedM || !_hasAt(g.turnType)) continue;
      return ahead <= 20 && !_at.contains(i);
    }
    return false;
  }

  /// 아직 지나지 않은 다음 회전 안내점(미니맵 밑 글자용).
  GuidePoint? nextTurn(double s) {
    for (final g in geo.guides) {
      if (isTurnType(g.turnType) && g.s - s >= -kPassedM) return g;
    }
    return null;
  }
}

/// T204 미니맵 방향: 걷는 중(0.8m/s 이상, 추정)이면 GPS 진행 방향, 아니면 직전
/// 값을 유지(null이면 북쪽 위). T230부터는 나침반이 안정적일 때 나침반이 먼저다([pickHeading]).
double? gpsHeading(double speed, double heading, double? last) =>
    speed >= 0.8 && heading >= 0 ? heading : last;

/// T230(사용자 결정 2026-12-11): 몸을 돌리면 바로 반영되게 나침반 먼저. 표본 퍼짐이
/// [kCompassMaxSpreadDeg]를 넘으면(흔들림·자기 교란) GPS 방향.
({double? heading, String src}) pickHeading(
    ({double mean, double spread})? compass, double? gps) {
  if (compass != null && compass.spread <= kCompassMaxSpreadDeg) {
    return (heading: compass.mean, src: 'compass');
  }
  return (heading: gps, src: gps == null ? 'none' : 'gps');
}

/// T230: 몸이 향한 방향과 경로 방향을 비교해 말한다.
/// - 지점 안내 뒤 20초 안에 목표 ±30° 안을 1.5초 보면 "맞는 방향입니다" 한 번.
/// - 걷는 중(GPS 0.5m/s 이상) 목표와 60°보다 크게 4초 어긋나면 "길은 N시 방향입니다",
///   15초에 한 번까지. 횡단 중·곧 꺾일 곳에서는 쉰다.
class HeadingCheck {
  static const okDeg = 30.0, offDeg = 60.0;
  static const okHold = Duration(milliseconds: 1500);
  static const offHold = Duration(seconds: 4);
  static const offGap = Duration(seconds: 15);
  static const confirmWindow = Duration(seconds: 20);

  /// T275: 30~60°만 어긋난 채 걸으면 아무 말이 없었다(게임 12/30 recd1: 바닥 길 표시는
  /// 22~47° 오른쪽인데 15초 넘게 침묵, 옆으로 7m 벗어나 벽에 막힘). 나침반만 믿으면 거짓이
  /// 많으므로 GPS 진행 방향도 같은 쪽으로 [courseDeg] 넘게 어긋날 때만 말한다. 수치는 추정값
  /// (실제 폰 38분 재생에서 1번, 게임 361분에서 46번).
  static const courseDeg = 15.0;
  static const midHold = Duration(seconds: 5);

  /// T284: 멈춰 선 사람이 길과 60° 넘게 어긋나 있으면 10초 뒤, 30초 간격으로 말한다(게임
  /// 12/31 rgate602·603: 길을 등지고 서서 50초 넘게 침묵). 실제 12/27 밤 18분에서는 0번.
  static const stillHold = Duration(seconds: 10);
  static const stillGap = Duration(seconds: 30);

  DateTime? _turnAt, _okSince, _offSince, _offSaidAt, _midSince;

  /// 지점 안내를 막 했다.
  void noteTurn(DateTime now) {
    _turnAt = now;
    _okSince = null;
    _offSince = null;
    _midSince = null;
  }

  String? update(DateTime now,
      {required double? heading,
      required double target,
      required bool walking,
      required bool hold,
      bool standing = false,
      double? course,
      required AppLanguage lang}) {
    if (heading == null || hold) {
      _okSince = null;
      _offSince = null;
      _midSince = null;
      return null;
    }
    final rel = angleDiff(target, heading);
    final t = _turnAt;
    if (t != null) {
      if (now.difference(t) > confirmWindow) {
        _turnAt = null;
      } else if (rel.abs() <= okDeg) {
        _okSince ??= now;
        if (now.difference(_okSince!) >= okHold) {
          _turnAt = null;
          _okSince = null;
          return headingOkMessage(lang);
        }
      } else {
        _okSince = null;
      }
    }
    final courseRel = course == null ? 0.0 : angleDiff(target, course);
    final mid = walking &&
        rel.abs() > okDeg &&
        courseRel.abs() >= courseDeg &&
        rel.sign == courseRel.sign;
    _midSince = mid ? _midSince ?? now : null;
    final off = (walking || standing) && rel.abs() > offDeg;
    _offSince = off ? _offSince ?? now : null;
    final said = _offSaidAt;
    if (((off &&
                now.difference(_offSince!) >= (walking ? offHold : stillHold)) ||
            (mid && now.difference(_midSince!) >= midHold)) &&
        (said == null ||
            now.difference(said) >= (walking ? offGap : stillGap))) {
      _offSaidAt = now;
      _offSince = null;
      _midSince = null;
      return headingOffMessage(clockOf(rel), lang);
    }
    return null;
  }
}

/// 경로 이탈: 정확도 좋은 위치가 [kOffRouteM]보다 3번 연속, 10초 이상 멀면 true.
/// T254: 경로와 다른 쪽을 향한 채(headingOff) 계속 멀어지면 [kOffRouteM] 전에도 true — 3번
/// 연속·8초 이상, [kLeavingM] 넘게 떨어졌고 그동안 늘어난 거리가 GPS 오차보다 클 때.
class OffRouteDetector {
  int _count = 0;
  DateTime? _since;

  int _awayCount = 0;
  DateTime? _awaySince;
  double _awayFrom = 0, _awayLast = 0;

  bool update(double lateral, double accuracy, DateTime now,
      {bool headingOff = false}) {
    if (accuracy > kOffRouteMaxAccuracyM) return false;
    final leaving = _leaving(lateral, accuracy, now, headingOff);
    return _far(lateral, now) || leaving;
  }

  bool _leaving(double lateral, double accuracy, DateTime now, bool headingOff) {
    if (!headingOff) {
      _awaySince = null;
      return false;
    }
    if (_awaySince == null || lateral < _awayLast) {
      _awaySince = now;
      _awayFrom = lateral;
      _awayCount = 0;
    }
    _awayLast = lateral;
    _awayCount++;
    return _awayCount >= 3 &&
        now.difference(_awaySince!) >= const Duration(seconds: 8) &&
        lateral >= kLeavingM &&
        lateral - _awayFrom > accuracy;
  }

  bool _far(double lateral, DateTime now) {
    if (lateral <= kOffRouteM) {
      _count = 0;
      _since = null;
      return false;
    }
    _count++;
    _since ??= now;
    return _count >= 3 && now.difference(_since!) >= const Duration(seconds: 10);
  }

  void reset() {
    _count = 0;
    _since = null;
    _awaySince = null;
  }
}

/// T265: 길을 따라가지는 않고 옆으로만 멀어지는가. 횡단보도를 그냥 지나치면 진행 거리가 멈춰
/// 곧 꺾일 곳으로 보여 [HeadingCheck]가 쉬고, 재탐색(20~30m)까지 아무 말이 없었다
/// (게임 12/29 1.1km 3번에서 도움받은 18번 중 8번).
/// 최근 4.5~12초 사이에 옆 거리가 4m 넘게, 그리고 진행한 거리보다 많이 늘었고, 몸이 길 반대쪽을
/// 볼 때만 참 — GPS만 옆으로 튄 사람은 길 방향을 보고 있다. 수치는 게임 기록으로 정한 추정값.
class LeavingDetector {
  static const minM = 10.0, growM = 4.0, awayDeg = 90.0;
  static const minSpan = Duration(milliseconds: 4500);
  static const maxSpan = Duration(seconds: 12);
  static const gap = Duration(seconds: 15);

  final _h = <(DateTime, RouteFix)>[];
  DateTime? _saidAt;

  /// 방금 말했다 — 그동안 "경로는 N시"(앞쪽 경로 방향)가 다른 숫자를 말하지 않게.
  bool saidRecently(DateTime now) =>
      _saidAt != null && now.difference(_saidAt!) < gap;

  /// T267: 다른 판정([HeadingCheck])이 돌아갈 방향을 말했다.
  void noteSaid(DateTime now) => _saidAt = now;

  /// 앱이 갈 방향을 말했다 — 그 뒤의 움직임만 보고 다시 판정한다(막 도는 사람에게 다른
  /// 숫자를 말하지 않게. 게임 12/28 t263_rc9_p_5: 2초 뒤에 겹쳤다).
  void noteDirection() => _h.clear();

  /// [back]: 몸 기준 돌아갈 방향(도). 나침반을 못 믿으면 null.
  bool update(RouteFix fix, double accuracy, DateTime now,
      {required double? back, required bool hold}) {
    if (accuracy > kOffRouteMaxAccuracyM) return false;
    _h.removeWhere((e) => now.difference(e.$1) > maxSpan);
    final leaving = fix.d >= minM &&
        _h.any((e) =>
            now.difference(e.$1) >= minSpan &&
            fix.d - e.$2.d >= growM &&
            fix.d - e.$2.d >= (fix.s - e.$2.s).abs());
    _h.add((now, fix));
    if (!leaving ||
        hold ||
        back == null ||
        back.abs() < awayDeg ||
        saidRecently(now)) {
      return false;
    }
    _saidAt = now;
    return true;
  }

  void reset() {
    _h.clear();
    _saidAt = null;
  }
}

/// T276: "목적지 근처"를 말하고 안내를 끝낸 뒤, 목적지에서 다시 멀어지는가. 게임 12/30
/// recd1·recm1·recm2는 그 말 뒤 아무 안내 없이 지나치거나 멀어져 도착하지 못했다.
/// 한 번이라도 GPS 오차 안까지 갔으면 다 온 것으로 보고 그만둔다. 수치는 추정값.
class ArrivedWatch {
  static const awayM = 8.0, farM = 40.0;
  static const gap = Duration(seconds: 8), limit = Duration(minutes: 3);
  static const maxSay = 3;

  ArrivedWatch(this._startedAt) : _saidAt = _startedAt;

  final DateTime _startedAt;
  DateTime _saidAt;
  double _min = double.infinity;
  int _said = 0;
  bool done = false;

  /// [m]: 목적지까지 직선 거리. 다시 말해야 하면 true.
  bool update(double m, double accuracy, DateTime now) {
    if (done || accuracy > kOffRouteMaxAccuracyM) return false;
    if (m < _min) _min = m;
    if (_min <= accuracy ||
        m > farM ||
        _said >= maxSay ||
        now.difference(_startedAt) > limit) {
      done = true;
      return false;
    }
    return m - _min >= math.max(awayM, accuracy) &&
        now.difference(_saidAt) >= gap;
  }

  /// 말했다 — 여기서 다시 멀어질 때만 또 말한다.
  void noteSaid(DateTime now) {
    _said++;
    _saidAt = now;
    _min = double.infinity;
  }
}

/// 재탐색 제한: 30초 간격, 경로당 20번(티맵 하루 무료 한도 보호).
class RerouteLimiter {
  DateTime? _last;
  int count = 0;

  bool tryAcquire(DateTime now) {
    if (count >= 20) return false;
    final last = _last;
    if (last != null && now.difference(last) < const Duration(seconds: 30)) {
      return false;
    }
    _last = now;
    count++;
    return true;
  }
}
