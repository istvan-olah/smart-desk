import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state/desk_controller.dart';
import '../state/settings.dart';
import 'favourite_dialog.dart';
import 'schedule_screen.dart';
import 'settings_screen.dart';
import 'widgets.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});
  final DeskController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final StreamSubscription<DeskMessage> _sub;
  double? _sliderValue;

  DeskController get c => widget.controller;
  AppSettings get settings => c.settings;

  @override
  void initState() {
    super.initState();
    _sub = c.messages.listen((m) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(
                m.warning ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                color: Theme.of(context).colorScheme.onInverseSurface,
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(m.text)),
            ],
          ),
          duration: Duration(seconds: m.warning ? 5 : 2),
        ),
      );
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SettingsScreen(controller: c)));
    if (!c.following) await c.refresh();
  }

  Future<void> _openSchedule() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ScheduleScreen(controller: c)));
    if (!c.following) await c.refresh();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, settings]),
      builder: (context, _) {
        final s = c.state;
        final canMove = c.connection == Connection.online && (s?.canMove ?? false) && s?.height != null;
        final busy = (s?.busy ?? false) || c.holding != null;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Desk'),
            actions: [
              IconButton(tooltip: 'Schedule', icon: const Icon(Icons.schedule), onPressed: _openSchedule),
              IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: _openSettings),
            ],
          ),
          floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
          floatingActionButton: AnimatedScale(
            scale: busy && c.holding == null ? 1 : 0,
            duration: const Duration(milliseconds: 150),
            child: FloatingActionButton.extended(
              onPressed: c.stop,
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
              icon: const Icon(Icons.stop_rounded),
              label: const Text('Stop'),
            ),
          ),
          body: RefreshIndicator(
            onRefresh: () => c.connection == Connection.online ? c.refresh() : c.connect(),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                ?statusBanner(context, c, onOpenSettings: _openSettings),
                const SizedBox(height: 12),
                _HeightCard(controller: c),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: HoldButton(
                        icon: Icons.keyboard_arrow_down_rounded,
                        label: 'Down',
                        active: c.holding == DeskKey.down,
                        enabled: canMove,
                        onDown: () => c.startHold(DeskKey.down),
                        onUp: c.releaseHold,
                        onCancel: c.stopHold,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: HoldButton(
                        icon: Icons.keyboard_arrow_up_rounded,
                        label: 'Up',
                        active: c.holding == DeskKey.up,
                        enabled: canMove,
                        onDown: () => c.startHold(DeskKey.up),
                        onUp: c.releaseHold,
                        onCancel: c.stopHold,
                      ),
                    ),
                  ],
                ),
                SectionTitle(
                  'Favourites',
                  trailing: TextButton.icon(
                    onPressed: s?.height == null ? null : () => _addFavourite(s!.height!),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Save current'),
                  ),
                ),
                _Favourites(controller: c, enabled: canMove),
                const SectionTitle('Go to height'),
                _gotoCard(context, s, canMove),
                const SectionTitle('Desk memory presets'),
                _presets(context, canMove),
                if (s != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    child: ListTile(
                      leading: Icon(s.scheduleEnabled ? Icons.event_repeat : Icons.event_busy),
                      title: Text(
                        !s.scheduleEnabled
                            ? 'Schedule off'
                            : s.next.isEmpty
                            ? 'Nothing scheduled'
                            : 'Next: ${describeNext(s.next)}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _openSchedule,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _gotoCard(BuildContext context, DeskState? s, bool canMove) {
    final range = c.range;
    final current = s?.height ?? range.min;
    final v = range.snap(_sliderValue ?? current);
    final t = Theme.of(context);
    return Card(
      color: t.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
        child: Row(
          children: [
            IconButton(
              onPressed: () => setState(() => _sliderValue = _step(range, v, -1)),
              icon: const Icon(Icons.remove),
              tooltip: 'Lower',
            ),
            Expanded(
              child: Slider(
                value: v,
                min: range.min,
                max: range.max,
                onChanged: (x) => setState(() => _sliderValue = range.snap(x)),
              ),
            ),
            IconButton(
              onPressed: () => setState(() => _sliderValue = _step(range, v, 1)),
              icon: const Icon(Icons.add),
              tooltip: 'Higher',
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 92,
              child: FilledButton(
                onPressed: canMove ? () => c.goTo(v) : null,
                child: Text(formatHeight(v), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 0.5 cm steps below 100, 1 cm from 100 up.
  double _step(HeightRange range, double v, int dir) {
    final step = (v < 100 || (v == 100 && dir < 0)) ? 0.5 : 1.0;
    var n = v + dir * step;
    n = step == 0.5 ? (n * 2).roundToDouble() / 2 : n.roundToDouble();
    return range.snap(n);
  }

  Widget _presets(BuildContext context, bool canMove) {
    final learned = settings.learnedPresets;
    return Row(
      children: [
        for (final k in DeskKey.presets) ...[
          if (k != DeskKey.p1) const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: canMove ? () => c.pressPreset(k) : null,
              child: Column(
                children: [
                  Text('${k.presetNumber}', style: Theme.of(context).textTheme.titleMedium),
                  Text(
                    learned[k] == null ? '—' : formatHeight(learned[k]!),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _addFavourite(double height) async {
    final f = await showFavouriteDialog(context, initial: Favourite('', height), range: c.range);
    if (f != null) await settings.setFavourites([...settings.favourites, f]);
  }
}

class _HeightCard extends StatelessWidget {
  const _HeightCard({required this.controller});
  final DeskController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.state;
    final t = Theme.of(context);
    final h = s?.height;
    final status = _status(c);
    return Card(
      color: t.colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 20, 20),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Height', style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        h == null ? '––' : formatHeight(h),
                        style: t.textTheme.displayLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('cm', style: t.textTheme.titleLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (status.$2) ...[
                        SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: t.colorScheme.primary),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          status.$1,
                          style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            HeightGauge(
              range: c.range,
              height: h,
              target: c.target,
              marks: [for (final f in c.settings.favourites) f.height],
            ),
          ],
        ),
      ),
    );
  }

  /// (text, showSpinner)
  static (String, bool) _status(DeskController c) {
    final s = c.state;
    if (s == null) return (c.connection == Connection.searching ? 'Connecting…' : 'No data', c.connection == Connection.searching);
    if (c.holding != null) return (c.holding == DeskKey.up ? 'Moving up…' : 'Moving down…', true);
    if (s.gotoRunning) {
      final t = c.target ?? double.tryParse(s.goto.split(' ').last);
      return ('Moving to ${t == null ? '…' : formatHeight(t)} cm…', true);
    }
    if (s.moving) {
      return (c.target != null ? 'Moving to ${formatHeight(c.target!)} cm…' : 'Moving…', true);
    }
    if (c.following) return ('Settling…', true);
    if (s.isHot) return ('Overheated', false);
    if (s.gotoFailed) return (describeGotoResult(s.goto), false);
    if (!s.displayOn) return ('Idle · desk display asleep', false);
    return ('Idle', false);
  }
}

class _Favourites extends StatelessWidget {
  const _Favourites({required this.controller, required this.enabled});
  final DeskController controller;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final favs = controller.settings.favourites;
    final t = Theme.of(context);
    final current = controller.state?.height;
    final range = controller.range;
    if (favs.isEmpty) {
      return Text('No favourites yet.', style: t.textTheme.bodyMedium);
    }
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth > 500 ? 4 : 2;
        final w = (box.maxWidth - (cols - 1) * 12) / cols;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final (i, f) in favs.indexed)
              SizedBox(
                width: w,
                child: _FavouriteTile(
                  fav: f,
                  atHeight: current != null && (current - f.height).abs() < 0.05,
                  outOfRange: !range.contains(f.height),
                  onTap: enabled && range.contains(f.height) ? () => controller.goTo(f.height) : null,
                  onLongPress: () => _edit(context, i, f),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _edit(BuildContext context, int index, Favourite f) async {
    final s = controller.settings;
    final result = await showFavouriteDialog(context, initial: f, range: controller.range, allowDelete: true);
    if (result == null) return;
    final list = List.of(s.favourites);
    if (identical(result, FavouriteDialogResult.deleted)) {
      list.removeAt(index);
    } else {
      list[index] = result;
    }
    await s.setFavourites(list);
  }
}

class _FavouriteTile extends StatelessWidget {
  const _FavouriteTile({required this.fav, required this.atHeight, required this.outOfRange, this.onTap, this.onLongPress});
  final Favourite fav;
  final bool atHeight;
  final bool outOfRange;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final bg = atHeight ? scheme.secondaryContainer : scheme.surfaceContainerLow;
    final fg = enabled ? (atHeight ? scheme.onSecondaryContainer : scheme.onSurface) : scheme.onSurface.withValues(alpha: 0.38);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(fav.iconData, color: fg, size: 28),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(fav.name, style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 16)),
                    Text(
                      outOfRange ? '${formatHeight(fav.height)} cm · out of range' : '${formatHeight(fav.height)} cm',
                      style: TextStyle(color: outOfRange ? scheme.error : fg),
                    ),
                  ],
                ),
              ),
              if (atHeight) Icon(Icons.check, color: fg, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}
