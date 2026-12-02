import 'dart:convert';
import 'dart:io';

/// T220 시뮬레이터 PR2: TMAP·공공데이터 HTTP 응답을 기기에 넣어 둔 JSON 파일로 대신한다
/// (`WalkInfoService.debugHttpGet`). 망으로는 절대 나가지 않는다 — 파일이 없으면 throw.
///
/// 파일 이름 = 주소 경로의 `/`를 `_`로 바꾼 것 + `.json`
/// (예: `/tmap/routes/pedestrian` → `tmap_routes_pedestrian.json`).
/// 위치 = 앱 전용 외부 저장소 `files/sim_fixtures/`
/// (`adb push x.json /sdcard/Android/data/io.github.ssong2332.walkguide/files/sim_fixtures/`).
class HttpFixtures {
  HttpFixtures(this.dir);

  /// 파일이 들어 있는 폴더. null이면 저장소를 못 쓰는 것.
  final Future<Directory?> Function() dir;

  static String fileName(Uri uri) =>
      '${uri.path.replaceAll(RegExp(r'^/+'), '').replaceAll('/', '_')}.json';

  Future<Map<String, dynamic>> get(Uri uri, Map<String, String> headers) async {
    final d = await dir();
    // 기록에 남는 예외 문장에는 쿼리(키가 들어갈 수 있음)를 넣지 않는다 — 파일 이름만.
    if (d == null) throw const HttpException('sim fixture dir unavailable');
    final f = File('${d.path}${Platform.pathSeparator}${fileName(uri)}');
    if (!await f.exists()) {
      throw HttpException('sim fixture missing: ${fileName(uri)}');
    }
    return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
  }
}

/// 시뮬레이터 빌드에 넣을 수 있는 키 값: 비었거나 이 가짜 표식뿐.
const String kSimFakeKey = 'sim';

/// 시뮬레이터 시작을 거부할 이유(문장), 괜찮으면 null.
/// 실제 키가 들어 있거나 HTTP 덮어쓰기가 없으면 거부한다(설계서 §7 마지막 항목).
String? simStartRefusal({
  required List<String> keys,
  required bool httpOverridden,
}) {
  if (keys.any((k) => k.isNotEmpty && k != kSimFakeKey)) {
    return '실제 API 키가 들어 있습니다. 시뮬레이터 빌드는 --dart-define=...=$kSimFakeKey 만 씁니다';
  }
  if (!httpOverridden) return 'HTTP 덮어쓰기(debugHttpGet)가 없습니다';
  return null;
}
