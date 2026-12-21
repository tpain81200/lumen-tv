import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../app_state.dart';
import 'tv_widgets.dart';

/// Sign in to the Lumen TV server. The TV, phone and desktop apps also ask
/// which server, or can sign in straight to an Xtream provider instead
/// (nothing then goes through the Lumen TV server); the website is already on
/// the server.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  /// Filled in on first start if the app was built with
  /// `--dart-define=LUMEN_DEFAULT_SERVER=https://tv.example.com`.
  static const _defaultServer = String.fromEnvironment('LUMEN_DEFAULT_SERVER');

  late final _server = TextEditingController(
      text: AppScope.read(context).serverAddress.isEmpty
          ? _defaultServer
          : AppScope.read(context).serverAddress.replaceFirst(RegExp(r'/$'), ''));
  final _provider = TextEditingController();
  bool _direct = false;
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _provider.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final app = AppScope.read(context);
    final err = _direct
        ? await app.signInDirect(_provider.text.trim(), _user.text.trim(), _pass.text.trim())
        : await app.signIn(_user.text.trim(), _pass.text, address: _server.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  Widget _kind(String label, bool direct) => Expanded(
        child: Container(
          decoration: BoxDecoration(
            color: _direct == direct ? const Color(0x332EC4B6) : const Color(0x14FFFFFF),
            borderRadius: BorderRadius.circular(10),
          ),
          child: FocusTile(
            selected: _direct == direct,
            onSelect: () => setState(() {
              _direct = direct;
              _error = null;
            }),
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: _direct == direct ? FontWeight.w700 : FontWeight.w400)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: background,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: AutofillGroup(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Row(children: [
                  const AppLogo(size: 36),
                  SizedBox(width: 10),
                  Text('Lumen TV', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
                ]),
                const SizedBox(height: 24),
                if (!kIsWeb) ...[
                  Row(children: [
                    _kind('Lumen TV server', false),
                    const SizedBox(width: 8),
                    _kind('Xtream login', true),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                      _direct
                          ? 'Signs in straight to your IPTV provider. Nothing goes through '
                              'a Lumen TV server, and favourites stay on this device.'
                          : 'Signs in to a Lumen TV server, which fetches the channels for you.',
                      style: const TextStyle(color: muted)),
                  const SizedBox(height: 14),
                  if (_direct)
                    TvTextField(
                      key: const ValueKey('provider'),
                      controller: _provider,
                      label: 'Provider server address',
                      hint: 'http://example.com:8080',
                      keyboardType: TextInputType.url,
                    )
                  else
                    TvTextField(
                      key: const ValueKey('server'),
                      controller: _server,
                      label: 'Server address',
                      keyboardType: TextInputType.url,
                    ),
                  const SizedBox(height: 14),
                ],
                TvTextField(
                  controller: _user,
                  label: 'Username',
                  autofocus: true,
                  startEditing: pointerUi,
                  keyboardType: TextInputType.text,
                ),
                const SizedBox(height: 14),
                TvTextField(
                  controller: _pass,
                  label: 'Password',
                  obscure: true,
                  startEditing: pointerUi,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 14),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
                  ),
                Row(children: [
                  _busy
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 3)),
                        )
                      : TvButton(
                          label: 'Sign in', icon: Icons.login, primary: true, onPressed: _submit),
                  if (_busy && _direct)
                    const Expanded(
                        child: Text('Loading the channel list…', style: TextStyle(color: muted))),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
