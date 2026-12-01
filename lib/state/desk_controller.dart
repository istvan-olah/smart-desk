import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/desk_api.dart';
import '../api/discovery.dart';
import '../api/http_desk_api.dart';
import '../api/models.dart';
import 'settings.dart';

enum Connection { searching, online, offline, notConfigured }

/// A transient message for the UI (snackbar).
class DeskMessage {
  const DeskMessage(this.text, {this.warning = false});
  final String text;
  final bool warning;
}

typedef ApiFactory = DeskApi Function(String baseUrl);

/// Owns the [DeskApi], the latest [DeskState] and every movement flow of README §6.
class DeskController extends ChangeNotifier with WidgetsBindingObserver {
  DeskController(this.settings, {ApiFactory? apiFactory, this.autoDiscover = true})
    : _apiFactory = apiFactory ?? ((url) => HttpDeskApi(url));

  final AppSettings settings;
  final ApiFactory _apiFactory;
  final bool autoDiscover;

  DeskApi? _api;
  DeskApi? get api => _api;

  DeskState? _state;
  DeskState? get state => _state;

  Connection _connection = Connection.searching;
  Connection get connection => _connection;

  /// Target of the go-to we started (for "Moving to 110…").
  double? _target;
  double? get target => _target;

  /// Whether the follow loop is running.
  bool _following = false;
  bool get following => _following;

  final _messages = StreamController<DeskMessage>.broadcast();
  Stream<DeskMessage> get messages => _messages.stream;

  int _followToken = 0;
  Timer? _holdTimer;
  DeskKey? _holdKey;
  bool _holdInFlight = false;
  int _holdTicks = 0;
  DeskKey? get holding => _holdKey;
  DeskKey? _pendingPreset;
  double? _presetStartHeight;
  bool _sawMovement = false;
  DateTime? _stateAt;
  bool _disposed = false;

  // ---------------- lifecycle ----------------

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    await connect();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      refresh();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      if (state == AppLifecycleState.paused) _foreground = false;
      if (_holdKey != null) stopHold();
      _updateRecheck();
    }
  }

  // While a blocking state is shown (Hot, offline, bridge off…) recheck slowly so the
  // banner clears by itself. Normal idle never polls (README §3.5).
  static const recheckInterval = Duration(seconds: 30);
  Timer? _recheckTimer;
  bool _foreground = true;

  bool get _blocked =>
      _connection == Connection.offline || (_state != null && (!_state!.canMove || _state!.height == null));

  void _updateRecheck() {
    final want = _blocked && _foreground && !_disposed;
    if (want && _recheckTimer == null) {
      _recheckTimer = Timer.periodic(recheckInterval, (_) {
        if (!_following && _holdKey == null) refresh();
      });
    } else if (!want) {
      _recheckTimer?.cancel();
      _recheckTimer = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _holdTimer?.cancel();
    _recheckTimer?.cancel();
    _followToken++;
    _api?.close();
    _messages.close();
    super.dispose();
  }

  void _notify() {
    if (_disposed) return;
    _updateRecheck();
    notifyListeners();
  }

  void _say(String text, {bool warning = false}) {
    if (!_disposed) _messages.add(DeskMessage(text, warning: warning));
  }

  // ---------------- connection ----------------

  /// Resolves the address (README §2) and loads the state.
  Future<void> connect() async {
    _connection = Connection.searching;
    _notify();
    final saved = settings.address;
    String? url = saved;
    if (autoDiscover) url = await DeskDiscovery.find(lastKnown: saved);
    if (url == null) {
      _connection = saved == null ? Connection.notConfigured : Connection.offline;
      _notify();
      return;
    }
    await useAddress(url);
  }

  /// Switches to [baseUrl] (manual entry or discovery result).
  Future<void> useAddress(String baseUrl) async {
    _api?.close();
    _api = _apiFactory(HttpDeskApi.normalizeBaseUrl(baseUrl));
    _state = null;
    _followToken++;
    await refresh();
    if (_connection == Connection.online) {
      await settings.setAddress(HttpDeskApi.normalizeBaseUrl(baseUrl));
    }
  }

  /// `GET /api/state` (README §6.1). Starts following if the desk is busy.
  Future<void> refresh() async {
    final api = _api;
    if (api == null) return;
    try {
      final s = await api.getState();
      _applyState(s);
      if (s.busy && !_following) _follow(initialDelay: Duration.zero);
    } on DeskOffline {
      _connection = Connection.offline;
      _notify();
    } on DeskException catch (e) {
      _say(e.message, warning: true);
    }
  }

  void _applyState(DeskState s) {
    final prev = _state;
    if (prev != null && s.uptime < prev.uptime) {
      _say('Desk controller restarted');
    }
    _state = s;
    _stateAt = DateTime.now();
    if (s.busy) _sawMovement = true;
    _connection = Connection.online;
    _notify();
  }

  // ---------------- actions ----------------

  /// Runs an action, mapping errors to messages. Returns true on success.
  Future<bool> _act(Future<void> Function(DeskApi api) action) async {
    final api = _api;
    if (api == null) return false;
    try {
      await action(api);
      return true;
    } on DeskConflict catch (e) {
      _say(_friendlyConflict(e.message), warning: true);
      // the state probably changed (Hot, bridge off…)
      unawaited(refresh());
    } on DeskBadRequest catch (e) {
      _say(e.message, warning: true);
    } on DeskOffline {
      _connection = Connection.offline;
      _notify();
      _say('Desk not reachable', warning: true);
    } on DeskException catch (e) {
      _say(e.message, warning: true);
    }
    return false;
  }

  static String _friendlyConflict(String msg) {
    if (msg.contains('Hot')) return 'Desk motor is cooling down (overheat protection). Try again in ~20 minutes.';
    final limit = RegExp(r"desk's (top|bottom) limit is ([\d.]+)").firstMatch(msg);
    if (limit != null) {
      final h = formatHeight(double.parse(limit.group(2)!));
      return limit.group(1) == 'top' ? 'The desk only goes up to $h cm' : 'The desk only goes down to $h cm';
    }
    return msg;
  }

  /// `POST /api/limits`, then reloads the state. Returns true on success.
  Future<bool> setLimits({
    bool reset = false,
    double? min,
    double? max,
    bool forgetMin = false,
    bool forgetMax = false,
  }) async {
    final ok = await _act((api) async {
      await api.setLimits(reset: reset, min: min, max: max, forgetMin: forgetMin, forgetMax: forgetMax);
    });
    if (ok) await refresh();
    return ok;
  }

  /// Range the desk can reach: its learned end stops, else 50–130 (API addendum §1).
  HeightRange get range => _state?.range ?? HeightRange.fallback;

  /// README §6.2. Targets outside the known limits are refused here, before the device would (409).
  Future<void> goTo(double height) async {
    final r = range;
    if (!r.contains(height)) {
      _say("${formatHeight(height)} cm is outside this desk's range (${r.describe()})", warning: true);
      return;
    }
    final h = r.snap(height);
    _stopHoldTimer();
    _pendingPreset = null;
    if (await _act((api) => api.goTo(h))) {
      _target = h;
      _notify();
      _follow();
    }
  }

  /// README §6.4: tap a desk memory preset; repeat if the first press only woke the display.
  Future<void> pressPreset(DeskKey key) async {
    assert(key.isPreset);
    _stopHoldTimer();
    // The app doesn't poll while idle, so displayOn may be stale (the display sleeps after
    // ~10 s). Re-read it first: a blind second press could stop a running preset drive.
    if (_stateAt == null || DateTime.now().difference(_stateAt!) > const Duration(seconds: 3)) {
      await refresh();
    }
    final wasDark = !(_state?.displayOn ?? true);
    _target = settings.learnedPresets[key];
    _presetStartHeight = _state?.height;
    _sawMovement = false;
    if (!await _act((api) => api.press(key))) return;
    if (wasDark) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (!await _act((api) => api.press(key))) return;
    }
    _pendingPreset = key;
    _follow();
  }

  /// `POST /api/cancel`. Always safe.
  Future<void> stop() async {
    _stopHoldTimer();
    _pendingPreset = null;
    if (await _act((api) => api.cancel())) _follow();
  }

  // ---- hold-to-move (README §6.5) ----

  /// First press of a hold. A quick tap sends only this press and does not cancel it,
  /// so a tap is a defined nudge (~2 cm on the real desk incl. run-on).
  static const holdFirstPressMs = 600;

  /// While held: each renewal holds the button this long. If the app or WiFi dies,
  /// the desk stops by itself within this time.
  static const holdPressMs = 800;
  static const holdInterval = Duration(milliseconds: 200);

  /// Releasing within this window counts as a tap (no renewals are sent before it ends).
  static const tapWindow = Duration(milliseconds: 300);

  DateTime? _holdStartedAt;
  bool _holdMaybeDark = false;

  Future<void> startHold(DeskKey key) async {
    assert(key == DeskKey.up || key == DeskKey.down);
    if (_holdKey == key) return;
    _stopHoldTimer();
    _followToken++; // pause following while holding
    _following = false;
    _pendingPreset = null;
    _target = null;
    _holdKey = key;
    _holdStartedAt = DateTime.now();
    _holdTicks = 0;
    _notify();
    // displayOn may be stale (no idle polling); a dark display swallows the first press.
    _holdMaybeDark = !(_state?.displayOn ?? false) ||
        _stateAt == null ||
        DateTime.now().difference(_stateAt!) > const Duration(seconds: 8);
    _holdTick(ms: holdFirstPressMs);
    _holdTimer = Timer(tapWindow, () {
      if (_holdKey != key) return;
      _holdTick();
      _holdTimer = Timer.periodic(holdInterval, (_) => _holdTick());
    });
  }

  Future<void> _holdTick({int ms = holdPressMs}) async {
    final key = _holdKey;
    final api = _api;
    if (key == null || api == null || _holdInFlight) return; // skip a tick if busy
    _holdInFlight = true;
    try {
      await api.press(key, ms: ms);
      // keep the height display live (~1/s) without starving the presses
      if (_holdKey != null && ++_holdTicks % 5 == 0) _applyState(await api.getState());
    } on DeskConflict catch (e) {
      _stopHoldTimer();
      _say(_friendlyConflict(e.message), warning: true);
      unawaited(refresh());
    } on DeskOffline {
      _stopHoldTimer();
      _connection = Connection.offline;
      _notify();
    } on DeskException catch (e) {
      _stopHoldTimer();
      _say(e.message, warning: true);
    } finally {
      _holdInFlight = false;
    }
  }

  void _stopHoldTimer() {
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_holdKey != null) {
      _holdKey = null;
      _notify();
    }
  }

  /// Finger lifted from an Up/Down button. A quick tap lets its single press run out
  /// (a nudge); a longer hold cancels immediately.
  Future<void> releaseHold() async {
    final key = _holdKey;
    final started = _holdStartedAt;
    if (key == null || started == null) return;
    if (DateTime.now().difference(started) >= tapWindow) return stopHold();
    final maybeDark = _holdMaybeDark;
    _stopHoldTimer();
    if (maybeDark) {
      // The first press may only have woken the display: repeat it once (README §5.3).
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (_holdKey != null) return; // a new hold started meanwhile
      await _act((api) => api.press(key, ms: holdFirstPressMs));
    }
    _follow();
  }

  /// Finger slid off / pointer cancelled / app paused: always stop immediately.
  Future<void> stopHold() async {
    if (_holdKey == null) return;
    _stopHoldTimer();
    await _act((api) => api.cancel());
    _follow();
  }

  // ---------------- follow loop (README §6.3) ----------------

  Future<void> _follow({Duration initialDelay = const Duration(milliseconds: 800)}) async {
    final token = ++_followToken;
    _following = true;
    _notify();
    final started = DateTime.now();
    var still = 0;
    await Future<void>.delayed(initialDelay);
    while (token == _followToken && !_disposed) {
      final api = _api;
      if (api == null) break;
      try {
        final s = await api.getState();
        if (token != _followToken) return;
        _applyState(s);
        still = s.busy ? 0 : still + 1;
      } on DeskOffline {
        if (token != _followToken) return;
        _connection = Connection.offline;
        break;
      } on DeskException {
        break;
      }
      if (still >= 3 || DateTime.now().difference(started) > const Duration(seconds: 120)) break;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (token != _followToken) return;
    _following = false;
    _onFollowFinished();
    _notify();
  }

  void _onFollowFinished() {
    final s = _state;
    if (s == null) return;
    final preset = _pendingPreset;
    _pendingPreset = null;
    // Learn only if the desk actually drove there (a press that just woke the display,
    // or one cancelled by the keypad, must not record the current height).
    final moved = _sawMovement || (s.height != null && s.height != _presetStartHeight);
    if (preset != null && moved && s.height != null && s.error.isEmpty && s.keypadKey == DeskKey.none) {
      settings.learnPreset(preset, s.height!);
    } else if (preset != null && !moved) {
      _say('The desk did not move. Tap the preset again.', warning: true);
    }
    if (_target != null && s.goto.isNotEmpty && !s.gotoRunning && preset == null) {
      if (s.goto.startsWith('reached')) {
        _say('Reached ${formatHeight(s.height ?? _target!)} cm');
      } else {
        _say(describeGotoResult(s.goto), warning: true);
      }
    }
    _target = null;
  }
}
