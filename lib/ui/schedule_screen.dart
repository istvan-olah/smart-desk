import 'package:material_ui/material_ui.dart';

import '../api/desk_api.dart';
import '../api/models.dart';
import '../state/desk_controller.dart';
import 'widgets.dart';

/// README §6.6. Every change is saved immediately with the complete state.
class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({super.key, required this.controller});
  final DeskController controller;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  DeskSchedule? _schedule;
  String? _loadError;
  bool _saving = false;

  DeskController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = c.api;
    if (api == null) {
      setState(() => _loadError = 'Desk not connected');
      return;
    }
    try {
      final s = await api.getSchedule();
      if (mounted) setState(() => (_schedule = s, _loadError = null));
    } on DeskException catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    }
  }

  Future<void> _save(DeskSchedule next) async {
    final api = c.api;
    if (api == null) return;
    final previous = _schedule;
    setState(() => (_schedule = next, _saving = true));
    try {
      await api.setSchedule(enabled: next.enabled, entries: next.entries);
      final fresh = await api.getSchedule();
      if (mounted) setState(() => _schedule = fresh);
      await c.refresh(); // updates "next"
    } on DeskException catch (e) {
      if (mounted) {
        setState(() => _schedule = previous);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not saved: ${e.message}')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _replaceEntries(List<ScheduleEntry> entries) =>
      _save(DeskSchedule(enabled: _schedule!.enabled, entries: entries));

  Future<void> _edit({int? index}) async {
    final s = _schedule!;
    final initial = index == null
        ? const ScheduleEntry(enabled: true, time: '10:00', days: Weekdays.weekdays, key: DeskKey.p2)
        : s.entries[index];
    final result = await showModalBottomSheet<_EditResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _EntryEditor(
        initial: initial,
        isNew: index == null,
        presetHeights: c.settings.learnedPresets,
      ),
    );
    if (result == null) return;
    final list = List.of(s.entries);
    if (result.delete) {
      list.removeAt(index!);
    } else if (index == null) {
      list.add(result.entry!);
    } else {
      list[index] = result.entry!;
    }
    _replaceEntries(list);
  }

  @override
  Widget build(BuildContext context) {
    final s = _schedule;
    final t = Theme.of(context);
    final full = (s?.entries.length ?? 0) >= DeskSchedule.maxEntries;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Schedule'),
        bottom: _saving
            ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
            : null,
      ),
      floatingActionButton: s == null || full
          ? null
          : FloatingActionButton.extended(
              onPressed: _saving ? null : () => _edit(),
              icon: const Icon(Icons.add),
              label: const Text('Add'),
            ),
      body: s == null
          ? Center(
              child: _loadError == null
                  ? const CircularProgressIndicator()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_loadError!),
                        const SizedBox(height: 12),
                        FilledButton.tonal(onPressed: _load, child: const Text('Retry')),
                      ],
                    ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                children: [
                  Card(
                    color: t.colorScheme.surfaceContainer,
                    child: SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      title: const Text('Run schedule'),
                      subtitle: ListenableBuilder(
                        listenable: c,
                        builder: (_, _) {
                          final st = c.state;
                          if (!s.enabled) return const Text('The desk will not move on its own');
                          if (st != null && !st.timeValid) return const Text('Paused until the device has the time');
                          if (st == null || st.next.isEmpty) return const Text('Nothing scheduled');
                          return Text('Next: ${describeNext(st.next)}');
                        },
                      ),
                      value: s.enabled,
                      onChanged: _saving ? null : (v) => _save(DeskSchedule(enabled: v, entries: s.entries)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    child: Text(
                      'Runs on the desk itself, even when your phone is off. Each entry presses a desk memory preset.',
                      style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                    ),
                  ),
                  if (s.entries.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 48),
                      child: Column(
                        children: [
                          Icon(Icons.event_note_outlined, size: 48, color: t.colorScheme.outline),
                          const SizedBox(height: 12),
                          const Text('No entries yet'),
                        ],
                      ),
                    ),
                  for (final (i, e) in s.entries.indexed) ...[
                    _EntryTile(
                      entry: e,
                      masterOn: s.enabled,
                      presetHeight: c.settings.learnedPresets[e.key],
                      onTap: _saving ? null : () => _edit(index: i),
                      onToggle: _saving
                          ? null
                          : (v) {
                              final list = List.of(s.entries);
                              list[i] = e.copyWith(enabled: v);
                              _replaceEntries(list);
                            },
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (full)
                    Text(
                      'Maximum of ${DeskSchedule.maxEntries} entries reached.',
                      textAlign: TextAlign.center,
                      style: t.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.entry,
    required this.masterOn,
    required this.presetHeight,
    required this.onTap,
    required this.onToggle,
  });

  final ScheduleEntry entry;
  final bool masterOn;
  final double? presetHeight;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onToggle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final active = entry.enabled && masterOn;
    final fg = active ? t.colorScheme.onSurface : t.colorScheme.onSurface.withValues(alpha: 0.5);
    return Card(
      color: t.colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.time,
                      style: t.textTheme.headlineMedium?.copyWith(
                        color: fg,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        for (var d = 0; d < 7; d++)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: _DayDot(label: Weekdays.short[d], on: Weekdays.has(entry.days, d), dim: !active),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Preset ${entry.key.presetNumber}${presetHeight == null ? '' : ' · ${formatHeight(presetHeight!)} cm'}',
                      style: t.textTheme.bodyMedium?.copyWith(color: fg),
                    ),
                  ],
                ),
              ),
              Switch(value: entry.enabled, onChanged: onToggle),
            ],
          ),
        ),
      ),
    );
  }
}

class _DayDot extends StatelessWidget {
  const _DayDot({required this.label, required this.on, required this.dim});
  final String label;
  final bool on;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = on ? scheme.primary.withValues(alpha: dim ? 0.4 : 1) : Colors.transparent;
    final fg = on ? scheme.onPrimary : scheme.onSurfaceVariant.withValues(alpha: dim ? 0.4 : 0.8);
    return Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: on ? null : Border.all(color: scheme.outlineVariant),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, color: fg, fontWeight: FontWeight.w600)),
    );
  }
}

class _EditResult {
  const _EditResult.save(this.entry) : delete = false;
  const _EditResult.delete() : entry = null, delete = true;
  final ScheduleEntry? entry;
  final bool delete;
}

class _EntryEditor extends StatefulWidget {
  const _EntryEditor({required this.initial, required this.isNew, required this.presetHeights});
  final ScheduleEntry initial;
  final bool isNew;
  final Map<DeskKey, double> presetHeights;

  @override
  State<_EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<_EntryEditor> {
  late ScheduleEntry e = widget.initial;

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: e.hour, minute: e.minute),
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
    );
    if (picked != null) setState(() => e = e.copyWith(time: ScheduleEntry.formatTime(picked.hour, picked.minute)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final valid = e.days != 0;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.isNew ? 'New entry' : 'Edit entry', style: t.textTheme.titleLarge),
          const SizedBox(height: 16),
          Center(
            child: TextButton(
              onPressed: _pickTime,
              child: Text(
                e.time,
                style: t.textTheme.displayMedium?.copyWith(
                  color: t.colorScheme.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Days', style: t.textTheme.labelLarge),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var d = 0; d < 7; d++)
                FilterChip(
                  label: Text(Weekdays.names[d]),
                  selected: Weekdays.has(e.days, d),
                  showCheckmark: false,
                  onSelected: (_) => setState(() => e = e.copyWith(days: Weekdays.toggle(e.days, d))),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              ActionChip(label: const Text('Weekdays'), onPressed: () => setState(() => e = e.copyWith(days: Weekdays.weekdays))),
              ActionChip(label: const Text('Every day'), onPressed: () => setState(() => e = e.copyWith(days: Weekdays.everyDay))),
            ],
          ),
          if (!valid)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Pick at least one day', style: TextStyle(color: t.colorScheme.error)),
            ),
          const SizedBox(height: 20),
          Text('Move to desk preset', style: t.textTheme.labelLarge),
          const SizedBox(height: 8),
          SegmentedButton<DeskKey>(
            showSelectedIcon: false,
            segments: [
              for (final k in DeskKey.presets)
                ButtonSegment(
                  value: k,
                  label: Column(
                    children: [
                      Text('${k.presetNumber}'),
                      if (widget.presetHeights[k] != null)
                        Text(formatHeight(widget.presetHeights[k]!), style: t.textTheme.labelSmall),
                    ],
                  ),
                ),
            ],
            selected: {e.key},
            onSelectionChanged: (v) => setState(() => e = e.copyWith(key: v.first)),
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              if (!widget.isNew)
                TextButton.icon(
                  onPressed: () => Navigator.pop(context, const _EditResult.delete()),
                  style: TextButton.styleFrom(foregroundColor: t.colorScheme.error),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete'),
                ),
              const Spacer(),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(context, _EditResult.save(e)) : null,
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
