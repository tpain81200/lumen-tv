import 'package:flutter/material.dart';

import '../app_state.dart';
import 'tv_widgets.dart';

const _addId = '__add';

/// Dialog listing the IPTV services set up on the server. Picking one
/// switches every device to it (the server watches one service at a time).
/// "Add a service" opens a form; services added that way can be removed
/// (hold OK, or the bin button with a mouse).
Future<void> showServicePicker(BuildContext context) async {
  final app = AppScope.read(context);
  final picked = await showDialog<String>(
    context: context,
    builder: (context) {
      final app = AppScope.of(context);
      final services = app.services;
      final screen = MediaQuery.sizeOf(context);
      return Dialog(
        backgroundColor: surface,
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: screen.width < 492 ? screen.width - 32 : 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 18, 20, 2),
                child:
                    Text('TV service', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                    'Switches every device. Each service keeps its own favourites.'
                    '${pointerUi ? '' : ' Hold OK on an added service to remove it.'}',
                    style: const TextStyle(color: muted)),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(8),
                  children: [
                    for (final (id, name) in services)
                      _ServiceTile(
                        id: id,
                        name: name,
                        active: id == app.serviceId,
                        removable: app.isCustomService(id),
                        onPick: () => Navigator.of(context).pop(id),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: FocusTile(
                        autofocus: services.isEmpty,
                        onSelect: () => Navigator.of(context).pop(_addId),
                        child: const Row(children: [
                          Icon(Icons.add, size: 20, color: accent),
                          SizedBox(width: 12),
                          Text('Add a service', style: TextStyle(fontSize: 16, color: accent)),
                        ]),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (picked == null || !context.mounted) return;
  if (picked == _addId) {
    await showAddServiceDialog(context);
    return;
  }
  final err = await app.switchService(picked);
  if (err != null && context.mounted) _snack(context, 'Could not switch service: $err');
}

void _snack(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));

class _ServiceTile extends StatelessWidget {
  final String id;
  final String name;
  final bool active;
  final bool removable;
  final VoidCallback onPick;

  const _ServiceTile({
    required this.id,
    required this.name,
    required this.active,
    required this.removable,
    required this.onPick,
  });

  Future<void> _remove(BuildContext context) async {
    final app = AppScope.read(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: surface,
        title: Text('Remove $name?'),
        content: const Text('Its login and favourites are deleted from the server.'),
        actions: [
          TvButton(
              label: 'Cancel', autofocus: true, onPressed: () => Navigator.pop(context, false)),
          TvButton(
              label: 'Remove',
              icon: Icons.delete_outline,
              onPressed: () => Navigator.pop(context, true)),
        ],
      ),
    );
    if (sure != true) return;
    final err = await app.removeService(id);
    if (context.mounted) _snack(context, err == null ? '$name removed.' : 'Could not remove: $err');
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: FocusTile(
        autofocus: active,
        selected: active,
        onSelect: onPick,
        onLongSelect: removable ? () => _remove(context) : null,
        child: Row(children: [
          Icon(active ? Icons.check_circle : Icons.live_tv,
              size: 20, color: active ? accent : muted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 16, fontWeight: active ? FontWeight.w700 : FontWeight.w400)),
          ),
          if (removable && pointerUi)
            PointerIconButton(Icons.delete_outline,
                tooltip: 'Remove service',
                color: muted,
                size: 20,
                onPressed: () => _remove(context)),
        ]),
      ),
    );
  }
}

/// Form for a new service: an Xtream login (what most providers send:
/// server address, username, password) or a playlist link.
Future<void> showAddServiceDialog(BuildContext context) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _AddServiceDialog(),
    );

class _AddServiceDialog extends StatefulWidget {
  const _AddServiceDialog();

  @override
  State<_AddServiceDialog> createState() => _AddServiceDialogState();
}

class _AddServiceDialogState extends State<_AddServiceDialog> {
  bool _login = true;
  bool _busy = false;
  String? _error;
  final _name = TextEditingController();
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _url = TextEditingController();
  final _epg = TextEditingController();

  @override
  void dispose() {
    for (final c in [_name, _server, _user, _pass, _url, _epg]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final fields = <String, String>{
      'name': _name.text.trim(),
      if (_login) ...{
        'xtreamServer': _server.text.trim(),
        'xtreamUser': _user.text.trim(),
        'xtreamPass': _pass.text.trim(),
      } else ...{
        'playlistUrl': _url.text.trim(),
        'epgUrl': _epg.text.trim(),
      },
    };
    if (fields['name']!.isEmpty) {
      setState(() => _error = 'Give the service a name.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await AppScope.read(context).addService(fields);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
      _snack(context, 'Added ${fields['name']} and switched to it.');
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  Widget _kind(String label, bool login) => Expanded(
        child: Container(
          decoration: BoxDecoration(
            color: _login == login ? const Color(0x332EC4B6) : const Color(0x14FFFFFF),
            borderRadius: BorderRadius.circular(10),
          ),
          child: FocusTile(
            selected: _login == login,
            onSelect: () => setState(() {
              _login = login;
              _error = null;
            }),
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: _login == login ? FontWeight.w700 : FontWeight.w400)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    const gap = SizedBox(height: 12);
    return Dialog(
      backgroundColor: surface,
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
        width: screen.width < 532 ? screen.width - 32 : 500,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Add a service',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text(
                  'The server checks the service works (through the VPN) before saving it. '
                  'Logins are kept on the server only.',
                  style: TextStyle(color: muted)),
              const SizedBox(height: 14),
              TvTextField(
                controller: _name,
                label: 'Name (e.g. the provider)',
                autofocus: true,
                startEditing: pointerUi,
              ),
              gap,
              Row(children: [
                _kind('Login', true),
                const SizedBox(width: 8),
                _kind('Playlist link', false),
              ]),
              gap,
              if (_login) ...[
                TvTextField(
                  controller: _server,
                  label: 'Server address',
                  hint: 'http://example.com:8080',
                  keyboardType: TextInputType.url,
                ),
                gap,
                TvTextField(controller: _user, label: 'Username'),
                gap,
                TvTextField(
                  controller: _pass,
                  label: 'Password',
                  obscure: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                ),
              ] else ...[
                TvTextField(
                  controller: _url,
                  label: 'Playlist link (M3U)',
                  hint: 'https://…/playlist.m3u',
                  keyboardType: TextInputType.url,
                ),
                gap,
                TvTextField(
                  controller: _epg,
                  label: 'Guide link (optional)',
                  hint: 'https://…/guide.xml.gz',
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                ),
              ],
              if (_error != null) ...[
                gap,
                Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              ],
              const SizedBox(height: 16),
              Row(children: [
                if (_busy) ...[
                  const SizedBox(
                      width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)),
                  const SizedBox(width: 12),
                  const Expanded(
                      child: Text('Checking the service… this can take a minute.',
                          style: TextStyle(color: muted))),
                ] else ...[
                  TvButton(label: 'Add', icon: Icons.add, primary: true, onPressed: _submit),
                  const SizedBox(width: 10),
                  TvButton(label: 'Cancel', onPressed: () => Navigator.of(context).pop()),
                ],
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
