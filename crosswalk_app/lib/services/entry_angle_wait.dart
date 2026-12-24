import 'direction_resolver.dart';

/// T243(사용자 승인 2026-12-24): 횡단보도 위로 들어온 직후 각도가 아직 없으면 분류기의
/// 좌우를 쓰지 않고 front로 둔다 — "횡단보도 진입"만 말하고 방향은 각도가 나온 뒤.
/// 근거: 12/24 08:46:31·08:46:50 "진입. 10시 방향"이 0.16·0.42초 만에 끊기고 반대쪽
/// 안내로 바뀜. 지난 기록에서 좌우로 진입한 226번 중 첫 각도가 반대 8번, 똑바름 35번.
///   | 직전 상태   | 이번 판정 | 각도 | 진입 뒤 경과 | 결과            |
///   | 위 아님     | 위        | 없음 | —            | front(기다림 시작) |
///   | (기다리는 중) | 위      | 없음 | < [maxWait]  | front           |
///   | (기다리는 중) | 위      | 없음 | >= [maxWait] | 이번 판정 그대로 |
///   | —           | 위        | 있음 | —            | 이번 판정 그대로 |
///   | —           | 위 아님   | —    | —            | 이번 판정 그대로 |
class EntryAngleWait {
  /// 진입 뒤 첫 각도까지 중앙 0.27초·99% 0.54초(지난 기록 375번).
  static const Duration maxWait = Duration(seconds: 1);

  DateTime? _since;

  String apply(String previous, String detected, DateTime now,
      {required bool hasAngle}) {
    if (hasAngle || !DirectionResolver.isOnCrosswalk(detected)) {
      _since = null;
      return detected;
    }
    if (!DirectionResolver.isOnCrosswalk(previous)) _since = now;
    final since = _since;
    if (since != null && now.difference(since) < maxWait) return 'front';
    _since = null;
    return detected;
  }
}
