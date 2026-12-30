import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'main.dart' as app;
import 'screens/camera_screen.dart';
import 'services/walk_info.dart';
import 'sim/event_uplink.dart';
import 'sim/frame_server.dart';
import 'sim/http_fixtures.dart';
import 'sim/sim_preview.dart';

/// T220 시뮬레이터 진입점(설계서 `train/sim/t218/sim_build.md` §2 A안).
/// 배포 진입점 `main.dart`는 이 파일과 `sim/`을 import하지 않는다(import 경계 테스트).
///
/// 빌드: `flutter build apk --profile -t lib/main_sim.dart
///   --dart-define=TMAP_KEY=sim --dart-define=DATA_GO_KR_KEY=sim`
/// 실행 전: `adb reverse tcp:47218 tcp:47218`. GPS·가속도는 에뮬레이터 명령
/// (`adb emu geo fix`, `adb emu sensor set`)으로 넣는다 — 앱 수정 없음(§1-2).
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  WalkInfoService.debugHttpGet = HttpFixtures(() async {
    final ext = await getExternalStorageDirectory();
    return ext == null
        ? null
        : Directory('${ext.path}${Platform.pathSeparator}sim_fixtures');
  }).get;

  final why = simStartRefusal(
    keys: const [kTmapKey, kDataGoKrKey, kGgKey],
    httpOverridden: WalkInfoService.debugHttpGet != null,
  );
  if (why != null) {
    runApp(MaterialApp(
      home: Scaffold(body: Center(child: Text('시뮬레이터 시작 거부: $why'))),
    ));
    return;
  }

  final link = SimFrameServer()..start();
  CameraScreen.debugFrameSource = () => link.frames;
  // shortcut: 게임 그림은 720x480(세우면 2:3)로 고정, 크기를 바꾸면 프레임에서 읽는다.
  CameraScreen.debugPreview =
      (child: SimPreview(() => link.frames), aspect: 2 / 3);
  installEventUplink(link.sendEvent);
  app.main();
}
