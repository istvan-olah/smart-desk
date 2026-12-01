import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'desk_api.dart';
import 'models.dart';

/// Real HTTP implementation of README §5, following the client rules of §3:
/// one request at a time, 3 s timeout, retries only where safe, `X-Desk: 1` on POSTs.
class HttpDeskApi implements DeskApi {
  HttpDeskApi(String baseUrl, {http.Client? client, this.timeout = const Duration(seconds: 3), this.attempts = 3})
    : baseUri = Uri.parse(normalizeBaseUrl(baseUrl)),
      _client = client ?? http.Client();

  final Uri baseUri;
  final Duration timeout;

  /// Total attempts for retryable requests.
  final int attempts;
  final http.Client _client;

  Future<void> _queue = Future.value();

  /// Accepts "desk.local", "192.168.1.5", "10.0.2.2:8080", "http://…".
  static String normalizeBaseUrl(String input) {
    var s = input.trim();
    if (s.isEmpty) return s;
    if (!s.startsWith('http://') && !s.startsWith('https://')) s = 'http://$s';
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// Runs [task] after every previously queued request has finished.
  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _queue.then((_) => task());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Map<String, dynamic>> _send(String method, String path, {Map<String, String>? body, required bool retry}) {
    return _serial(() async {
      final tries = retry ? attempts : 1;
      DeskOffline? last;
      for (var i = 0; i < tries; i++) {
        try {
          return await _once(method, path, body);
        } on DeskOffline catch (e) {
          last = e;
        }
      }
      throw last ?? const DeskOffline();
    });
  }

  Future<Map<String, dynamic>> _once(String method, String path, Map<String, String>? body) async {
    final uri = baseUri.replace(path: '${baseUri.path}$path');
    final http.Response res;
    try {
      final req = method == 'GET'
          ? _client.get(uri, headers: const {'Connection': 'close'})
          : _client.post(uri, headers: const {'X-Desk': '1', 'Connection': 'close'}, body: body ?? const <String, String>{});
      res = await req.timeout(timeout);
    } on TimeoutException {
      throw const DeskOffline();
    } on SocketException catch (e) {
      throw DeskOffline('Desk not reachable (${e.osError?.message ?? e.message})');
    } on http.ClientException catch (e) {
      throw DeskOffline('Desk not reachable (${e.message})');
    } on HandshakeException {
      throw const DeskOffline();
    }

    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map<String, dynamic>) json = decoded;
    } on FormatException {
      json = null; // e.g. the plain-text 405
    }
    final error = json?['error'] as String? ?? 'HTTP ${res.statusCode}';
    switch (res.statusCode) {
      case 200:
        if (json == null) throw const DeskProtocolError('Invalid response from desk');
        return json;
      case 400:
        throw DeskBadRequest(error);
      case 403:
        throw DeskForbidden(error);
      case 409:
        throw DeskConflict(error);
      default:
        throw DeskProtocolError(error);
    }
  }

  @override
  Future<DeskState> getState() async => DeskState.fromJson(await _send('GET', '/api/state', retry: true));

  @override
  Future<void> goTo(double heightCm) =>
      _send('POST', '/api/goto', body: {'height': roundTargetHeight(heightCm).toStringAsFixed(1)}, retry: true);

  @override
  Future<void> press(DeskKey key, {int ms = 300}) =>
      _send('POST', '/api/press', body: {'key': key.wire, 'ms': '$ms'}, retry: false);

  @override
  Future<void> cancel() => _send('POST', '/api/cancel', retry: true);

  @override
  Future<DeskSchedule> getSchedule() async => DeskSchedule.fromJson(await _send('GET', '/api/schedule', retry: true));

  @override
  Future<void> setSchedule({bool? enabled, List<ScheduleEntry>? entries}) {
    assert(enabled != null || entries != null);
    return _send(
      'POST',
      '/api/schedule',
      body: {
        if (enabled != null) 'enabled': enabled ? '1' : '0',
        if (entries != null) 'entries': DeskSchedule.encodeEntries(entries),
      },
      retry: true,
    );
  }

  @override
  Future<({double? minHeight, double? maxHeight})> setLimits({
    bool reset = false,
    double? min,
    double? max,
    bool forgetMin = false,
    bool forgetMax = false,
  }) async {
    final body = {
      if (reset) 'reset': '1',
      if (forgetMin) 'min': '-' else if (min != null) 'min': roundTargetHeight(min).toStringAsFixed(1),
      if (forgetMax) 'max': '-' else if (max != null) 'max': roundTargetHeight(max).toStringAsFixed(1),
    };
    assert(body.isNotEmpty, 'nothing to change');
    // Idempotent (sends absolute values), so retrying is safe.
    final j = await _send('POST', '/api/limits', body: body, retry: true);
    return (
      minHeight: (j['minHeight'] as num?)?.toDouble(),
      maxHeight: (j['maxHeight'] as num?)?.toDouble(),
    );
  }

  @override
  void close() => _client.close();
}
