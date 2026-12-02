import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// T220 시뮬레이터 PR2 (설계서 §2): 배포 코드가 시뮬레이터 코드를 끌어오지 않는다.
// `lib/main_sim.dart`와 `lib/sim/*` 밖에서 `sim/`·`main_sim.dart`를 import·export·part 하면 실패.

final _directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
    multiLine: true);

bool _isSimTarget(String uri) =>
    uri.endsWith('main_sim.dart') ||
    uri.startsWith('sim/') ||
    uri.contains('/sim/') ||
    uri.startsWith('package:crosswalk_app/sim/');

bool _mayUseSim(String path) {
  final p = path.replaceAll('\\', '/');
  return p.endsWith('lib/main_sim.dart') || p.contains('lib/sim/');
}

/// [source] 안에서 시뮬레이터 코드를 가리키는 지시문 대상들.
List<String> simDirectives(String source) => [
      for (final m in _directive.allMatches(source))
        if (_isSimTarget(m.group(1)!)) m.group(1)!
    ];

void main() {
  test('검출 함수 자체 확인(가짜 문장)', () {
    expect(simDirectives("import 'sim/frame_server.dart';"), hasLength(1));
    expect(simDirectives("import '../sim/http_fixtures.dart' show X;"),
        hasLength(1));
    expect(simDirectives('export "package:crosswalk_app/sim/event_uplink.dart";'),
        hasLength(1));
    expect(simDirectives("import 'main_sim.dart' as s;"), hasLength(1));
    expect(simDirectives("  part 'sim/x.dart';"), hasLength(1));
    expect(simDirectives("import 'services/simple.dart';\n"
        "import 'screens/camera_screen.dart';"), isEmpty);
    expect(_mayUseSim('lib/sim/frame_server.dart'), isTrue);
    expect(_mayUseSim(r'lib\main_sim.dart'), isTrue);
    expect(_mayUseSim('lib/main.dart'), isFalse);
  });

  test('lib/ 배포 코드는 sim/·main_sim.dart를 import하지 않는다', () {
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
    expect(files, isNotEmpty);
    // 시뮬레이터 쪽 파일이 실제로 있고 검사 대상에서만 빠지는지(빈 검사 방지).
    expect(files.where((f) => _mayUseSim(f.path)), isNotEmpty);
    final bad = <String>[
      for (final f in files)
        if (!_mayUseSim(f.path))
          for (final d in simDirectives(f.readAsStringSync())) '${f.path}: $d'
    ];
    expect(bad, isEmpty);
  });
}
