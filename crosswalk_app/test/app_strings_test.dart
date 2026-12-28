// Unit tests for T34's locale-to-language resolution and the externalized
// string tables (AppStrings). Pure logic, no platform channels involved.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/localization/app_strings.dart';

void main() {
  group('resolveAppLanguage', () {
    test('returns AppLanguage.en for an English locale', () {
      expect(resolveAppLanguage(const Locale('en')), AppLanguage.en);
      expect(resolveAppLanguage(const Locale('en', 'US')), AppLanguage.en);
    });

    test('is case-insensitive on the language code', () {
      expect(resolveAppLanguage(const Locale.fromSubtags(languageCode: 'EN')),
          AppLanguage.en);
    });

    test('falls back to AppLanguage.ko for a Korean locale', () {
      expect(resolveAppLanguage(const Locale('ko', 'KR')), AppLanguage.ko);
    });

    test('falls back to AppLanguage.ko for null (detection failure)', () {
      expect(resolveAppLanguage(null), AppLanguage.ko);
    });

    test('falls back to AppLanguage.ko for an unsupported language', () {
      // Only ko/en are supported (docs/Tasks.md T4); anything else must
      // fall back to Korean, not silently pick English.
      expect(resolveAppLanguage(const Locale('ja', 'JP')), AppLanguage.ko);
      expect(resolveAppLanguage(const Locale('fr')), AppLanguage.ko);
    });
  });

  test('T256: 바닥 신호등 문장은 보이는 색만 — 허가·안전 표현이 없다', () {
    List<String> of(AppLanguage l) {
      final s = AppStrings.of(l);
      return [
        s.floorSignalRedMessage,
        s.floorSignalGreenMessage,
        s.floorSignalChangedGreenMessage
      ];
    }

    expect(of(AppLanguage.ko), ['빨간불', '초록불, 남은 시간 모름', '초록불로 바뀜']);
    expect(of(AppLanguage.en), ['Red light', 'Green light, time left unknown', 'Changed to green']);
    for (final m in [...of(AppLanguage.ko), ...of(AppLanguage.en)]) {
      expect(m.toLowerCase(), isNot(matches(RegExp('건너|건널|안전|가세요|cross|safe|walk|go'))));
    }
  });

  group('ttsLocaleCode', () {
    test('maps AppLanguage.ko to ko-KR', () {
      expect(ttsLocaleCode(AppLanguage.ko), 'ko-KR');
    });

    test('maps AppLanguage.en to en-US', () {
      expect(ttsLocaleCode(AppLanguage.en), 'en-US');
    });
  });

  group('AppStrings.of', () {
    test('returns Korean strings for AppLanguage.ko', () {
      final strings = AppStrings.of(AppLanguage.ko);
      expect(strings.labelFront, '직진');
      // T51: new 5-class label.
      expect(strings.labelApproach, '앞에 횡단보도');
      // T63: 이탈 정도(모델 확신도 근사치)에 따른 2단계 문구.
      expect(strings.leftDeviationMessageMild, '2시 쪽으로');
      expect(strings.leftDeviationMessageSevere, '즉시 3시 쪽으로');
      expect(strings.rightDeviationMessageMild, '10시 쪽으로');
      expect(strings.rightDeviationMessageSevere, '즉시 9시 쪽으로');
      expect(strings.recoveredMessage, '방향 맞아요');
      // T102: 끝 전용 문구.
      expect(strings.labelLeftEdge, '왼쪽 끝');
      expect(strings.labelRightEdge, '오른쪽 끝');
      expect(strings.leftEdgeMessage, '3시 쪽으로, 가장자리');
      expect(strings.rightEdgeMessage, '9시 쪽으로, 가장자리');
      expect(strings.leftEdgeTurnedMessage, '위치는 왼쪽 끝');
      expect(strings.rightEdgeTurnedMessage, '위치는 오른쪽 끝');
      // T104: 노면 안내(사용자 확정 2026-09-30).
      expect(strings.surfaceRoadMessage, '차도 주의');
      expect(strings.surfaceDotBlockMessage, '멈춤 블록');
      expect(strings.surfaceLinearRightMessage, '점자블록 오른쪽');
      expect(strings.surfaceLinearLeftMessage, '점자블록 왼쪽');
      expect(strings.surfaceLinearLostMessage, '점자블록 벗어남');
      // T105: 주의 구역 안내(docs/CautionGuidance.md Q1·Q2 확정 문구).
      expect(strings.cautionManholeMessage, '발밑 주의');
      expect(strings.cautionTreeMessage, '가로수 주의');
      expect(strings.settingsCautionGuidanceLabel, '주의 구역 안내 (실험)');
      expect(strings.settingsSurfaceGuidanceLabel, '노면 안내 (실험)');
      // T106: 개발용 기록.
      expect(strings.settingsDevLogSectionHeader, '개발용 기록');
      expect(strings.settingsDevLogLabel, '기록 남기기');
      expect(strings.settingsDevLogShare, '기록 보내기');
      expect(strings.settingsDevLogShareEmpty, '보낼 기록이 없습니다');
      expect(strings.enteredCrosswalkMessage, '횡단보도 진입.');
      expect(strings.crossedCrosswalkMessage, '다 건넜어요.');
    });

    test('returns English strings for AppLanguage.en', () {
      final strings = AppStrings.of(AppLanguage.en);
      expect(strings.labelFront, 'Straight');
      // T51: new 5-class label.
      expect(strings.labelApproach, 'Crosswalk ahead');
      expect(strings.leftDeviationMessageMild, 'Move to the right');
      expect(strings.leftDeviationMessageSevere, 'Move right now');
      expect(strings.rightDeviationMessageMild, 'Move to the left');
      expect(strings.rightDeviationMessageSevere, 'Move left now');
      expect(strings.recoveredMessage, 'Go straight');
      expect(strings.labelLeftEdge, 'Left edge');
      expect(strings.labelRightEdge, 'Right edge');
      expect(strings.leftEdgeMessage, "Move to the right. You're at the edge");
      expect(strings.rightEdgeMessage, "Move to the left. You're at the edge");
      expect(strings.leftEdgeTurnedMessage, "You're at the left edge");
      expect(strings.rightEdgeTurnedMessage, "You're at the right edge");
      expect(strings.surfaceRoadMessage, 'Road ahead');
      expect(strings.surfaceLinearRightMessage, 'Guide blocks on the right');
      expect(strings.settingsSurfaceGuidanceLabel,
          'Surface guidance (experimental)');
      expect(strings.settingsDevLogLabel, 'Keep a log');
      expect(strings.settingsDevLogShare, 'Send log');
      expect(
        strings.enteredCrosswalkMessage,
        'Entering crosswalk.',
      );
      expect(
        strings.crossedCrosswalkMessage,
        'You have crossed the crosswalk.',
      );
    });

    // T40: the disclaimer copy must match the user-approved original
    // verbatim (docs/Tasks.md T40 acceptance criterion (2)) — regression
    // guard against accidental edits to app_strings.dart.
    test(
        'Korean onboarding disclaimer matches the user-approved copy '
        'verbatim', () {
      final strings = AppStrings.of(AppLanguage.ko);
      expect(
        strings.onboardingDisclaimerBody,
        '이 앱은 횡단보도 이탈을 감지해 음성·진동으로 알려주는 보조 도구입니다. '
        '흰지팡이·안내견·동행인의 판단을 대신하지 않으며, '
        '최종 판단과 주의는 항상 보행자 본인에게 있습니다.',
      );
    });

    test('English onboarding disclaimer is a non-empty translation', () {
      final strings = AppStrings.of(AppLanguage.en);
      expect(strings.onboardingDisclaimerBody, isNotEmpty);
      expect(strings.onboardingDisclaimerBody, contains('white cane'));
    });
  });
}
