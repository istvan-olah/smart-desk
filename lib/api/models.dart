/// Data types of the desk API (README §5).
library;

/// General go-to range the device accepts (400 outside it).
const double kMinGotoHeight = 50;
const double kMaxGotoHeight = 130;

/// The range the desk can actually reach: its learned end stops (`minHeight`/`maxHeight`
/// in /api/state), each falling back to the general 50–130 range while unknown.
class HeightRange {
  const HeightRange(this.min, this.max, {this.minKnown = false, this.maxKnown = false});

  static const fallback = HeightRange(kMinGotoHeight, kMaxGotoHeight);

  final double min;
  final double max;
  final bool minKnown;
  final bool maxKnown;

  bool contains(double h) => h >= min - 1e-9 && h <= max + 1e-9;

  /// Clamps and applies the target rounding rule (whole cm from 100 up).
  double snap(double h) {
    final r = roundTargetHeight(h.clamp(min, max));
    // rounding up to a whole cm may cross a non-integer limit
    if (r > max) return (max >= 100 ? max.floorToDouble() : max);
    return r;
  }

  String describe() => '${formatHeight(min)}–${formatHeight(max)} cm';

  @override
  bool operator ==(Object other) =>
      other is HeightRange && other.min == min && other.max == max && other.minKnown == minKnown && other.maxKnown == maxKnown;

  @override
  int get hashCode => Object.hash(min, max, minKnown, maxKnown);
}

/// Human text for a final `goto` status (README §5.2 + API addendum). Branches on prefixes.
String describeGotoResult(String g) {
  String tail() {
    final last = g.split(' ').last;
    final n = double.tryParse(last);
    return n == null ? last : formatHeight(n);
  }
  if (g.startsWith('reached')) return 'Reached ${tail()} cm';
  if (g.startsWith('stopped at top limit')) return "Stopped at the desk's top limit (${tail()} cm)";
  if (g.startsWith('stopped at bottom limit')) return "Stopped at the desk's bottom limit (${tail()} cm)";
  if (g.startsWith('stopped (keypad)')) return 'Stopped: keypad was used (${tail()} cm)';
  if (g.startsWith('stopped')) return 'Stopped at ${tail()} cm';
  if (g.startsWith('gave up')) return 'Stopped close to the target (${tail()} cm)';
  if (g.startsWith("aborted: desk shows")) return 'Aborted: desk motor overheated';
  if (g.startsWith('aborted: desk not moving')) return 'Aborted: the desk did not move (blocked or locked?)';
  if (g.isEmpty) return g;
  return g[0].toUpperCase() + g.substring(1);
}

/// Rounding rule for go-to targets: 0.1 cm below 100, whole cm from 100 up.
double roundTargetHeight(double h) =>
    h < 100 ? (h * 10).roundToDouble() / 10 : h.roundToDouble();

/// Formats a height the way the desk display does.
String formatHeight(double h) =>
    h < 100 ? h.toStringAsFixed(1) : h.truncate().toString();

enum DeskKey {
  m('m'),
  p1('p1'),
  p2('p2'),
  p3('p3'),
  p4('p4'),
  up('up'),
  down('down'),
  none('none');

  const DeskKey(this.wire);
  final String wire;

  static DeskKey parse(String s) =>
      DeskKey.values.firstWhere((k) => k.wire == s, orElse: () => DeskKey.none);

  static const presets = [p1, p2, p3, p4];
  bool get isPreset => presets.contains(this);
  int get presetNumber => presets.indexOf(this) + 1;
}

class DeskState {
  const DeskState({
    required this.height,
    required this.display,
    required this.displayOn,
    required this.moving,
    required this.keypadKey,
    required this.error,
    required this.goto,
    this.minHeight,
    this.maxHeight,
    required this.bridge,
    required this.relay,
    required this.boxOk,
    required this.keypadOk,
    required this.scheduleEnabled,
    required this.time,
    required this.next,
    required this.uptime,
    required this.rssi,
    required this.heap,
  });

  final double? height;
  final String display;
  final bool displayOn;
  final bool moving;
  final DeskKey keypadKey;
  final String error;
  final String goto;

  /// Desk end stops in cm, or null while not learned yet.
  final double? minHeight;
  final double? maxHeight;
  final bool bridge;
  final bool relay;
  final bool boxOk;
  final bool keypadOk;
  final bool scheduleEnabled;
  final String time;
  final String next;
  final int uptime;
  final int rssi;
  final int heap;

  factory DeskState.fromJson(Map<String, dynamic> j) => DeskState(
    height: (j['height'] as num?)?.toDouble(),
    display: j['display'] as String? ?? '',
    displayOn: j['displayOn'] as bool? ?? false,
    moving: j['moving'] as bool? ?? false,
    keypadKey: DeskKey.parse(j['keypadKey'] as String? ?? 'none'),
    error: j['error'] as String? ?? '',
    goto: j['goto'] as String? ?? '',
    minHeight: (j['minHeight'] as num?)?.toDouble(),
    maxHeight: (j['maxHeight'] as num?)?.toDouble(),
    bridge: j['bridge'] as bool? ?? false,
    relay: j['relay'] as bool? ?? false,
    boxOk: j['boxOk'] as bool? ?? false,
    keypadOk: j['keypadOk'] as bool? ?? false,
    scheduleEnabled: j['scheduleEnabled'] as bool? ?? false,
    time: j['time'] as String? ?? '',
    next: j['next'] as String? ?? '',
    uptime: (j['uptime'] as num?)?.toInt() ?? 0,
    rssi: (j['rssi'] as num?)?.toInt() ?? 0,
    heap: (j['heap'] as num?)?.toInt() ?? 0,
  );

  bool get gotoRunning => goto.startsWith('moving');

  HeightRange get range => HeightRange(
    minHeight ?? kMinGotoHeight,
    maxHeight ?? kMaxGotoHeight,
    minKnown: minHeight != null,
    maxKnown: maxHeight != null,
  );

  /// README §5.1: busy when moving or a go-to is in progress.
  bool get busy => moving || gotoRunning;

  bool get isHot => error == 'Hot';

  /// Movement controls are allowed (README §6.1 step 3).
  bool get canMove => bridge && error.isEmpty && boxOk;

  bool get timeValid => time != 'no time yet';

  /// Final go-to results other than "reached" are warnings (README §6.2).
  bool get gotoFailed =>
      goto.isNotEmpty && !gotoRunning && !goto.startsWith('reached');
}

/// Weekday bitmask helpers: Mon=1 … Sun=64.
class Weekdays {
  static const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const short = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  static const weekdays = 31;
  static const everyDay = 127;

  static bool has(int mask, int dayIndex) => mask & (1 << dayIndex) != 0;
  static int toggle(int mask, int dayIndex) => mask ^ (1 << dayIndex);

  static String describe(int mask) {
    if (mask == everyDay) return 'Every day';
    if (mask == weekdays) return 'Weekdays';
    if (mask == 96) return 'Weekends';
    if (mask == 0) return 'Never';
    return [
      for (var i = 0; i < 7; i++)
        if (has(mask, i)) names[i],
    ].join(', ');
  }
}

class ScheduleEntry {
  const ScheduleEntry({
    required this.enabled,
    required this.time,
    required this.days,
    required this.key,
  });

  final bool enabled;

  /// "HH:MM", 24 h.
  final String time;

  /// Weekday bitmask, see [Weekdays].
  final int days;

  /// p1…p4.
  final DeskKey key;

  factory ScheduleEntry.fromJson(Map<String, dynamic> j) => ScheduleEntry(
    enabled: (j['en'] as num? ?? 0) != 0,
    time: j['t'] as String? ?? '00:00',
    days: (j['days'] as num?)?.toInt() ?? 0,
    key: DeskKey.parse(j['key'] as String? ?? 'p1'),
  );

  /// Wire format `en,HH:MM,days,key`.
  String encode() => '${enabled ? 1 : 0},$time,$days,${key.wire}';

  int get hour => int.parse(time.split(':')[0]);
  int get minute => int.parse(time.split(':')[1]);

  ScheduleEntry copyWith({bool? enabled, String? time, int? days, DeskKey? key}) =>
      ScheduleEntry(
        enabled: enabled ?? this.enabled,
        time: time ?? this.time,
        days: days ?? this.days,
        key: key ?? this.key,
      );

  static String formatTime(int hour, int minute) =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

class DeskSchedule {
  const DeskSchedule({required this.enabled, required this.entries});

  static const maxEntries = 16;

  final bool enabled;
  final List<ScheduleEntry> entries;

  factory DeskSchedule.fromJson(Map<String, dynamic> j) => DeskSchedule(
    enabled: j['enabled'] as bool? ?? false,
    entries: [
      for (final e in (j['entries'] as List? ?? const []))
        ScheduleEntry.fromJson(e as Map<String, dynamic>),
    ],
  );

  static String encodeEntries(List<ScheduleEntry> entries) =>
      entries.map((e) => e.encode()).join(';');
}
