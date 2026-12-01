import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:multicast_dns/multicast_dns.dart';

import 'http_desk_api.dart';

/// Finds the desk on the network (README §2):
/// last working address → `desk.local` → last known IP → mDNS `_http._tcp` instance `desk` → manual entry.
class DeskDiscovery {
  static const _multicast = MethodChannel('smart_desk/multicast');

  /// Last known DHCP address of the real desk (README §2). Only a fallback: it can change,
  /// so desk.local and mDNS are tried too, and the address can be entered in Settings.
  static const knownDeskIp = '192.168.100.189';

  /// Mock server via `adb reverse tcp:8080 tcp:8080` (fast; the mock sets this up itself).
  static const reverseMock = '127.0.0.1:8080';

  /// Mock server through the emulator's NAT (works without adb reverse, but adds ~500 ms per request).
  static const emulatorMock = '10.0.2.2:8080';

  /// The best reachable mock address, or null.
  static Future<String?> findMock() async {
    for (final c in [reverseMock, emulatorMock]) {
      final url = HttpDeskApi.normalizeBaseUrl(c);
      if (await probe(url, timeout: const Duration(seconds: 2))) return url;
    }
    return null;
  }

  /// Returns a reachable base URL, or null.
  static Future<String?> find({String? lastKnown}) async {
    final candidates = <String>[
      // prefer the fast adb-reverse tunnel over the slow emulator NAT
      if (kDebugMode && lastKnown == HttpDeskApi.normalizeBaseUrl(emulatorMock)) reverseMock,
      ?lastKnown,
      'desk.local',
      knownDeskIp,
      if (kDebugMode) reverseMock,
      if (kDebugMode) emulatorMock,
    ];
    for (final c in candidates.toSet()) {
      final url = HttpDeskApi.normalizeBaseUrl(c);
      if (await probe(url)) return url;
    }
    final viaMdns = await browseMdns();
    if (viaMdns != null && await probe(viaMdns)) return viaMdns;
    return null;
  }

  /// One quick `GET /api/state` without retries.
  /// 3 s like every request (README §3): resolving desk.local alone can take ~2.5 s.
  static Future<bool> probe(String baseUrl, {Duration timeout = const Duration(seconds: 3)}) async {
    final api = HttpDeskApi(baseUrl, timeout: timeout, attempts: 1);
    try {
      await api.getState();
      return true;
    } catch (_) {
      return false;
    } finally {
      api.close();
    }
  }

  /// Browses `_http._tcp` and returns `http://<ip>:<port>` of the instance named `desk`.
  static Future<String?> browseMdns({Duration timeout = const Duration(seconds: 4)}) async {
    if (kIsWeb) return null;
    await _setMulticastLock(true);
    final client = MDnsClient(
      rawDatagramSocketFactory: (dynamic host, int port, {bool? reuseAddress, bool? reusePort, int? ttl}) =>
          RawDatagramSocket.bind(host, port, reuseAddress: true, reusePort: false, ttl: ttl ?? 255),
    );
    try {
      await client.start();
      await for (final ptr in client
          .lookup<PtrResourceRecord>(ResourceRecordQuery.serverPointer('_http._tcp.local'), timeout: timeout)) {
        if (!ptr.domainName.toLowerCase().startsWith('desk.')) continue;
        await for (final srv in client
            .lookup<SrvResourceRecord>(ResourceRecordQuery.service(ptr.domainName), timeout: timeout)) {
          await for (final ip in client
              .lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target), timeout: timeout)) {
            return 'http://${ip.address.address}:${srv.port}';
          }
        }
      }
    } catch (e) {
      debugPrint('mDNS browse failed: $e');
    } finally {
      client.stop();
      await _setMulticastLock(false);
    }
    return null;
  }

  static Future<void> _setMulticastLock(bool on) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _multicast.invokeMethod(on ? 'acquire' : 'release');
    } on PlatformException catch (e) {
      debugPrint('multicast lock: $e');
    } on MissingPluginException {
      // not available (tests)
    }
  }
}
