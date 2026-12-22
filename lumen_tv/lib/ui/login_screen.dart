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
            color: _direct == direct ? Ui.accentWash : const Color(0x0DFFFFFF),
            borderRadius: BorderRadius.circular(Ui.rMd),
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
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.6),
            radius: 1.1,
            colors: [Color(0x332EC4B6), Color(0x00080B11)],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 460),
              padding: const EdgeInsets.fromLTRB(32, 30, 32, 32),
              decoration: BoxDecoration(
                color: Ui.panel.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(Ui.rXl + 4),
                border: Border.all(color: Ui.line),
                boxShadow: const [
                  BoxShadow(color: Color(0x80000000), blurRadius: 60, offset: Offset(0, 24))
                ],
              ),
              child: AutofillGroup(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Row(children: [
                    AppLogo(size: 44),
                    SizedBox(width: 14),
                    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Lumen TV', style: Ui.title),
                      Text('Sign in to start watching', style: Ui.caption),
                    ]),
                  ]),
                  const SizedBox(height: 28),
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
                      child: Text(_error!, style: const TextStyle(color: Ui.live)),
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
                            label: 'Sign in',
                            icon: Icons.arrow_forward_rounded,
                            primary: true,
                            onPressed: _submit),
                    if (_busy && _direct)
                      const Expanded(
                          child: Text('Loading the channel list…', style: TextStyle(color: muted))),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
