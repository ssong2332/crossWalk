# CLAUDE.md — Project Rules

## Prohibitions (override all other rules)
- No success reports without evidence (file:line, log, number).
- No unrequested modifications, refactoring, or deletions.
- No silent workarounds — report the blocker and get approval first.
- No guesses stated as facts — mark them as estimates and say how to verify.

## Project Overview
- Name: `crosswalk_app` (`crosswalk_app/pubspec.yaml:1`)
- Goal: On-device (offline, 추정) mobile app that warns a visually impaired user in real time, via voice + vibration, when they drift left/right off a crosswalk while crossing. (`docs/PRD.md` Goal, citing `pubspec.yaml:2`)
- Stack: Flutter (Dart, SDK `>=3.0.0 <4.0.0`), plain `StatefulWidget`/`setState`. Key packages (`crosswalk_app/pubspec.yaml:13-23`): `camera` ^0.11.0+2, `onnxruntime` ^1.4.0, `image` ^4.1.7, `flutter_tts` ^4.0.2, `vibration` ^2.0.0, `permission_handler` ^11.3.0, `wakelock_plus` ^1.2.5, `crypto` ^3.0.3 (SHA-256 check of the bundled models, e.g. `_verifyModelIntegrity` in `crosswalk_app/lib/services/classifier.dart`). Full rationale: `docs/Architecture.md` section 2.

## Verified Commands
Record commands verbatim after the first success: app build/test/run/analyze here, everything else in `docs/Commands.md`. Reuse without modification; if a change is needed, state what and why first.

**Read `docs/Commands.md` before running any analysis, retraining, simulator, slide-deck or firmware command.** It also has the full history of the Build and Test (local) rows.

| Purpose | Command | Verified on |
|---|---|---|
| Build | `flutter build apk --release` (run from `crosswalk_app/`) | CI only. **A bare local run fails by design** (T28 guard in `crosswalk_app/android/app/build.gradle.kts`: needs `GITHUB_ACTIONS=true` or `-PallowDebugSigningForRelease=true`); even with the flag, no local success is recorded. |
| Test (CI) | `flutter test` (run from `crosswalk_app/`) | CI — GitHub Actions run `29482819510` (`docs/Tasks.md` T11), "18 tests passed". |
| Test (local, this Windows PC) | Git Bash: `mkdir -p build/test_tmp && TEMP="$(pwd -W)/build/test_tmp" TMP="$(pwd -W)/build/test_tmp" /c/flutter/bin/flutter.bat test` — PowerShell: `New-Item -ItemType Directory -Force build\test_tmp \| Out-Null; $env:TEMP = "$PWD\build\test_tmp"; $env:TMP = $env:TEMP; C:\flutter\bin\flutter.bat test` (both run from `crosswalk_app/`) | LOCAL, 2026-12-25, `355f140` (master, Git Bash form) — "+1012 ~6: All tests passed!", ~2 min. **`TEMP`/`TMP` and the checkout/worktree path must be ASCII-only**, or `flutter_tester.exe` crashes ("Connection closed before test suite loaded"). `flutter` is not on PATH. PowerShell form changes `TEMP` for that shell session only. |
| Run | Emulator: see the "T218 keyboard manual mode" row in `docs/Commands.md`. No command is recorded for running on a real device; do not guess one. | LOCAL, 2026-12-06 (emulator only) |
| Flutter analyze (Git Bash) | from `crosswalk_app/`: `/c/flutter/bin/flutter analyze` (flutter is not on PATH in PowerShell) | LOCAL, 2026-12-25, `355f140` (master) — 2 known issues, exit 1 because of them: `unnecessary_import` (`camera_screen.dart`), `dead_null_aware_expression` (`feedback_service.dart`). Older branches differ (3 on `2c47634`); re-measure there before calling an issue new. |

## Report Template
```
### 결론: {한 줄 — 됐는가/안 됐는가/얼마나}
| 항목 | 결과 | 이전/기준값 | 근거 (파일:줄, 로그, 수치) |
### 문제/다음 단계: {있으면}
```

## Agent Workflow
- Agent contract (I/O, ownership, priority): AGENTS.md
- How to invoke agents: docs/PromptRules.md
- Completion criteria: docs/DefinitionOfDone.md
- Git rules: docs/GitWorkflow.md
