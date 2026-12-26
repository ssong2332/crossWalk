// T256: 바닥 신호등 색 — Python 규칙과 같은지(합성 격자), 시간·상태 규칙, 픽셀을 읽는 때.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crosswalk_app/services/dev_capture.dart';
import 'package:crosswalk_app/services/floor_signal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

const _h = FloorGrid.rows, _w = FloorGrid.cols;

/// 합성 격자(fixtures의 설명대로 그린다 — 분석 폴더 fixture.py의 draw와 같은 정수 식).
FloorGrid draw(Map<String, dynamic> s) {
  final g = [for (var i = 0; i < 3; i++) Uint8List(_h * _w)];
  final bg = (s['bg'] as List).cast<int>();
  final n = s['noise'] as int;
  var x = s['seed'] as int;
  for (var i = 0; i < _h * _w; i++) {
    for (var j = 0; j < 3; j++) {
      x = (x * 1103515245 + 12345) & 0x7fffffff;
      g[j][i] = bg[j] + (x >> 16) % (2 * n + 1) - n;
    }
  }
  for (final l in s['lines'] as List) {
    final [ax, at, a, e, k, t, step, y, cb, cr] = l as List;
    final mid = (ax == 0 ? _w : _h) ~/ 2;
    for (var q = a as int; q < (e as int); q++) {
      if (step is List &&
          (q - a) % ((step[0] as int) + (step[1] as int)) >= (step[0] as int)) {
        continue;
      }
      final p = (at as int) + (((k as int) * (q - mid) + 4) >> 3);
      for (var d = 0; d < (t as int); d++) {
        final r = ax == 0 ? p + d : q, c = ax == 0 ? q : p + d;
        if (r < 0 || r >= _h || c < 0 || c >= _w) continue;
        g[0][r * _w + c] = y as int;
        g[1][r * _w + c] = cb as int;
        g[2][r * _w + c] = cr as int;
      }
    }
  }
  return FloorGrid(g[0], g[1], g[2]);
}

void main() {
  final cases = (jsonDecode(
              File('test/fixtures/floor_signal_t256.json').readAsStringSync())
          as List)
      .cast<Map<String, dynamic>>();
  FloorGrid named(String n) => draw(cases.firstWhere((c) => c['name'] == n));
  FloorSignalFrame frame(String c) => judgeFloorSignal(switch (c) {
        'R' => named('빨강 가로'),
        'G' => named('초록 가로'),
        _ => named('빈 화면'),
      });
  final frames = {for (final c in ['R', 'G', '']) c: frame(c)};

  group('한 장 판정', () {
    for (final c in cases) {
      test('Python과 같다: ${c['name']}', () {
        final f = judgeFloorSignal(draw(c));
        expect([
          [...f.red.values, f.mean],
          [...f.green.values, f.mean]
        ], c['feat']);
        expect(f.color, c['color']);
      });
    }

    test('합성 자료에 빨강·초록·모름이 모두 있다', () {
      expect({for (final c in cases) c['color']}, {'R', 'G', ''});
    });

    // PC 시간일 뿐이다(폰은 추정). 목표 10ms.
    test('한 번 판정 시간을 잰다', () {
      final gs = [for (final c in cases) draw(c)];
      for (final g in gs) {
        judgeFloorSignal(g);
      }
      var worst = 0;
      final all = Stopwatch()..start();
      for (final g in gs) {
        final w = Stopwatch()..start();
        judgeFloorSignal(g);
        if (w.elapsedMicroseconds > worst) worst = w.elapsedMicroseconds;
      }
      // ignore: avoid_print
      print('T256 판정 평균 ${all.elapsedMicroseconds ~/ gs.length}us 최대 ${worst}us');
      expect(all.elapsedMilliseconds / gs.length, lessThan(100)); // 바쁜 PC 여유
    });
  });

  group('카메라 버퍼 → 격자', () {
    // 720x480 센서 화면: 왼쪽 위에서 부드럽게 바뀌고 진한 빨강 띠가 있다.
    YuvFrame sensor() {
      const w = 720, h = 480;
      final y = Uint8List(w * h), u = Uint8List(w * h ~/ 2), v = Uint8List(w * h ~/ 2);
      for (var r = 0; r < h; r++) {
        for (var c = 0; c < w; c++) {
          y[r * w + c] = 60 + r ~/ 8 + c ~/ 12;
        }
      }
      for (var r = 0; r < h ~/ 2; r++) {
        for (var c = 0; c < w ~/ 2; c++) {
          final i = r * w + c * 2;
          final red = c >= 220 && c < 240;
          u[i] = red ? 90 : 128 + r ~/ 24;
          v[i] = red ? 240 : 128 - c ~/ 36;
        }
      }
      return YuvFrame(
          width: w, height: h, y: y, u: u, v: v,
          yStride: w, uvStride: w, uvPixelStride: 2);
    }

    FloorGrid? grid(YuvFrame f, {int rotation = 90}) => FloorGrid.fromYuv(
        width: f.width, height: f.height, y: f.y, u: f.u, v: f.v,
        yStride: f.yStride, uvStride: f.uvStride,
        uvPixelStride: f.uvPixelStride, rotation: rotation);

    test('저장 프레임(JPEG)을 읽어 만든 격자와 같다 — 잘린 진한 색도', () {
      final f = sensor();
      final g = grid(f)!;
      final j = img.decodeJpg(encodeYuvJpeg(f, quality: 100))!;
      var worst = 0.0;
      for (var r = 0; r < _h; r++) {
        for (var c = 0; c < _w; c++) {
          final sx = 4 * r + 2;
          if ((sx - 440).abs() < 12 || (sx - 480).abs() < 12) continue; // 띠 경계의 JPEG 번짐
          final p = j.getPixel(sx, 4 * (_w - 1 - c) + 2);
          final cr = 128 + 0.5 * p.r - 0.418688 * p.g - 0.081312 * p.b;
          final cb = 128 - 0.168736 * p.r - 0.331264 * p.g + 0.5 * p.b;
          final y = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
          for (final d in [
            cr - g.cr[r * _w + c],
            cb - g.cb[r * _w + c],
            y - g.y[r * _w + c]
          ]) {
            if (d.abs() > worst) worst = d.abs();
          }
        }
      }
      expect(worst, lessThanOrEqualTo(3));
      // 원본 V 240을 그대로 쓰면 틀린다.
      expect(g.cr[115 * _w + 60], lessThan(230));
    });

    test('방향·크기가 다르거나 버퍼가 짧으면 판정하지 않는다', () {
      final f = sensor();
      expect(grid(f, rotation: 270), isNull);
      expect(
          FloorGrid.fromYuv(
              width: 1280, height: 720, y: f.y, u: f.u, v: f.v,
              yStride: 1280, uvStride: 1280, uvPixelStride: 2, rotation: 90),
          isNull);
      expect(
          FloorGrid.fromYuv(
              width: 720, height: 480, y: f.y, u: Uint8List(10), v: f.v,
              yStride: 720, uvStride: 720, uvPixelStride: 2, rotation: 90),
          isNull);
    });
  });

  group('시간·상태 규칙', () {
    final t0 = DateTime(2026, 12, 27, 12);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    int raw(int ms) => at(ms).millisecondsSinceEpoch;

    /// 'RRRG.'처럼 [step]ms마다 한 장씩 넣고 확정된 것을 모은다. '.'은 빈 장.
    List<(int, String, bool)> feed(FloorSignal s, String cs,
        {int from = 0, int step = 250}) {
      final out = <(int, String, bool)>[];
      for (var i = 0; i < cs.length; i++) {
        final c = cs[i] == '.' ? '' : cs[i];
        final cue = s.add(frames[c]!, raw(from + i * step));
        if (cue != null) out.add((from + i * step, cue.color, cue.changed));
      }
      return out;
    }

    test('0.9초 이상이고 3장 이상이어야 확정, 같은 색은 한 번만', () {
      expect(feed(FloorSignal(), 'RRR'), isEmpty);
      expect(feed(FloorSignal(), 'RRRRRRRR'), [(1000, 'R', false)]);
      expect(feed(FloorSignal(), 'RR', step: 1000), isEmpty);
      expect(feed(FloorSignal(), 'RRR', step: 1000), [(2000, 'R', false)]);
    });

    test('다른 색이 섞이면 처음부터', () {
      expect(feed(FloorSignal(), 'RRRGRRRR'), isEmpty);
      expect(feed(FloorSignal(), 'GGGRGGGG'), isEmpty);
    });

    test('빨강은 빈 장을 이어 주고, 초록은 한 장이라도 비면 처음부터(깜빡임)', () {
      expect(feed(FloorSignal(), 'R.R.R'), [(1000, 'R', false)]);
      expect(feed(FloorSignal(), 'GG..GG..GG..GG..'), isEmpty);
      expect(feed(FloorSignal(), 'G.GGGGG'), [(1500, 'G', false)]);
    });

    test('빨강 뒤 초록만 changed, 초록 뒤 빨강은 아님', () {
      expect(feed(FloorSignal(), 'RRRRRGGGGGRRRRR'),
          [(1000, 'R', false), (2250, 'G', true), (3500, 'R', false)]);
    });

    test('5초 못 보면 잊는다 — 그 뒤의 초록은 바뀐 것이 아니다', () {
      expect(feed(FloorSignal(), 'RRRRR${'.' * 21}GGGGG'),
          [(1000, 'R', false), (7500, 'G', false)]);
    });

    test('말하기 직전: 초록 확정 뒤 확정되지 않은 빨강 한 장이면 더는 맞지 않다', () {
      final s = FloorSignal();
      late FloorSignalCue cue;
      for (var i = 0; i < 5; i++) {
        final c = s.add(frames['G']!, raw(i * 250));
        if (c != null) cue = c;
      }
      expect(s.isCurrent(cue, at(1000)), isTrue);
      expect(s.isCurrent(cue, at(2700)), isFalse); // 새 장이 없으면 오래된 색
      s.add(frames['R']!, raw(1250));
      expect(s.isCurrent(cue, at(1250)), isFalse);
      // 초록이 한 장 다시 보여도 아직 아니다 — 섞였으면 처음부터.
      s.add(frames['G']!, raw(1300));
      expect(s.isCurrent(cue, at(1300)), isFalse);
      // 버렸으면 다시 확정될 때 새로 말한다.
      s.unsaid(cue);
      expect(feed(s, 'GGGGG', from: 1500), [(2250, 'G', false)]);
    });

    var reads = 0;
    FloorGrid read() {
      reads++;
      return named('빨강 가로');
    }

    List<FloorSignalCue> run(FloorSignal s, String state, int from, int to,
            {String? blocked}) =>
        [
          for (var t = from; t < to; t += 100)
            s.update(state, at(t), read, blocked: blocked)
        ].nonNulls.toList();

    test('꺼져 있으면 픽셀을 읽지 않는다', () {
      reads = 0;
      final s = FloorSignal();
      expect(run(s, 'approach', 0, 3000), isEmpty);
      expect(reads, 0);
    });

    test('앞에 횡단보도가 아니면 픽셀을 읽지 않는다', () {
      for (final st in [
        'none', 'nocall', 'front', 'left', 'right', 'hold', 'crossed', 'unjudged'
      ]) {
        reads = 0;
        final s = FloorSignal()..enabled = true;
        expect(run(s, st, 0, 3000), isEmpty);
        expect(reads, 0, reason: st);
      }
    });

    test('none이 된 뒤 5초까지만 본다', () {
      final s = FloorSignal()..enabled = true;
      expect(run(s, 'approach', 0, 2000).single.color, 'R');
      reads = 0;
      run(s, 'none', 2000, 7100);
      expect(reads, greaterThan(20));
      reads = 0;
      run(s, 'none', 7100, 9000);
      expect(reads, 0);
    });

    test('횡단이 시작되면 바로 잊고 침묵 — 이어진 none도 5초 허용이 없다', () {
      for (final st in ['front', 'left', 'right', 'hold', 'crossed', 'nocall']) {
        final logs = <Map<String, Object?>>[];
        final s = FloorSignal(log: (ev, d) => logs.add(d))..enabled = true;
        final cue = run(s, 'approach', 0, 2000).single;
        expect(s.isCurrent(cue, at(1900)), isTrue);
        reads = 0;
        expect(run(s, st, 2000, 2100), isEmpty);
        expect(s.isCurrent(cue, at(2000)), isFalse, reason: st);
        expect(run(s, 'none', 2100, 4000), isEmpty);
        expect(reads, 0, reason: st);
        expect(logs.last, {'act': 'clear', 'c': 'R', 'why': st});
      }
    });

    test('0.6배 등으로 막히면 읽지 않고 까닭을 한 번만 남긴다', () {
      final logs = <String>[];
      final s = FloorSignal(log: (ev, d) => logs.add('$ev $d'))..enabled = true;
      reads = 0;
      expect(run(s, 'approach', 0, 3000, blocked: 'ultrawide'), isEmpty);
      expect(reads, 0);
      expect(logs, ['sig {act: skip, why: ultrawide}']);
    });

    test('원래 판정값은 1초에 한 번', () {
      final raws = <Map<String, Object?>>[];
      final s = FloorSignal(log: (ev, d) {
        if (ev == 'sig.raw') raws.add(d);
      })..enabled = true;
      run(s, 'approach', 0, 5000);
      expect(raws, hasLength(5));
      expect(raws[1]['cnt'], [5, 0, 0]); // 1초에 5장을 봤다
    });
  });
}
