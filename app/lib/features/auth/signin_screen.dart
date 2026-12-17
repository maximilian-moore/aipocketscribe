import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/server_probe.dart';
import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'signin_controller.dart';

/// The first screen, and the only one before there is an account
/// (design brief §5.1).
///
/// The server address is the **first field**, above email and password, because
/// PocketScribe is self-hosted: there is no default server to fall back on, and
/// a good share of installs are reachable only on the owner's own network. It
/// is stored, so it is typed exactly once for the life of the install.
class SigninScreen extends ConsumerStatefulWidget {
  const SigninScreen({super.key, this.onSignedIn});

  final VoidCallback? onSignedIn;

  @override
  ConsumerState<SigninScreen> createState() => _SigninScreenState();
}

class _SigninScreenState extends ConsumerState<SigninScreen> {
  final _server = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _serverFocus = FocusNode();
  bool _createAccount = false;

  @override
  void initState() {
    super.initState();
    // The probe runs when the field loses focus rather than on every
    // keystroke: probing mid-typing would report "cannot reach" for every
    // prefix of a correct address.
    _serverFocus.addListener(() {
      if (!_serverFocus.hasFocus) {
        ref.read(signinControllerProvider.notifier).checkServer();
      }
    });
  }

  @override
  void dispose() {
    _server.dispose();
    _email.dispose();
    _password.dispose();
    _serverFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final ok = await ref
        .read(signinControllerProvider.notifier)
        .submit(
          email: _email.text,
          password: _password.text,
          createAccount: _createAccount,
        );
    if (ok) widget.onSignedIn?.call();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(signinControllerProvider);

    // The saved address arrives from the controller's restore(), which _Root
    // starts — this screen does not call it, or the server would be probed
    // twice on every launch. Copied in once, and never over something the user
    // has started typing.
    ref.listen<SigninState>(signinControllerProvider, (previous, next) {
      if (_server.text.isEmpty && next.serverText.isNotEmpty) {
        _server.text = next.serverText;
      }
    });
    if (_server.text.isEmpty && state.serverText.isNotEmpty) {
      _server.text = state.serverText;
    }

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: PsColors.card,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: PsShadows.lg,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _BrandMark(),
                      const SizedBox(height: 14),
                      Center(
                        child: Text(
                          'AI PocketScribe',
                          style: PsType.wordmark(size: 22),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Center(
                        child: Text(
                          'Your AI note taker',
                          style: PsType.body(color: PsColors.muted),
                        ),
                      ),
                      const SizedBox(height: 24),

                      _FieldLabel('Server address'),
                      TextField(
                        key: const Key('signin.server'),
                        controller: _server,
                        focusNode: _serverFocus,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          hintText: 'pocketscribe.local or 192.168.1.50:8000',
                        ),
                        onChanged: ref
                            .read(signinControllerProvider.notifier)
                            .serverTextChanged,
                        onSubmitted: (_) => ref
                            .read(signinControllerProvider.notifier)
                            .checkServer(),
                      ),
                      _ServerStatusLine(state: state),
                      if (state.isInsecure) const _InsecureWarning(),
                      if (state.certificate != null)
                        _CertificatePrompt(
                          state: state,
                          onAccept: ref
                              .read(signinControllerProvider.notifier)
                              .acceptCertificate,
                        ),

                      const SizedBox(height: 16),
                      _FieldLabel('Email'),
                      TextField(
                        key: const Key('signin.email'),
                        controller: _email,
                        autocorrect: false,
                        keyboardType: TextInputType.emailAddress,
                        textInputAction: TextInputAction.next,
                      ),

                      const SizedBox(height: 16),
                      _FieldLabel('Password'),
                      TextField(
                        key: const Key('signin.password'),
                        controller: _password,
                        obscureText: true,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _submit(),
                      ),

                      if (state.formError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            state.formError!,
                            key: const Key('signin.formError'),
                            style: PsType.sans(
                              size: 13,
                              color: PsColors.danger,
                            ),
                          ),
                        ),

                      const SizedBox(height: 20),
                      PsPrimaryButton(
                        label: state.submitting
                            ? (_createAccount
                                  ? 'Creating your account…'
                                  : 'Signing in…')
                            : (_createAccount ? 'Create account' : 'Sign in'),
                        expand: true,
                        onPressed: state.canSubmit ? _submit : null,
                      ),
                      const SizedBox(height: 10),
                      Center(
                        child: TextButton(
                          key: const Key('signin.toggleMode'),
                          onPressed: () =>
                              setState(() => _createAccount = !_createAccount),
                          child: Text(
                            _createAccount
                                ? 'I already have an account'
                                : 'Create an account',
                            style: PsType.sans(
                              size: 14,
                              color: PsColors.accent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: PsSizes.brandTile,
        height: PsSizes.brandTile,
        decoration: BoxDecoration(
          color: PsColors.ink,
          borderRadius: BorderRadius.circular(PsSizes.brandTileRadius),
        ),
        child: const Icon(Icons.mic_none, color: PsColors.onFill, size: 24),
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: PsType.label()),
  );
}

/// The line under the server field: checking / reachable / not reachable.
///
/// This is the whole reason the probe exists. Without it, an unreachable
/// server and a wrong password produce the same red text under the button, and
/// the user retypes their password all evening.
class _ServerStatusLine extends StatelessWidget {
  const _ServerStatusLine({required this.state});

  final SigninState state;

  @override
  Widget build(BuildContext context) {
    final error = state.serverError;
    if (error != null) {
      return _line(error, PsColors.danger, const Key('signin.serverError'));
    }
    final detail = state.probeDetail;
    if (detail == null) return const SizedBox(height: 6);

    final colour = switch (state.probe) {
      ProbeStatus.reachable => PsColors.ok,
      ProbeStatus.checking => PsColors.muted,
      ProbeStatus.unreachable => PsColors.danger,
      ProbeStatus.notPocketScribe => PsColors.danger,
      ProbeStatus.untrustedCertificate => PsColors.danger,
      ProbeStatus.idle => PsColors.muted,
    };
    return _line(detail, colour, const Key('signin.serverStatus'));
  }

  Widget _line(String text, Color colour, Key key) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      text,
      key: key,
      style: PsType.mono(size: 12, color: colour),
    ),
  );
}

/// Plain HTTP is allowed — refusing it would lock out the private-by-design LAN
/// deployment this product is for — but it never looks safe.
class _InsecureWarning extends StatelessWidget {
  const _InsecureWarning();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.lock_open, size: 14, color: PsColors.tintInk),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Unencrypted. Your password, recordings and transcripts travel in '
            'the clear on this network.',
            key: const Key('signin.insecureWarning'),
            style: PsType.mono(size: 12, color: PsColors.tintInk),
          ),
        ),
      ],
    ),
  );
}

/// Trust on first use, the way SSH does it: show what would be trusted, and
/// let the user compare it against their own server.
class _CertificatePrompt extends StatelessWidget {
  const _CertificatePrompt({required this.state, required this.onAccept});

  final SigninState state;
  final Future<void> Function() onAccept;

  @override
  Widget build(BuildContext context) {
    final cert = state.certificate!;
    return Container(
      key: const Key('signin.certificate'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PsColors.tint,
        borderRadius: BorderRadius.circular(PsRadii.input),
        border: Border.all(color: PsColors.dangerTint),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(cert.message, style: PsType.sans(size: 13)),
          const SizedBox(height: 8),
          SelectableText(
            cert.fingerprint,
            style: PsType.mono(size: 11, color: PsColors.chipInk),
          ),
          const SizedBox(height: 10),
          // A *changed* certificate gets no button. Offering one would train
          // people to click through the single case that indicates an attack.
          if (!cert.isChange)
            PsGhostButton(
              label: 'This matches my server — trust it',
              expand: true,
              onPressed: onAccept,
            ),
        ],
      ),
    );
  }
}
