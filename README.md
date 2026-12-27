# crosswalk_app — 횡단보도 이탈 감지 (Crosswalk Deviation Detection)

시각장애인이 횡단보도를 건널 때 폰 카메라로 줄무늬를 보고, 좌우로 벗어나면 음성과 진동으로 바로 알려 주는 Flutter 앱입니다. 모델 추론은 기기 안에서 합니다. 네트워크는 사용자가 켠 "보행 정보"(TMAP·공공데이터)에서만 씁니다.
근거: `crosswalk_app/pubspec.yaml:2`, `crosswalk_app/lib/services/walk_info.dart`

> 2026-12-07 갱신. 이전 판은 7월(T2) 기준이라 3클래스 모델·테스트 14개 등 오래된 내용이었습니다.

## 상태 (master 기준)

출시 전 단계입니다. 실기기 시험과 시뮬레이터 시험을 계속하고 있습니다.

| 항목 | 상태 | 근거 |
|---|---|---|
| 횡단 판정 | 6클래스 분류기(`none/approach/front/left/right/crossed`) + 각도 회귀 모델로 방향을 정함 | `crosswalk_app/assets/model/labels.json`, `lib/services/direction_resolver.dart` |
| 보조 모델 | 좌우 위치 회귀, 노면 분할(점자블록·인도·차도·횡단보도) | `lib/services/position_estimator.dart`, `lib/services/surface_estimator.dart` |
| 안내 | 음성 우선순위 정책, 진동 단계·반복 주기, 서 있음 감지로 대기 중 음성 억제 | `docs/AudioPolicy.md`, `lib/services/audio_policy.dart`, `vibration_level_dwell.dart`, `stillness_detector.dart` |
| 화면 | 저시력용 큰 글씨 슬랩, 지면 화살표, 첫 실행 안내(손에 드는 자세·면책) | `lib/widgets/slab_guidance.dart`, `lib/services/ground_projection.dart`, `lib/screens/onboarding_screen.dart` |
| 보행 정보 (기본 꺼짐) | 주변 횡단보도 신호등·음향신호기, TMAP 보행자 경로 턴 안내, 경로 미니맵 | `lib/services/walk_info.dart`, `route_nav.dart`, `lib/widgets/route_overlay.dart` |
| BLE 좌우 진동 모듈 (개발 설정, 기본 꺼짐) | 앱 ↔ ESP32-C3 모듈 규약 v1 | `lib/services/vib_module.dart`, `hardware/vib_module/README.md`, `docs/T153_ble_vib.md` |
| 사건 기록 | 판정·음성·진동을 JSON Lines로 폰에 저장(영상·위치는 남기지 않음), 설정에서 보내기 | `lib/services/event_log.dart`, `docs/EventLog.md` |
| 시뮬레이터 진입점 | `lib/main_sim.dart` + `lib/sim/` — PC가 보낸 프레임을 받아 판정하고 사건을 PC로 올림. 배포 진입점은 이를 import하지 않음(테스트로 검사) | `lib/sim/frame_server.dart`, `test/sim_import_boundary_test.dart` |
| 차량 접근 알림 | **앱에 없음** (분석·설계 단계) | `train/vehicle_t216/` |
| 모델 무결성 검사 | 켜짐 — 모델 4개 모두 로드 때 SHA-256 대조, 다르면 오류 | `lib/services/classifier.dart:160-193`, `assets/model/*.onnx.sha256` |
| 자동 테스트 | CI에서 897개 통과, 6개 건너뜀 (PR #217, run `47600037833`). 이 개발 PC에서는 `flutter_tester.exe`가 깨져 로컬 실행 안 됨 | `.github/workflows/build_apk.yml:56-58`, `CLAUDE.md` Verified Commands |

## 기술 스택

Flutter 3.32.2 (Dart SDK `>=3.0.0 <4.0.0`), `StatefulWidget`/`setState`. Android minSdk 26 (`android/app/build.gradle.kts:34`).

| 패키지 | 용도 |
|---|---|
| `camera`, `camera_platform_interface` | 후면 카메라 스트림, 줌 오류 수신 |
| `onnxruntime` | 기기 내 추론 |
| `image` | YUV420/BGRA → RGB 변환·축소 |
| `flutter_tts`, `vibration` | 음성·진동 안내 |
| `permission_handler`, `wakelock_plus` | 권한, 화면 꺼짐 방지 |
| `geolocator`, `sensors_plus` | 보행 정보 위치, 서 있음 감지 |
| `universal_ble` 1.2.0 (고정) | BLE 진동 모듈 |
| `path_provider`, `share_plus` | 기록 저장·보내기 |
| `crypto` | 모델 해시 검사 |

버전은 `crosswalk_app/pubspec.yaml`에 있습니다.

## 폴더 구성

| 경로 | 내용 |
|---|---|
| `crosswalk_app/` | 앱 본체 (`lib/screens`, `lib/services`, `lib/widgets`, `lib/sim`, `test/`) |
| `train/` | 학습·평가·실기기 기록 분석 스크립트 (PyTorch, ONNX 내보내기). 앱에는 들어가지 않음 |
| `train/sim/t218/` | 시뮬레이터 PC 쪽 하네스 (`harness.py`) |
| `hardware/vib_module/` | BLE 좌우 진동 모듈 펌웨어 (`vib_module.ino`, `vib_protocol.h`) |
| `docs/` | PRD, 설계, 판정표, 작업 목록 |
| `.github/workflows/build_apk.yml` | CI: 테스트 → 시뮬레이터 빌드 대조 → 배포 APK 빌드(+서명) |
| `ARCHITECTURE.md` (루트) | 옛 문서 — `docs/Architecture.md`를 볼 것 |

## 빌드와 실행

명령은 검증된 원문만 적습니다. 앱 빌드·테스트 명령은 `CLAUDE.md`의 "Verified Commands" 표에, 나머지 명령과 자세한 검증 기록은 `docs/Commands.md`에 있습니다.

`crosswalk_app/`에서:
```
flutter pub get
flutter test                   # CI에서만 검증됨
flutter build apk --release    # CI에서 검증됨. 로컬은 아래 참고
```

- 배포 빌드는 CI가 `--dart-define`으로 `BUILD_SHA`, `TMAP_KEY`, `DATA_GO_KR_KEY`, `GG_KEY`를 넣습니다(`build_apk.yml:89-92`). 키가 없으면 보행 정보가 동작하지 않습니다.
- **로컬 `--release` 빌드는 일부러 막혀 있습니다.** `android/app/build.gradle.kts`의 `release` 타입은 `GITHUB_ACTIONS=true`이거나 `-PallowDebugSigningForRelease=true`일 때만 디버그 서명으로 빌드하고, 아니면 `GradleException`을 냅니다. 로컬 시험용: `flutter build apk --release -PallowDebugSigningForRelease=true`. 이렇게 만든 APK는 배포하면 안 됩니다.
- 서명에는 `KEYSTORE_BASE64`/`KEY_ALIAS`/`KEY_PASSWORD`/`STORE_PASSWORD` 비밀값이 필요합니다. 없으면 CI는 서명 안 된 APK를 만듭니다.
- iOS는 CI에서 빌드하지 않습니다.

## 문서

| 문서 | 내용 |
|---|---|
| `docs/PRD.md` | 목표, 제품 형태, 측정 이력, 열린 질문 (기능 표 일부는 옛 내용) |
| `docs/Architecture.md` | 모듈 구성·데이터 흐름 |
| `docs/Tasks.md` | 작업 목록(T번호)과 결과 |
| `docs/AudioPolicy.md`, `SurfaceGuidance.md`, `CautionGuidance.md` | 음성·노면·주의 안내 판정표 |
| `docs/EventLog.md` | 사건 기록 항목·형식 |
| `docs/HardwarePlan.md`, `HardwareA_T152.md`, `T153_ble_vib.md` | 하드웨어 계획, 진동 모듈 |
| `docs/CaptureGuide.md`, `DesignBrief.md` | 촬영 안내, 화면 설계 |
| `docs/CHANGELOG.md`, `docs/DECISIONS.md` | 변경·결정 기록 (최근 내용은 `docs/Tasks.md`가 더 정확) |
| `AGENTS.md`, `CLAUDE.md` | 작업 규칙, 검증된 명령 |

## 알려진 한계

- 차량 접근 알림이 아직 앱에 없습니다.
- 로컬에서 `flutter test`를 돌릴 수 없어, 테스트 통과는 CI 결과로만 확인합니다.
- `docs/PRD.md` 기능 표와 `docs/CHANGELOG.md`는 최신 기능을 다 반영하지 못했습니다. 이 README는 코드 기준으로 정리했습니다.
