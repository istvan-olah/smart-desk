import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state/desk_controller.dart';

/// Banner for the error / edge states of README §6.7. Returns null when all is well.
Widget? statusBanner(BuildContext context, DeskController c, {VoidCallback? onOpenSettings}) {
  final scheme = Theme.of(context).colorScheme;
  final s = c.state;

  Widget banner(IconData icon, String title, String body, {bool severe = true, Widget? action}) {
    final bg = severe ? scheme.errorContainer : scheme.secondaryContainer;
    final fg = severe ? scheme.onErrorContainer : scheme.onSecondaryContainer;
    return Card(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Icon(icon, color: fg),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
                  if (body.isNotEmpty) Text(body, style: TextStyle(color: fg)),
                ],
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }

  switch (c.connection) {
    case Connection.searching:
      if (s == null) {
        return banner(Icons.wifi_find, 'Looking for your desk…', '', severe: false);
      }
    case Connection.notConfigured:
      return banner(
        Icons.link_off,
        'Desk not found',
        'Enter the desk address in settings.',
        action: TextButton(onPressed: onOpenSettings, child: const Text('Settings')),
      );
    case Connection.offline:
      return banner(
        Icons.cloud_off,
        'Desk not reachable',
        'The keypad on the desk still works.',
        action: TextButton(onPressed: c.connect, child: const Text('Retry')),
      );
    case Connection.online:
      break;
  }
  if (s == null) return null;
  if (s.isHot) {
    return banner(
      Icons.thermostat,
      'Motor is cooling down',
      'Overheat protection. Try again in about 20 minutes.',
    );
  }
  if (s.error.isNotEmpty) {
    return banner(Icons.error_outline, "Desk shows '${s.error}'", 'Movement is disabled.');
  }
  if (!s.boxOk) {
    return banner(Icons.cable, 'No connection to the desk', 'Check the cable between controller and desk.');
  }
  if (!s.bridge) {
    return banner(Icons.lock_outline, 'Remote control disabled', 'Turned off on the device. Read-only.', severe: false);
  }
  if (s.height == null) {
    return banner(Icons.help_outline, 'Height unknown', 'Press any button on the desk once.', severe: false);
  }
  if (!s.timeValid && s.scheduleEnabled) {
    return banner(Icons.schedule, 'Schedule paused', 'Waiting for internet time on the device.', severe: false);
  }
  return null;
}

/// Vertical track showing where the desk is between the end stops.
class HeightGauge extends StatelessWidget {
  const HeightGauge({super.key, required this.range, required this.height, this.target, this.marks = const []});

  final HeightRange range;
  final double? height;
  final double? target;
  final List<double> marks;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CustomPaint(
      size: const Size(40, 180),
      painter: _GaugePainter(range, height, target, marks, scheme),
    );
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter(this.range, this.height, this.target, this.marks, this.scheme);
  final HeightRange range;
  final double? height;
  final double? target;
  final List<double> marks;
  final ColorScheme scheme;

  double _y(Size size, double h) {
    final t = ((h - range.min) / (range.max - range.min)).clamp(0.0, 1.0);
    return size.height - 8 - t * (size.height - 16);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final track = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(cx, size.height / 2), width: 10, height: size.height),
      const Radius.circular(5),
    );
    canvas.drawRRect(track, Paint()..color = scheme.surfaceContainerHighest);
    final markPaint = Paint()
      ..color = scheme.outline
      ..strokeWidth = 2;
    for (final m in marks) {
      final y = _y(size, m);
      canvas.drawLine(Offset(cx - 12, y), Offset(cx - 7, y), markPaint);
    }
    if (target != null) {
      final y = _y(size, target!);
      canvas.drawLine(
        Offset(cx - 14, y),
        Offset(cx + 14, y),
        Paint()
          ..color = scheme.tertiary
          ..strokeWidth = 2,
      );
    }
    if (height != null) {
      final y = _y(size, height!);
      final fill = RRect.fromRectAndRadius(
        Rect.fromLTRB(cx - 5, y, cx + 5, size.height),
        const Radius.circular(5),
      );
      canvas.drawRRect(fill, Paint()..color = scheme.primary.withValues(alpha: 0.35));
      canvas.drawCircle(Offset(cx, y), 9, Paint()..color = scheme.primary);
      canvas.drawCircle(Offset(cx, y), 4, Paint()..color = scheme.onPrimary);
    }
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.range != range || old.height != height || old.target != target || old.marks != marks || old.scheme != scheme;
}

/// A button that moves the desk while pressed (README §6.5).
class HoldButton extends StatelessWidget {
  const HoldButton({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.enabled,
    required this.onDown,
    required this.onUp,
    required this.onCancel,
  });

  final IconData icon;
  final String label;
  final bool active;
  final bool enabled;
  final VoidCallback onDown;
  /// Finger lifted normally.
  final VoidCallback onUp;

  /// Pointer cancelled (e.g. the system took the gesture): must stop the desk.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = !enabled
        ? scheme.surfaceContainerHighest.withValues(alpha: 0.5)
        : active
        ? scheme.primary
        : scheme.primaryContainer;
    final fg = !enabled
        ? scheme.onSurface.withValues(alpha: 0.38)
        : active
        ? scheme.onPrimary
        : scheme.onPrimaryContainer;
    return Semantics(
      button: true,
      enabled: enabled,
      label: '$label (hold)',
      child: Listener(
        onPointerDown: enabled ? (_) => onDown() : null,
        onPointerUp: enabled ? (_) => onUp() : null,
        onPointerCancel: enabled ? (_) => onCancel() : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 64,
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: fg, size: 30),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: t.textTheme.titleSmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// "Tue 10:00 -> p2" → "Tue 10:00 → Preset 2".
String describeNext(String next) {
  final parts = next.split(' -> ');
  if (parts.length != 2) return next;
  final key = DeskKey.parse(parts[1]);
  return '${parts[0]} → ${key.isPreset ? 'Preset ${key.presetNumber}' : parts[1]}';
}
