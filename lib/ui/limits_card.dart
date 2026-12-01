import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state/desk_controller.dart';

/// Shows the desk's end stops (`minHeight`/`maxHeight`) and lets the user edit or forget
/// them via `POST /api/limits` (API addendum §1).
class LimitsCard extends StatelessWidget {
  const LimitsCard({super.key, required this.controller});
  final DeskController controller;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = controller.state;
    final online = controller.connection == Connection.online && s != null;
    String value(double? h) => h == null ? 'not learned yet' : '${formatHeight(h)} cm';

    return Card(
      color: t.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _row(t, Icons.vertical_align_top, 'Top', value(s?.maxHeight)),
            _row(t, Icons.vertical_align_bottom, 'Bottom', value(s?.minHeight)),
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: Text(
                'Learned when the desk drives into an end stop. Reset them after the desk '
                'was re-calibrated or its end stops changed.',
                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: online ? () => _reset(context) : null, child: const Text('Reset')),
                TextButton(onPressed: online ? () => _edit(context) : null, child: const Text('Edit')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(ThemeData t, IconData icon, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Icon(icon, size: 20, color: t.colorScheme.onSurfaceVariant),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
        Padding(padding: const EdgeInsets.only(right: 8), child: Text(value)),
      ],
    ),
  );

  Future<void> _reset(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset desk limits?'),
        content: const Text(
          'The desk forgets its top and bottom limits. Until it learns them again (the next '
          'time a move reaches an end stop), the app allows any height from 50 to 130 cm.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reset')),
        ],
      ),
    );
    if (ok == true) await controller.setLimits(reset: true);
  }

  Future<void> _edit(BuildContext context) async {
    final s = controller.state;
    final result = await showDialog<({double? min, double? max})>(
      context: context,
      builder: (_) => _LimitsDialog(min: s?.minHeight, max: s?.maxHeight),
    );
    if (result == null) return;
    await controller.setLimits(
      min: result.min,
      max: result.max,
      forgetMin: result.min == null,
      forgetMax: result.max == null,
    );
  }
}

class _LimitsDialog extends StatefulWidget {
  const _LimitsDialog({this.min, this.max});
  final double? min;
  final double? max;

  @override
  State<_LimitsDialog> createState() => _LimitsDialogState();
}

class _LimitsDialogState extends State<_LimitsDialog> {
  late final _min = TextEditingController(text: widget.min == null ? '' : formatHeight(widget.min!));
  late final _max = TextEditingController(text: widget.max == null ? '' : formatHeight(widget.max!));
  String? _minError;
  String? _maxError;

  @override
  void dispose() {
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  /// Empty = forget (null). Returns false on invalid input.
  (bool, double?) _parse(String text) {
    final v = text.trim();
    if (v.isEmpty) return (true, null);
    final h = double.tryParse(v.replaceAll(',', '.'));
    if (h == null || h < kMinGotoHeight || h > kMaxGotoHeight) return (false, null);
    return (true, roundTargetHeight(h));
  }

  void _save() {
    final (minOk, min) = _parse(_min.text);
    final (maxOk, max) = _parse(_max.text);
    const rangeMsg = 'Enter 50–130 cm, or leave empty';
    setState(() {
      _minError = minOk ? null : rangeMsg;
      _maxError = maxOk ? null : rangeMsg;
      if (minOk && maxOk && min != null && max != null && min >= max) {
        _minError = 'Must be below the top limit';
      }
    });
    if (_minError != null || _maxError != null) return;
    Navigator.pop(context, (min: min, max: max));
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String label, String? error) => InputDecoration(
      labelText: label,
      suffixText: 'cm',
      hintText: 'not set',
      errorText: error,
    );
    return AlertDialog(
      title: const Text('Desk limits'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _max,
            autofocus: true,
            textInputAction: TextInputAction.next,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: deco('Top limit', _maxError),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _min,
            textInputAction: TextInputAction.done,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: deco('Bottom limit', _minError),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 12),
          Text(
            'Leave a field empty to forget that limit. From 100 cm up, limits are whole centimetres.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
