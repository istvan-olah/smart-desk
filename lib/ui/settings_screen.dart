import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../api/discovery.dart';
import '../api/http_desk_api.dart';
import '../api/models.dart';
import '../state/desk_controller.dart';
import '../state/settings.dart';
import 'favourite_dialog.dart';
import 'limits_card.dart';
import 'widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});
  final DeskController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _address = TextEditingController(text: _displayAddress(c.settings.address));
  bool _busy = false;
  String? _result;

  DeskController get c => widget.controller;
  AppSettings get settings => c.settings;

  static String _displayAddress(String? url) => (url ?? '').replaceFirst('http://', '');

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final text = _address.text.trim();
    if (text.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => (_busy = true, _result = null));
    final url = HttpDeskApi.normalizeBaseUrl(text);
    final ok = await DeskDiscovery.probe(url, timeout: const Duration(seconds: 3));
    if (ok) await c.useAddress(url);
    if (mounted) setState(() => (_busy = false, _result = ok ? 'Connected' : 'No desk answered at $url'));
  }

  Future<void> _discover() async {
    setState(() => (_busy = true, _result = 'Searching…'));
    final url = await DeskDiscovery.find();
    if (url != null) {
      _address.text = _displayAddress(url);
      await c.useAddress(url);
    }
    if (mounted) setState(() => (_busy = false, _result = url == null ? 'No desk found on this network' : 'Found desk at $url'));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: Listenable.merge([c, settings]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [
            const SectionTitle('Desk address'),
            Card(
              color: t.colorScheme.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _address,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: 'Address',
                        hintText: 'desk.local or 192.168.1.20',
                        prefixText: 'http://',
                        border: const OutlineInputBorder(),
                        suffixIcon: _connectionIcon(t),
                      ),
                      onSubmitted: (_) => _connect(),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : _discover,
                            icon: const Icon(Icons.wifi_find),
                            label: const Text('Find'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton(onPressed: _busy ? null : _connect, child: const Text('Connect')),
                        ),
                      ],
                    ),
                    if (kDebugMode) ...[
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                setState(() => (_busy = true, _result = null));
                                final url = await DeskDiscovery.findMock();
                                if (url != null) {
                                  _address.text = _displayAddress(url);
                                  await c.useAddress(url);
                                }
                                if (mounted) {
                                  setState(() => (_busy = false, _result = url == null ? 'Mock server not running' : 'Connected to mock at $url'));
                                }
                              },
                        icon: const Icon(Icons.bug_report_outlined),
                        label: const Text('Use mock server'),
                      ),
                    ],
                    if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
                    if (_result != null && !_busy)
                      Padding(padding: const EdgeInsets.only(top: 8), child: Text(_result!, style: t.textTheme.bodySmall)),
                  ],
                ),
              ),
            ),
            SectionTitle(
              'Favourites',
              trailing: TextButton.icon(
                onPressed: () async {
                  final f = await showFavouriteDialog(
                    context,
                    initial: Favourite('', c.state?.height ?? c.range.min),
                    range: c.range,
                  );
                  if (f != null) await settings.setFavourites([...settings.favourites, f]);
                },
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add'),
              ),
            ),
            Card(
              color: t.colorScheme.surfaceContainerLow,
              clipBehavior: Clip.antiAlias,
              child: settings.favourites.isEmpty
                  ? const ListTile(title: Text('No favourites'))
                  : ReorderableListView(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      onReorderItem: (from, to) {
                        final list = List.of(settings.favourites);
                        final item = list.removeAt(from);
                        list.insert(to, item);
                        settings.setFavourites(list);
                      },
                      children: [
                        for (final (i, f) in settings.favourites.indexed)
                          ListTile(
                            key: ValueKey('$i-${f.name}'),
                            leading: Icon(f.iconData),
                            title: Text(f.name),
                            subtitle: c.range.contains(f.height)
                                ? Text('${formatHeight(f.height)} cm')
                                : Text(
                                    '${formatHeight(f.height)} cm · outside the desk range (${c.range.describe()})',
                                    style: TextStyle(color: t.colorScheme.error),
                                  ),
                            trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                            onTap: () async {
                              final r = await showFavouriteDialog(context, initial: f, range: c.range, allowDelete: true);
                              if (r == null) return;
                              final list = List.of(settings.favourites);
                              if (identical(r, FavouriteDialogResult.deleted)) {
                                list.removeAt(i);
                              } else {
                                list[i] = r;
                              }
                              await settings.setFavourites(list);
                            },
                          ),
                      ],
                    ),
            ),
            const SectionTitle('Desk memory presets'),
            Card(
              color: t.colorScheme.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Presets 1–4 are stored in the desk itself. The app learns their heights each time you use one from the app.\n'
                  'Don\'t use the M button on the keypad unless you mean to overwrite a preset.',
                  style: t.textTheme.bodyMedium,
                ),
              ),
            ),
            const SectionTitle('Desk height limits'),
            LimitsCard(controller: c),
            const SectionTitle('Diagnostics'),
            _diagnostics(t),
          ],
        ),
      ),
    );
  }

  Widget? _connectionIcon(ThemeData t) => switch (c.connection) {
    Connection.online => Icon(Icons.check_circle, color: t.colorScheme.primary),
    Connection.searching => null,
    _ => Icon(Icons.error_outline, color: t.colorScheme.error),
  };

  Widget _diagnostics(ThemeData t) {
    final s = c.state;
    String yes(bool b) => b ? 'yes' : 'no';
    final rows = <(String, String)>[
      ('Connection', c.connection.name),
      ('Address', settings.address ?? '—'),
      if (s != null) ...[
        ('Device time', s.time),
        ('Uptime', _uptime(s.uptime)),
        ('Display', s.displayOn ? '"${s.display}"' : 'asleep'),
        ('Last go-to', s.goto.isEmpty ? '—' : s.goto),
        ('Bridge / relay', '${yes(s.bridge)} / ${yes(s.relay)}'),
        ('Box / keypad link', '${yes(s.boxOk)} / ${yes(s.keypadOk)}'),
        ('WiFi signal', '${s.rssi} dBm'),
        ('Free memory', '${(s.heap / 1024).toStringAsFixed(0)} KB'),
      ],
    ];
    return Card(
      color: t.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          children: [
            for (final (k, v) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(child: Text(k, style: TextStyle(color: t.colorScheme.onSurfaceVariant))),
                    Flexible(child: Text(v, textAlign: TextAlign.right)),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(onPressed: c.refresh, icon: const Icon(Icons.refresh), label: const Text('Refresh')),
            ),
          ],
        ),
      ),
    );
  }

  static String _uptime(int s) {
    final d = s ~/ 86400, h = (s ~/ 3600) % 24, m = (s ~/ 60) % 60;
    if (d > 0) return '${d}d ${h}h ${m}m';
    if (h > 0) return '${h}h ${m}m';
    return '${m}m ${s % 60}s';
  }
}
