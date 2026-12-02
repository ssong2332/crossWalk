import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crosswalk_app/services/angle_estimator.dart';
import 'package:crosswalk_app/services/event_log.dart';
import 'package:crosswalk_app/sim/event_uplink.dart';
import 'package:crosswalk_app/sim/frame_server.dart';
import 'package:crosswalk_app/sim/http_fixtures.dart';

// T220 시뮬레이터 PR2: 소켓 바이트 → CameraImage, 사건 업링크, HTTP fixture, 시작 거부.

/// 단색 I420 프레임 메시지(와이어 형식 그대로).
Uint8List frameMsg(int w, int h, {int y = 0, int u = 0, int v = 0, int ms = 7}) {
  final body = BytesBuilder();
  final head = ByteData(12)
    ..setInt64(0, ms)
    ..setUint16(8, w)
    ..setUint16(10, h);
  body.add(head.buffer.asUint8List());
  body.add(Uint8List(w * h)..fillRange(0, w * h, y));
  final c = (w ~/ 2) * (h ~/ 2);
  body.add(Uint8List(c)..fillRange(0, c, u));
  body.add(Uint8List(c)..fillRange(0, c, v));
  return encodeSimMessage(kSimKindFrame, body.takeBytes());
}

void main() {
  group('SimFrameParser', () {
    test('한 프레임이 여러 조각으로 와도 이어 붙인다', () {
      final p = SimFrameParser();
      final m = frameMsg(4, 2, y: 9, u: 1, v: 2, ms: 1234);
      expect(p.add(m.sublist(0, 3)), isEmpty);
      expect(p.add(m.sublist(3, 10)), isEmpty);
      final out = p.add(m.sublist(10));
      expect(out, hasLength(1));
      expect([out[0].renderMs, out[0].width, out[0].height], [1234, 4, 2]);
      expect(out[0].i420, hasLength(4 * 2 * 3 ~/ 2));
    });

    test('한 조각에 두 프레임 + 다음 조각 머리, 모르는 종류는 건너뜀', () {
      final p = SimFrameParser();
      final a = frameMsg(2, 2, y: 1), b = frameMsg(2, 2, y: 2);
      final other = encodeSimMessage(9, [1, 2, 3]);
      final c = frameMsg(2, 2, y: 3);
      final out = p.add([...a, ...other, ...b, ...c.sublist(0, 6)]);
      expect(out.map((f) => f.i420[0]), [1, 2]);
      expect(p.add(c.sublist(6)).single.i420[0], 3);
    });

    test('크기가 안 맞거나 홀수면 버리고, 길이 머리가 상한을 넘으면 throw', () {
      final p = SimFrameParser();
      final bad = frameMsg(4, 2);
      final short = encodeSimMessage(kSimKindFrame, bad.sublist(5, bad.length - 1));
      final odd = BytesBuilder()
        ..add((ByteData(12)
              ..setUint16(8, 3)
              ..setUint16(10, 2))
            .buffer
            .asUint8List())
        ..add(Uint8List(9));
      expect(p.add([...short, ...encodeSimMessage(kSimKindFrame, odd.takeBytes())]),
          isEmpty);
      expect(p.dropped, 2);
      final huge = ByteData(5)..setUint32(0, kSimMaxMessage + 1);
      expect(() => p.add(huge.buffer.asUint8List()), throwsFormatException);
    });
  });

  test('toCameraImage: yuv420 평면 3개, Y stride=w, U·V stride=w/2·pixel 1', () {
    final f = SimFrameParser().add(frameMsg(6, 4, y: 10, u: 20, v: 30)).single;
    final img = f.toCameraImage();
    expect(img.format.group, ImageFormatGroup.yuv420);
    expect([img.width, img.height], [6, 4]);
    expect(img.planes, hasLength(3));
    expect([img.planes[0].bytesPerRow, img.planes[0].bytes.length], [6, 24]);
    for (final i in [1, 2]) {
      expect(img.planes[i].bytesPerRow, 3);
      expect(img.planes[i].bytesPerPixel, 1);
      expect(img.planes[i].bytes.length, 6);
    }
    expect(img.planes[0].bytes.toSet(), {10});
    expect(img.planes[1].bytes.toSet(), {20}); // U
    expect(img.planes[2].bytes.toSet(), {30}); // V
  });

  test('U·V 순서: 빨간 단색 프레임이 앱 전처리(각도 모델)에서 빨강으로 읽힌다', () {
    // Y76·U85·V255 ≈ 순수 빨강. U·V가 뒤바뀌면 파랑으로 읽힌다.
    final f = SimFrameParser().add(frameMsg(64, 48, y: 76, u: 85, v: 255)).single;
    final t = AngleEstimator.preprocessFrame(f.toCameraImage(), 90)!;
    final plane = t.length ~/ 3;
    final r = t[0], b = t[2 * plane];
    expect(r, greaterThan(2.0)); // (1.0-0.485)/0.229 ≈ 2.2
    expect(b, lessThan(-1.5)); // (0-0.406)/0.225 ≈ -1.8
  });

  test('소켓 왕복: PC가 보낸 프레임이 frames로, sendEvent가 PC로', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final link = SimFrameServer(port: server.port);
    final pcGot = BytesBuilder();
    final pcConn = Completer<Socket>();
    server.listen((s) {
      s.listen(pcGot.add);
      pcConn.complete(s);
    });
    final first = link.frames.first;
    link.start();
    final pc = await pcConn.future;
    pc.add(frameMsg(4, 2, y: 5));
    await pc.flush();
    final img = await first.timeout(const Duration(seconds: 5));
    expect(img.planes[0].bytes.toSet(), {5});

    link.sendEvent('{"ev":"x"}');
    for (var i = 0; i < 50 && pcGot.length < 15; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final bytes = pcGot.takeBytes();
    expect(ByteData.sublistView(bytes).getUint32(0), 11);
    expect(bytes[4], kSimKindEvent);
    expect(utf8.decode(bytes.sublist(5)), '{"ev":"x"}');

    await link.close();
    await pc.close();
    await server.close();
  });

  test('업링크: 기존 tap을 먼저 부르고, 사건을 JSON 한 줄로 보낸다', () {
    final log = EventLog(enabled: false);
    final seen = <String>[];
    log.tap = (ev, data, at) => seen.add('prev:$ev');
    final sent = <String>[];
    installEventUplink(sent.add, log: log);
    log.log('alert', {'cls': 'left', 'ev': 'dup', 'x': double.nan});
    log.log('say', {'text': '왼쪽'});
    expect(seen, ['prev:alert', 'prev:say']);
    expect(sent, hasLength(2));
    final m = jsonDecode(sent[1]) as Map<String, dynamic>;
    expect([m['ev'], m['text']], ['say', '왼쪽']);
    expect(m.keys, containsAll(['t', 'ms']));
    final a = jsonDecode(sent[0]) as Map<String, dynamic>;
    expect([a['ev'], a['_ev'], a['cls'], a['x']], ['alert', 'dup', 'left', 'NaN']);
  });

  group('HttpFixtures', () {
    test('경로 → 파일 이름, 파일이 있으면 그 JSON, 없으면 throw(망 호출 없음)',
        () async {
      final dir = await Directory.systemTemp.createTemp('sim_fix');
      addTearDown(() => dir.delete(recursive: true));
      final uri = Uri.https('apis.openapi.sk.com', '/tmap/routes/pedestrian',
          {'version': '1'});
      expect(HttpFixtures.fileName(uri), 'tmap_routes_pedestrian.json');
      await File('${dir.path}/tmap_routes_pedestrian.json')
          .writeAsString('{"features":[]}');
      final fx = HttpFixtures(() async => dir);
      expect(await fx.get(uri, const {}), {'features': []});
      await expectLater(
          fx.get(Uri.https('apis.openapi.sk.com', '/tmap/pois'), const {}),
          throwsA(isA<HttpException>().having(
              (e) => e.message, 'msg', contains('tmap_pois.json'))));
      await expectLater(HttpFixtures(() async => null).get(uri, const {}),
          throwsA(isA<HttpException>()));
    });

    test('시작 거부: 실제 키가 있거나 HTTP 덮어쓰기가 없으면', () {
      expect(simStartRefusal(keys: const ['sim', '', 'sim'], httpOverridden: true),
          isNull);
      expect(simStartRefusal(keys: const ['sim', 'abc123'], httpOverridden: true),
          contains('실제 API 키'));
      expect(simStartRefusal(keys: const ['sim'], httpOverridden: false),
          contains('debugHttpGet'));
    });
  });
}
