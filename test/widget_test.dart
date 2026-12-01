import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_desk/api/desk_api.dart';
import 'package:smart_desk/api/http_desk_api.dart';
import 'package:smart_desk/api/models.dart';

// Fixtures from docs/README.md §7.5.
const dark =
    '{"height":72.8,"display":"","displayOn":false,"moving":false,"keypadKey":"none","error":"","goto":"","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 18:56:28","next":"","uptime":12,"rssi":-37,"heap":220652}';
const moving =
    '{"height":95.3,"display":"95.3","displayOn":true,"moving":true,"keypadKey":"none","error":"","goto":"moving to 110.0","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":true,"time":"2026-12-01 10:00:04","next":"Mon 10:45 -> p1","uptime":3605,"rssi":-41,"heap":219884}';
const reached =
    '{"height":110.0,"display":"110","displayOn":true,"moving":false,"keypadKey":"none","error":"","goto":"reached 110.0","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":true,"time":"2026-12-01 10:00:31","next":"Mon 10:45 -> p1","uptime":3632,"rssi":-40,"heap":220104}';
const hot =
    '{"height":72.8,"display":"Hot","displayOn":true,"moving":false,"keypadKey":"none","error":"Hot","goto":"aborted: desk shows \'Hot\'","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 18:54:54","next":"","uptime":40,"rssi":-41,"heap":220512}';
const schedule =
    '{"enabled":true,"entries":[{"en":1,"t":"10:00","days":31,"key":"p2"},{"en":0,"t":"10:45","days":31,"key":"p1"}]}';

DeskState parse(String s) => DeskState.fromJson(jsonDecode(s) as Map<String, dynamic>);

void main() {
  group('DeskState', () {
    test('dark display', () {
      final s = parse(dark);
      expect(s.height, 72.8);
      expect(s.displayOn, isFalse);
      expect(s.busy, isFalse);
      expect(s.canMove, isTrue);
    });
    test('moving', () {
      final s = parse(moving);
      expect(s.busy, isTrue);
      expect(s.gotoRunning, isTrue);
    });
    test('reached', () {
      final s = parse(reached);
      expect(s.height, 110);
      expect(s.busy, isFalse);
      expect(s.gotoFailed, isFalse);
    });
    test('hot', () {
      final s = parse(hot);
      expect(s.isHot, isTrue);
      expect(s.canMove, isFalse);
      expect(s.gotoFailed, isTrue);
    });
    test('null height', () {
      final s = DeskState.fromJson({...jsonDecode(dark) as Map<String, dynamic>, 'height': null});
      expect(s.height, isNull);
    });
  });

  group('Schedule', () {
    test('parse and encode', () {
      final s = DeskSchedule.fromJson(jsonDecode(schedule) as Map<String, dynamic>);
      expect(s.enabled, isTrue);
      expect(s.entries, hasLength(2));
      expect(s.entries[1].enabled, isFalse);
      expect(s.entries[0].key, DeskKey.p2);
      expect(DeskSchedule.encodeEntries(s.entries), '1,10:00,31,p2;0,10:45,31,p1');
    });
    test('weekdays', () {
      expect(Weekdays.describe(31), 'Weekdays');
      expect(Weekdays.describe(1 | 4), 'Mon, Wed');
      expect(Weekdays.toggle(31, 5), 63);
    });
  });

  group('Limits (API addendum)', () {
    // New fixture from the firmware addendum: top limit learned, bottom unknown.
    const topLimit =
        '{"height":115.0,"display":"115","displayOn":true,"moving":false,"keypadKey":"none","error":"","goto":"stopped at top limit 115.0","minHeight":null,"maxHeight":115.0,"bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 20:57:40","next":"","uptime":95,"rssi":-40,"heap":220020}';

    test('parses limits, null falls back to 50-130', () {
      final s = parse(topLimit);
      expect(s.minHeight, isNull);
      expect(s.maxHeight, 115.0);
      expect(s.range.min, 50);
      expect(s.range.max, 115);
      expect(s.range.maxKnown, isTrue);
      expect(s.range.minKnown, isFalse);
      expect(s.busy, isFalse);
      expect(s.gotoFailed, isTrue); // final, but not "reached"
    });

    test('old fixtures without the fields still parse', () {
      expect(parse(dark).range, HeightRange.fallback);
    });

    test('range contains / snap', () {
      const r = HeightRange(70, 115, minKnown: true, maxKnown: true);
      expect(r.contains(118), isFalse);
      expect(r.contains(70), isTrue);
      expect(r.snap(118), 115);
      expect(r.snap(64), 70);
      expect(r.snap(104.6), 105); // whole cm from 100 up
      expect(r.snap(95.34), 95.3);
      expect(const HeightRange(70, 114.6).snap(114.6), 114); // never rounds past the limit
    });

    test('goto result texts branch on prefix', () {
      expect(describeGotoResult('stopped at top limit 115.0'), contains('top limit (115 cm)'));
      expect(describeGotoResult('stopped at bottom limit 70.0'), contains('bottom limit (70.0 cm)'));
      expect(describeGotoResult('aborted: desk not moving at 72.8'), contains('did not move'));
      expect(describeGotoResult('stopped (keypad) at 88.1'), contains('keypad'));
      expect(describeGotoResult('stopped at 88.1'), 'Stopped at 88.1 cm');
    });
  });

  group('Heights', () {
    test('rounding', () {
      expect(roundTargetHeight(95.34), 95.3);
      expect(roundTargetHeight(110.4), 110);
      expect(formatHeight(110.9), '110');
      expect(formatHeight(72), '72.0');
    });
  });

  group('HttpDeskApi', () {
    test('sends X-Desk on POST and maps errors', () async {
      final seen = <http.Request>[];
      final api = HttpDeskApi('10.0.2.2:8080', client: MockClient((req) async {
        seen.add(req);
        if (req.url.path == '/api/goto') {
          return http.Response('{"ok":false,"error":"desk shows \'Hot\' - overheat protection, wait about 20 min"}', 409);
        }
        if (req.url.path == '/api/press') return http.Response('{"ok":false,"error":"height must be 50-130"}', 400);
        return http.Response(moving, 200);
      }));
      expect((await api.getState()).height, 95.3);
      await expectLater(api.goTo(110), throwsA(isA<DeskConflict>()));
      await expectLater(api.press(DeskKey.p1), throwsA(isA<DeskBadRequest>()));
      final goto = seen.firstWhere((r) => r.url.path == '/api/goto');
      expect(goto.headers['X-Desk'], '1');
      expect(goto.bodyFields['height'], '110.0');
      expect(goto.url.toString(), 'http://10.0.2.2:8080/api/goto');
    });

    test('retries GET but never press', () async {
      var calls = <String, int>{};
      final api = HttpDeskApi('x', client: MockClient((req) async {
        calls[req.url.path] = (calls[req.url.path] ?? 0) + 1;
        throw http.ClientException('down');
      }));
      await expectLater(api.getState(), throwsA(isA<DeskOffline>()));
      await expectLater(api.press(DeskKey.up), throwsA(isA<DeskOffline>()));
      expect(calls['/api/state'], 3);
      expect(calls['/api/press'], 1);
    });

    test('setLimits sends only the given fields and parses the reply', () async {
      final bodies = <Map<String, String>>[];
      final api = HttpDeskApi('x', client: MockClient((req) async {
        bodies.add(req.bodyFields);
        expect(req.headers['X-Desk'], '1');
        return http.Response('{"ok":true,"minHeight":70.0,"maxHeight":null}', 200);
      }));
      final r = await api.setLimits(min: 70, forgetMax: true);
      expect(r.minHeight, 70.0);
      expect(r.maxHeight, isNull);
      await api.setLimits(reset: true);
      await api.setLimits(max: 114.6);
      expect(bodies, [
        {'min': '70.0', 'max': '-'},
        {'reset': '1'},
        {'max': '115.0'},
      ]);
    });

    test('plain-text 405 becomes a protocol error', () async {
      final api = HttpDeskApi('x', client: MockClient((req) async => http.Response('Method Not Allowed', 405)));
      await expectLater(api.cancel(), throwsA(isA<DeskProtocolError>()));
    });
  });
}
