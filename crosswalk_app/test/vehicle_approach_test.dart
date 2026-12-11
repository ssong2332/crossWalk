// T232: 다가오는 차량 판정(추적·다가옴·게이트·쿨다운·시계 방향) 순수 로직 테스트.
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/localization/app_strings.dart';
import 'package:crosswalk_app/services/vehicle_approach.dart';

/// 중심 (cx, cy), 높이 h, 가로 w인 상자(화면 0~1). 기본 car(2).
VehicleBox box(double cx, double h, {double? w, double cy = 0.6, int cls = 2}) {
  final bw = w ?? h;
  return VehicleBox(cls, 0.9, cx - bw / 2, cy - h / 2, cx + bw / 2, cy + h / 2);
}

final t0 = DateTime(2026, 12, 11, 12, 17, 27);
DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

void main() {
  const fov = VehicleApproach.hfovNormal;

  group('다가옴 판정', () {
    test('1초 안에 넓이 1.25배 이상 커지면 알림(높이 ≥ 8%)', () {
      final v = VehicleApproach();
      expect(v.update([box(0.5, 0.10)], at(0), gate: true, hfovDeg: fov), isNull);
      final a = v.update([box(0.5, 0.115)], at(500), gate: true, hfovDeg: fov);
      expect(a, isNotNull);
      expect(a!.kind, VehicleKind.car);
      expect(a.clock, 12);
      expect(a.areaRatio, closeTo(1.3225, 1e-6));
      expect(a.heightRatio, closeTo(0.115, 1e-9));
    });

    test('커졌어도 높이가 8% 미만이면(먼 차 흔들림) 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.05)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.07)], at(500), gate: true, hfovDeg: fov),
          isNull);
    });

    test('1초보다 오래 걸려 커진 것은 커짐으로 세지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.10)], at(0), gate: true, hfovDeg: fov);
      v.update([box(0.5, 0.105)], at(900), gate: true, hfovDeg: fov);
      // 0ms 표본은 1초 창 밖 — 900ms 대비 1.25배 미만.
      expect(v.update([box(0.5, 0.115)], at(1100), gate: true, hfovDeg: fov),
          isNull);
    });

    test('정지(크기 그대로)는 알리지 않음', () {
      final v = VehicleApproach();
      for (var i = 0; i < 6; i++) {
        expect(v.update([box(0.5, 0.2)], at(i * 300), gate: true, hfovDeg: fov),
            isNull);
      }
    });

    test('가까움(높이 ≥ 35%): 작아지지 않으면 알림, 작아지면 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.38)], at(300), gate: true, hfovDeg: fov),
          isNull);
      final a = v.update([box(0.5, 0.38)], at(600), gate: true, hfovDeg: fov);
      expect(a, isNotNull);
      expect(a!.areaRatio, isNull);
    });

    test('처음 본 상자는 비교 대상이 없어 알리지 않음', () {
      final v = VehicleApproach();
      expect(v.update([box(0.5, 0.6)], at(0), gate: true, hfovDeg: fov), isNull);
    });

    test('1.2초 넘게 안 보이면 트랙을 지운다(다시 보이면 새 트랙)', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.40)], at(1500), gate: true, hfovDeg: fov),
          isNull);
    });

    test('IoU 0.2 미만이면 다른 차로 본다', () {
      final v = VehicleApproach();
      v.update([box(0.2, 0.40, w: 0.2)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.7, 0.40, w: 0.2)], at(300), gate: true, hfovDeg: fov),
          isNull);
    });

    test('쓰지 않는 클래스(사람 0)는 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40, cls: 0)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.40, cls: 0)], at(300), gate: true, hfovDeg: fov),
          isNull);
    });

    test('차와 자전거가 함께 다가오면 차 먼저', () {
      final v = VehicleApproach();
      final bike0 = box(0.2, 0.50, w: 0.15, cls: 1);
      final car0 = box(0.8, 0.40, w: 0.15);
      v.update([bike0, car0], at(0), gate: true, hfovDeg: fov);
      final a = v.update([bike0, car0], at(300), gate: true, hfovDeg: fov);
      expect(a!.kind, VehicleKind.car);
      final b = v.update([bike0, car0], at(600), gate: true, hfovDeg: fov);
      expect(b!.kind, VehicleKind.bicycle);
    });
  });

  group('게이트', () {
    test('걷는 중(none·서 있지 않음)에는 커져도 알리지 않음(주차 차)', () {
      expect(VehicleApproach.gateOpen('none', false), isFalse);
      expect(VehicleApproach.gateOpen('crossed', false), isFalse);
      expect(VehicleApproach.gateOpen('unjudged', false), isFalse);
      final v = VehicleApproach();
      final gate = VehicleApproach.gateOpen('none', false);
      v.update([box(0.5, 0.10)], at(0), gate: gate, hfovDeg: fov);
      expect(v.update([box(0.5, 0.13)], at(500), gate: gate, hfovDeg: fov),
          isNull);
    });

    test('횡단보도 앞·위·hold이거나 서 있으면 열림', () {
      for (final s in ['approach', 'front', 'left', 'right', 'hold']) {
        expect(VehicleApproach.gateOpen(s, false), isTrue, reason: s);
      }
      expect(VehicleApproach.gateOpen('none', true), isTrue);
    });

    test('게이트가 닫혀 있어도 추적은 이어져, 열리면 바로 판정', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.10)], at(0), gate: false, hfovDeg: fov);
      expect(v.update([box(0.5, 0.13)], at(500), gate: true, hfovDeg: fov),
          isNotNull);
    });
  });

  group('쿨다운', () {
    test('같은 종류·같은 쪽은 4초에 한 번', () {
      final v = VehicleApproach();
      final times = <int>[];
      for (var ms = 0; ms <= 5000; ms += 500) {
        if (v.update([box(0.5, 0.40)], at(ms), gate: true, hfovDeg: fov) !=
            null) {
          times.add(ms);
        }
      }
      expect(times, [500, 4500]);
    });

    test('다른 쪽이면 막지 않음', () {
      final v = VehicleApproach();
      final left = box(0.1, 0.40, w: 0.15);
      final right = box(0.9, 0.45, w: 0.15);
      v.update([left, right], at(0), gate: true, hfovDeg: fov);
      final a = v.update([left, right], at(300), gate: true, hfovDeg: fov);
      final b = v.update([left, right], at(600), gate: true, hfovDeg: fov);
      expect({a!.side, b!.side}, {'left', 'right'});
      expect(v.update([left, right], at(900), gate: true, hfovDeg: fov), isNull);
    });
  });

  group('시계 방향', () {
    test('가운데 12시, 1배(65°) 끝 = 11·1시, 초광각(100°) 끝 = 10·2시', () {
      expect(VehicleApproach.clockFor(0.5, 65), 12);
      expect(VehicleApproach.clockFor(1.0, 65), 1);
      expect(VehicleApproach.clockFor(0.0, 65), 11);
      expect(VehicleApproach.clockFor(1.0, 100), 2);
      expect(VehicleApproach.clockFor(0.0, 100), 10);
    });

    test('쪽: 12시 front, 왼쪽 left, 오른쪽 right', () {
      expect(VehicleApproach.sideOf(12), 'front');
      expect(VehicleApproach.sideOf(11), 'left');
      expect(VehicleApproach.sideOf(1), 'right');
    });

    test('문구 한/영', () {
      expect(vehicleMessage(VehicleKind.car, 2, AppLanguage.ko),
          '차가 다가옵니다, 2시 방향');
      expect(vehicleMessage(VehicleKind.car, 2, AppLanguage.en),
          "Car approaching, 2 o'clock");
      expect(vehicleMessage(VehicleKind.motorcycle, 11, AppLanguage.ko),
          '오토바이가 다가옵니다, 11시 방향');
      expect(vehicleMessage(VehicleKind.bicycle, 12, AppLanguage.en),
          "Bicycle approaching, 12 o'clock");
    });
  });

  test('COCO 클래스 → 종류', () {
    expect([1, 2, 3, 5, 7, 0, 9].map(vehicleKindOf).toList(), [
      VehicleKind.bicycle,
      VehicleKind.car,
      VehicleKind.motorcycle,
      VehicleKind.car,
      VehicleKind.car,
      null,
      null,
    ]);
  });

  test('veh 요약은 1초에 한 번', () {
    final s = VehicleSummary();
    expect(s.add([box(0.5, 0.2), box(0.2, 0.1)], 90, 70, 15, at(0)), isNull);
    expect(s.add([box(0.5, 0.3, cls: 1)], 120, 80, 20, at(500)), isNull);
    final m = s.add(const [], 100, 50, 10, at(1000));
    expect(m, {
      'n': 3,
      'car': 2,
      'moto': 0,
      'bike': 1,
      'h': 0.3,
      'ms': 120,
      'inf': 80,
      'pre': 20,
      'ui': 50, // 100 − 50 (실행마다 전체 − 모델 중 최대)
    });
    expect(s.add(const [], 100, 60, 10, at(1100)), isNull);
  });
}
