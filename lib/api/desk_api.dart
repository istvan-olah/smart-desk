import 'models.dart';

/// Base of every error the desk API can produce (README §7.1).
/// Branch on the type, never on [message].
sealed class DeskException implements Exception {
  const DeskException(this.message);
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Timeout / connection failure. The desk is unreachable.
class DeskOffline extends DeskException {
  const DeskOffline([super.message = 'Desk not reachable']);
}

/// 403: missing `X-Desk` header. A client bug, should never happen.
class DeskForbidden extends DeskException {
  const DeskForbidden([super.message = 'Forbidden']);
}

/// 400: bad or missing parameter.
class DeskBadRequest extends DeskException {
  const DeskBadRequest(super.message);
}

/// 409: valid request that can't be done right now (Hot, bridge off, …).
class DeskConflict extends DeskException {
  const DeskConflict(super.message);
}

/// Any other unexpected response (404, 405, malformed JSON…).
class DeskProtocolError extends DeskException {
  const DeskProtocolError(super.message);
}

/// The only thing the UI talks to. See README §5.
abstract class DeskApi {
  Future<DeskState> getState();

  /// Drive to [heightCm] (50–130). Returns immediately; follow via [getState].
  Future<void> goTo(double heightCm);

  /// Raw button press. Never retried automatically.
  Future<void> press(DeskKey key, {int ms = 300});

  Future<void> cancel();

  Future<DeskSchedule> getSchedule();

  /// Pass [enabled], [entries], or both (README §5.4).
  Future<void> setSchedule({bool? enabled, List<ScheduleEntry>? entries});

  /// `POST /api/limits`: set or forget the desk's end stops. Only the given fields change.
  /// [reset] forgets both; [min]/[max] set a limit; [forgetMin]/[forgetMax] forget one.
  /// Returns the limits now stored on the device.
  Future<({double? minHeight, double? maxHeight})> setLimits({
    bool reset = false,
    double? min,
    double? max,
    bool forgetMin = false,
    bool forgetMax = false,
  });

  void close() {}
}
