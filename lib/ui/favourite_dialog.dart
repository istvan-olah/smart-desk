import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state/settings.dart';

class FavouriteDialogResult {
  /// Sentinel returned when the user deletes the favourite.
  static const deleted = Favourite('__deleted__', 0);
}

/// Edit (or create) a favourite. Returns the new value, [FavouriteDialogResult.deleted], or null.
/// [range] is the desk's reachable range (its end stops, or 50–130 while unknown).
Future<Favourite?> showFavouriteDialog(
  BuildContext context, {
  required Favourite initial,
  HeightRange range = HeightRange.fallback,
  bool allowDelete = false,
}) {
  return showDialog<Favourite>(
    context: context,
    builder: (_) => _FavouriteDialog(initial: initial, range: range, allowDelete: allowDelete),
  );
}

class _FavouriteDialog extends StatefulWidget {
  const _FavouriteDialog({required this.initial, required this.range, required this.allowDelete});
  final Favourite initial;
  final HeightRange range;
  final bool allowDelete;

  @override
  State<_FavouriteDialog> createState() => _FavouriteDialogState();
}

class _FavouriteDialogState extends State<_FavouriteDialog> {
  late final _name = TextEditingController(text: widget.initial.name);
  late final _height = TextEditingController(text: formatHeight(widget.initial.height));
  late String _icon = widget.initial.icon;
  String? _heightError;

  @override
  void dispose() {
    _name.dispose();
    _height.dispose();
    super.dispose();
  }

  void _save() {
    final h = double.tryParse(_height.text.replaceAll(',', '.'));
    final range = widget.range;
    if (h == null || !range.contains(h)) {
      setState(() => _heightError = 'This desk reaches ${range.describe()}');
      return;
    }
    final target = range.snap(h);
    final name = _name.text.trim().isEmpty ? '${formatHeight(target)} cm' : _name.text.trim();
    Navigator.pop(context, Favourite(name, target, icon: _icon));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.allowDelete ? 'Edit favourite' : 'New favourite'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            autofocus: !widget.allowDelete,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Focus'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _height,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Height',
              suffixText: 'cm',
              errorText: _heightError,
              helperText: '${widget.range.describe()} · whole cm from 100 up',
            ),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 16),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              for (final e in Favourite.favouriteIcons.entries)
                ButtonSegment(value: e.key, icon: Icon(e.value), tooltip: e.key),
            ],
            selected: {_icon},
            onSelectionChanged: (v) => setState(() => _icon = v.first),
          ),
        ],
      ),
      actions: [
        if (widget.allowDelete)
          TextButton(
            onPressed: () => Navigator.pop(context, FavouriteDialogResult.deleted),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Delete'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
