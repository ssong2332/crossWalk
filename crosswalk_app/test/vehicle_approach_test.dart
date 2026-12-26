// T232: 다가오는 차량 판정(추적·다가옴·쿨다운·시계 방향)과 차량 파악 모드 순수 로직 테스트.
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
    test('1초 안에 높이 1.2배 이상 커지면 알림(높이 ≥ 8%)', () {
      final v = VehicleApproach();
      expect(v.update([box(0.5, 0.10)], at(0), gate: true, hfovDeg: fov), isNull);
      final a = v.update([box(0.5, 0.125)], at(500), gate: true, hfovDeg: fov);
      expect(a, isNotNull);
      expect(a!.kind, VehicleKind.car);
      expect(a.clock, 12);
      expect(a.areaRatio, closeTo(1.5625, 1e-6));
      expect(a.heightRatio, closeTo(0.125, 1e-9));
    });

    test('높이 1.15배(종전 기준으로는 알림)는 알리지 않음 (T254)', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.20)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.23)], at(500), gate: true, hfovDeg: fov), isNull);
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
      expect(v.update([box(0.5, 0.125)], at(1100), gate: true, hfovDeg: fov),
          isNull);
    });

    test('정지(크기 그대로)는 알리지 않음', () {
      final v = VehicleApproach();
      for (var i = 0; i < 6; i++) {
        expect(v.update([box(0.5, 0.2)], at(i * 300), gate: true, hfovDeg: fov),
            isNull);
      }
    });

    test('크기 그대로인 큰 차(높이 ≥ 35%, 정지·주차)는 10초 동안 알림 0회', () {
      final v = VehicleApproach();
      var n = 0;
      for (var ms = 0; ms <= 10000; ms += 300) {
        if (v.update([box(0.5, 0.40)], at(ms), gate: true, hfovDeg: fov) !=
            null) {
          n++;
        }
      }
      expect(n, 0);
    });

    test('가까움(높이 ≥ 35%): 1.10배 이상 커질 때만 알림, 작아지면 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.38)], at(300), gate: true, hfovDeg: fov),
          isNull);
      // 0.42² / 0.38²(창 안 최소) = 1.22 — 커짐 규칙(높이 1.2배)엔 못 미치고 가까움 규칙으로.
      final a = v.update([box(0.5, 0.42)], at(600), gate: true, hfovDeg: fov);
      expect(a, isNotNull);
      expect(a!.areaRatio, closeTo(0.42 * 0.42 / (0.38 * 0.38), 1e-6));
    });

    test('가까움: 1.10배 미만으로 조금 커진 큰 차는 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40)], at(0), gate: true, hfovDeg: fov);
      // 0.41² / 0.40² = 1.05
      expect(v.update([box(0.5, 0.41)], at(300), gate: true, hfovDeg: fov),
          isNull);
    });

    test('처음 본 상자는 비교 대상이 없어 알리지 않음', () {
      final v = VehicleApproach();
      expect(v.update([box(0.5, 0.6)], at(0), gate: true, hfovDeg: fov), isNull);
    });

    test('1.2초 넘게 안 보이면 트랙을 지운다(다시 보이면 새 트랙)', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.50)], at(1500), gate: true, hfovDeg: fov),
          isNull);
    });

    test('IoU 0.2 미만이면 다른 차로 본다', () {
      final v = VehicleApproach();
      v.update([box(0.2, 0.40, w: 0.2)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.7, 0.50, w: 0.2)], at(300), gate: true, hfovDeg: fov),
          isNull);
    });

    test('쓰지 않는 클래스(사람 0)는 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40, cls: 0)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.50, cls: 0)], at(300), gate: true, hfovDeg: fov),
          isNull);
    });

    test('차와 자전거가 함께 다가오면 차 먼저', () {
      final v = VehicleApproach();
      List<VehicleBox> frame(double bikeH, double carH) => [
            box(0.2, bikeH, w: 0.15, cls: 1),
            box(0.8, carH, w: 0.15),
          ];
      v.update(frame(0.40, 0.35), at(0), gate: true, hfovDeg: fov);
      final a = v.update(frame(0.45, 0.40), at(300), gate: true, hfovDeg: fov);
      expect(a!.kind, VehicleKind.car);
      final b = v.update(frame(0.50, 0.45), at(600), gate: true, hfovDeg: fov);
      expect(b!.kind, VehicleKind.bicycle);
    });

    test('게이트가 닫혀 있어도 추적은 이어져, 열리면 바로 판정', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.10)], at(0), gate: false, hfovDeg: fov);
      expect(v.update([box(0.5, 0.13)], at(500), gate: false, hfovDeg: fov),
          isNull);
      final v2 = VehicleApproach();
      v2.update([box(0.5, 0.10)], at(0), gate: false, hfovDeg: fov);
      expect(v2.update([box(0.5, 0.13)], at(500), gate: true, hfovDeg: fov),
          isNotNull);
    });
  });

  group('쿨다운', () {
    test('같은 차(같은 쪽)는 4초에 한 번', () {
      final v = VehicleApproach();
      final times = <int>[];
      var h = 0.36;
      for (var ms = 0; ms <= 5000; ms += 500) {
        if (v.update([box(0.5, h)], at(ms), gate: true, hfovDeg: fov) != null) {
          times.add(ms);
        }
        h *= 1.06; // 500ms마다 넓이 1.12배
      }
      expect(times, [500, 4500]);
    });

    test('같은 차가 12시→1시로 옮겨도 4초 안에 다시 알리지 않음(트랙 기준)', () {
      final v = VehicleApproach();
      final frames = [
        (0, 0.50, 0.36),
        (500, 0.55, 0.40),
        (1000, 0.65, 0.45),
        (1500, 0.75, 0.50), // atan(0.5·tan32.5°) = 17.7° → 1시
        (2000, 0.80, 0.55),
      ];
      final alerts = <VehicleAlert>[];
      for (final (ms, cx, h) in frames) {
        final a = v.update([box(cx, h)], at(ms), gate: true, hfovDeg: fov);
        if (a != null) alerts.add(a);
      }
      expect(alerts.map((a) => a.clock).toList(), [12]);
      expect(VehicleApproach.clockFor(0.75, fov), 1);
    });

    test('다른 차라도 같은 종류·같은 쪽이면 4초 쿨다운 유지', () {
      final v = VehicleApproach();
      final a = box(0.35, 0.36, w: 0.1);
      v.update([a], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.35, 0.40, w: 0.1)], at(500), gate: true, hfovDeg: fov),
          isNotNull);
      // 다른 트랙(가운데 오른쪽, 여전히 12시)이 1초 뒤 다가와도 car/front는 쿨다운 중.
      v.update([box(0.35, 0.44, w: 0.1), box(0.62, 0.36, w: 0.1)], at(800),
          gate: true, hfovDeg: fov);
      expect(
          v.update([box(0.35, 0.48, w: 0.1), box(0.62, 0.40, w: 0.1)], at(1200),
              gate: true, hfovDeg: fov),
          isNull);
    });

    test('다른 쪽 다른 차는 막지 않음', () {
      final v = VehicleApproach();
      List<VehicleBox> frame(double lh, double rh) =>
          [box(0.1, lh, w: 0.15), box(0.9, rh, w: 0.15)];
      v.update(frame(0.36, 0.40), at(0), gate: true, hfovDeg: fov);
      final a = v.update(frame(0.40, 0.45), at(300), gate: true, hfovDeg: fov);
      final b = v.update(frame(0.44, 0.50), at(600), gate: true, hfovDeg: fov);
      expect({a!.side, b!.side}, {'left', 'right'});
      expect(v.update(frame(0.48, 0.55), at(900), gate: true, hfovDeg: fov),
          isNull);
    });
  });

  group('T234 12/13 실기기 오경보', () {
    test('옆으로 들어오는 차(가로만 늘어남, 넓이 3배)는 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.12, w: 0.1)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.5, 0.12, w: 0.3)], at(500), gate: true, hfovDeg: fov),
          isNull);
    });

    test('화면 좌우 끝에 걸친(잘린) 상자는 높이가 커져도 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.08, 0.10, w: 0.16)], at(0), gate: true, hfovDeg: fov);
      expect(v.update([box(0.08, 0.13, w: 0.16)], at(500), gate: true, hfovDeg: fov),
          isNull);
    });

    test('걷는 중: 내가 다가가는 정도(높이 1.3배)는 알리지 않고, 1.5배 이상만', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.10)], at(0), gate: true, hfovDeg: fov, walking: true);
      expect(
          v.update([box(0.5, 0.13)], at(500), gate: true, hfovDeg: fov, walking: true),
          isNull);
      final a = v.update([box(0.5, 0.16)], at(900),
          gate: true, hfovDeg: fov, walking: true);
      expect(a, isNotNull);
      expect(a!.heightGrow, closeTo(1.6, 1e-9));
    });

    test('걷는 중 가까운 큰 차(높이 ≥ 35%)도 1.5배 미만이면 알리지 않음', () {
      final v = VehicleApproach();
      v.update([box(0.5, 0.40)], at(0), gate: true, hfovDeg: fov, walking: true);
      expect(
          v.update([box(0.5, 0.50)], at(500), gate: true, hfovDeg: fov, walking: true),
          isNull);
    });

    test('걷는 중이면 횡단보도를 벗어나고 3초 뒤 끔(서 있으면 10초 유지)', () {
      final m = VehicleMode();
      m.update('front', at(0));
      expect(m.update('none', at(2999), walking: true), isNull);
      expect(m.update('none', at(3000), walking: true),
          {'on': false, 'why': 'timeout', 'st': 'none'});
      final m2 = VehicleMode();
      m2.update('front', at(0));
      expect(m2.update('none', at(3000)), isNull);
      expect(m2.active, isTrue);
    });
  });

  group('T247 다른 차로 이어짐', () {
    test('폰을 돌려 옆 차 상자가 큰 차 상자로 이어져도 알리지 않음(12/24 12:59:01)', () {
      final v = VehicleApproach();
      const small = VehicleBox(2, 0.9, 0.50, 0.19, 0.81, 0.242);
      const big = VehicleBox(7, 0.9, 0.53, 0.20, 0.91, 0.291);
      expect(boxIoU(small, big), greaterThan(VehicleApproach.matchIoU));
      v.update([small], at(0), gate: true, hfovDeg: fov, walking: true);
      expect(v.update([big], at(300), gate: true, hfovDeg: fov, walking: true),
          isNull);
      // 큰 차가 그대로 서 있으면 뒤에도 조용하다.
      expect(v.update([big], at(600), gate: true, hfovDeg: fov, walking: true),
          isNull);
    });

    test('조금씩 커지는 진짜 차는 걷는 중에도 알림(12/24 12:59:16 비율)', () {
      final v = VehicleApproach();
      VehicleAlert? a;
      for (final (ms, h) in [(0, 0.070), (300, 0.080), (600, 0.093), (900, 0.108)]) {
        a = v.update([box(0.5, h)], at(ms), gate: true, hfovDeg: fov, walking: true);
      }
      expect(a, isNotNull);
    });

    test('오토바이는 한 번에 1.5배 넘게 커져도 알림(12/14 17:07:43 스쿠터)', () {
      final v = VehicleApproach();
      v.update([box(0.62, 0.103, cls: 3)], at(0),
          gate: true, hfovDeg: fov, walking: true);
      final a = v.update([box(0.67, 0.166, cls: 3)], at(300),
          gate: true, hfovDeg: fov, walking: true);
      expect(a!.kind, VehicleKind.motorcycle);
    });
  });

  group('차량 파악 모드', () {
    /// 처리 프레임마다 모드를 갱신하고, 켜져 있을 때만 검출기를 부른다(camera_screen과 같은 순서).
    int detectorCalls(VehicleMode m, List<(int, String)> frames) {
      var calls = 0;
      for (final (ms, st) in frames) {
        m.update(st, at(ms));
        if (m.active) calls++;
      }
      return calls;
    }

    test('걷는 중(상태 none)이면 검출기 호출 0회', () {
      final m = VehicleMode();
      final frames = [for (var ms = 0; ms < 60000; ms += 100) (ms, 'none')];
      expect(detectorCalls(m, frames), 0);
      expect(m.active, isFalse);
    });

    test('approach가 되면 켜지고 검출기를 부른다', () {
      final m = VehicleMode();
      expect(m.update('none', at(0)), isNull);
      expect(m.update('approach', at(100)), {'on': true, 'why': 'approach'});
      expect(m.active, isTrue);
      expect(detectorCalls(m, [(200, 'approach'), (300, 'front')]), 2);
    });

    test('벗어나고 10초 뒤 꺼짐(그 전 none 흔들림에는 유지)', () {
      final m = VehicleMode();
      m.update('approach', at(0));
      m.update('none', at(3000));
      m.update('front', at(5000)); // 마지막 횡단보도 상태
      m.update('none', at(14000));
      expect(m.active, isTrue);
      expect(m.update('crossed', at(14999)), isNull);
      expect(m.update('none', at(15000)),
          {'on': false, 'why': 'timeout', 'st': 'none'});
      expect(m.active, isFalse);
      expect(m.update('none', at(16000)), isNull);
    });

    test('hold도 켬, 끈 뒤 다시 켬', () {
      final m = VehicleMode();
      expect(m.update('hold', at(0))?['on'], isTrue);
      m.update('none', at(10000));
      expect(m.active, isFalse);
      expect(m.update('left', at(11000)), {'on': true, 'why': 'left'});
    });

    test('바로 끄기(설정 끔): 켜져 있었을 때만 기록', () {
      final m = VehicleMode();
      expect(m.off('setting'), isNull);
      m.update('front', at(0));
      expect(m.off('setting'), {'on': false, 'why': 'setting'});
      expect(m.active, isFalse);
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
          '차량 2시 접근');
      expect(vehicleMessage(VehicleKind.car, 2, AppLanguage.en),
          "Car approaching, 2 o'clock");
      expect(vehicleMessage(VehicleKind.motorcycle, 11, AppLanguage.ko),
          '오토바이 11시 접근');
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
