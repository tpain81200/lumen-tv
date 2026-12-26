import 'package:flutter/material.dart';

import '../app_state.dart';
import 'tv_widgets.dart';

/// Asks for the viewer's own TMDB key. Only without a Lumen TV server: a
/// server has its own.
Future<void> showTmdbKeyDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _TmdbKeyDialog());

class _TmdbKeyDialog extends StatefulWidget {
  const _TmdbKeyDialog();

  @override
  State<_TmdbKeyDialog> createState() => _TmdbKeyDialogState();
}

class _TmdbKeyDialogState extends State<_TmdbKeyDialog> {
  final _key = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _set(String key) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await AppScope.read(context).local.setTmdbKey(key);
    if (!mounted) return;
    if (err == null) return Navigator.pop(context);
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final has = AppScope.read(context).local.tmdbKey.isNotEmpty;
    return Dialog(
      backgroundColor: surface,
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Pictures and popularity', style: Ui.heading),
              const SizedBox(height: 6),
              Text(
                  has
                      ? 'A TMDB key is set on this device. Enter another to replace it.'
                      : 'With a free key from themoviedb.org (Settings, then API), shows and films '
                          'get pictures and are sorted by popularity. Games get their pictures '
                          'without one. The key stays on this device.',
                  style: const TextStyle(color: muted)),
              const SizedBox(height: 14),
              TvTextField(
                controller: _key,
                label: 'TMDB API key',
                autofocus: true,
                startEditing: pointerUi,
                textInputAction: TextInputAction.done,
                onSubmitted: (v) => v.trim().isEmpty ? null : _set(v),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!, style: const TextStyle(color: Ui.live)),
                ),
              const SizedBox(height: 14),
              // On a row of its own, so Down from the key goes to it.
              TvButton(
                  label: _busy ? 'Checking…' : 'Save',
                  primary: true,
                  onPressed: () => _key.text.trim().isEmpty
                      ? setState(() => _error = 'Enter the key first.')
                      : _set(_key.text)),
              const SizedBox(height: 10),
              Wrap(spacing: 10, runSpacing: 10, children: [
                if (has) TvButton(label: 'Remove key', onPressed: () => _set('')),
                TvButton(label: 'Cancel', onPressed: () => Navigator.pop(context)),
              ]),
              const SizedBox(height: 12),
              const Text(
                  'This product uses the TMDB API but is not endorsed or certified by TMDB.',
                  style: Ui.caption),
            ],
          ),
        ),
      ),
    );
  }
}
