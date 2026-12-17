import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/device_api.dart';
import '../../api/todos_api.dart';
import '../../api/failures.dart';
import '../../api/server_url.dart';
import '../../api/connection_check.dart';
import '../../audio/mic_check.dart';
import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';

const _appVersion = String.fromEnvironment(
  'PS_APP_VERSION',
  defaultValue: '0.1.0+1',
);
const _gitSha = String.fromEnvironment('PS_GIT_SHA');

String _buildVersionLabel() => _gitSha.isEmpty
    ? 'AI PocketScribe · Version $_appVersion'
    : 'AI PocketScribe · Version $_appVersion ($_gitSha)';

/// Device & account (MA-16).
///
/// The server address is editable **here** because home servers move: a new
/// router, a DDNS change, a switch from a LAN address to a tunnel. Changing it
/// is not a settings tweak — it ends the session and selects that origin's own
/// device token, because a token issued by one server means nothing to another
/// and carrying one across is how a phone ends up presenting a stranger's
/// credential.
class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.email,
    required this.origin,
    required this.devices,
    required this.pendingCount,
    this.simpleControls = false,
    this.onSimpleControlsChanged,
    this.captureDiagnostics = false,
    this.onCaptureDiagnosticsChanged,
    this.onMicCheck,
    this.onConnectionCheck,
    this.onChangeServer,
    this.pendingCancellationCount,
    this.onSignOut,
    this.onClose,
    this.categoriesApi,
    this.onChangePassword,
    this.onOpenExternalUrl,
  });

  final String email;
  final String origin;

  /// Loaded by the caller, so this screen has no opinion about when to fetch.
  final Future<List<PsDevice>> Function() devices;

  /// How many recordings have not reached the server. Signing out destroys
  /// them, so the number has to be known before the question is asked.
  final Future<int> Function() pendingCount;

  /// Whether the tap-only recording controls are switched on (MA-17).
  final bool simpleControls;

  final void Function(bool value)? onSimpleControlsChanged;

  /// Whether the capture diagnostics line is switched on (MA-24).
  final bool captureDiagnostics;

  final void Function(bool value)? onCaptureDiagnosticsChanged;

  /// Runs the native microphone check. Null hides the card entirely, which is
  /// what a platform without one should show rather than a button that fails.
  final MicCheckRunner? onMicCheck;

  /// Runs the connection check (MA-27). Null hides the card, the same way.
  final Future<CheckReport> Function()? onConnectionCheck;

  final Future<int> Function()? pendingCancellationCount;
  final Future<void> Function(String origin)? onChangeServer;

  /// Runs the wipe. Returns anything that could not be done.
  final Future<List<String>> Function()? onSignOut;

  final VoidCallback? onClose;

  /// Categories live on this screen (BL-013). Null hides the card, which is
  /// how a test that is not about categories stays about what it was about.
  final TodoCategoryApi? categoriesApi;

  /// `POST /api/account/password`. Null still shows the card; submit explains
  /// that the server could not be reached.
  final Future<void> Function({
    required String currentPassword,
    required String newPassword,
  })?
  onChangePassword;

  /// Opens [origin] in the system browser. False means the open failed.
  final Future<bool> Function(String url)? onOpenExternalUrl;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  late final TextEditingController _server = TextEditingController(
    text: widget.origin,
  );
  final TextEditingController _currentPassword = TextEditingController();
  final TextEditingController _newPassword = TextEditingController();
  final TextEditingController _confirmPassword = TextEditingController();
  String? _passwordError;
  String? _passwordSuccess;
  bool _passwordBusy = false;
  List<PsDevice>? _devices;
  Object? _devicesError;
  bool _busy = false;
  String? _serverError;

  /// Held locally so the switch moves under the finger. The owner is told, and
  /// the owner persists it; nothing here waits on that to redraw.
  late bool _simple = widget.simpleControls;
  late bool _diagnostics = widget.captureDiagnostics;

  /// The last microphone check, and whether one is running.
  MicCheckReport? _micReport;
  bool _micChecking = false;

  /// The last connection check, and whether one is running.
  CheckReport? _connectionReport;
  bool _connectionChecking = false;

  @override
  void initState() {
    super.initState();
    _loadDevices();
  }

  @override
  void dispose() {
    _server.dispose();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _loadDevices() async {
    try {
      final devices = await widget.devices();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _devicesError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _devicesError = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final insecure = isInsecureOrigin(widget.origin);

    return Scaffold(
      backgroundColor: PsColors.paper,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Row(
              children: [
                IconButton(
                  key: const Key('account.close'),
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.arrow_back, color: PsColors.muted),
                ),
                Text('Device & account', style: PsType.heading(22)),
              ],
            ),
            const SizedBox(height: 12),
            _Card(
              children: [
                Text(
                  'signed in as',
                  style: PsType.mono(size: 11, color: PsColors.muted),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.email,
                  key: const Key('account.email'),
                  style: PsType.body(),
                ),
              ],
            ),
            if (widget.categoriesApi != null) ...[
              const SizedBox(height: 14),
              _CategoriesCard(api: widget.categoriesApi!),
            ],
            const SizedBox(height: 14),
            _serverCard(insecure),
            const SizedBox(height: 14),
            _recordingCard(context),
            const SizedBox(height: 14),
            _connectionCheckCard(),
            const SizedBox(height: 12),
            _micCheckCard(),
            const SizedBox(height: 14),
            _devicesCard(),
            const SizedBox(height: 14),
            _passwordCard(),
            const SizedBox(height: 14),
            _webCard(),
            const SizedBox(height: 22),
            PsDangerButton(
              key: const Key('account.signOut'),
              label: 'Sign out',
              expand: true,
              onPressed: _busy ? null : _signOut,
            ),
            const SizedBox(height: 8),
            Text(
              'Signing out un-pairs this phone and deletes everything it '
              'holds: notes, to-dos and any audio not yet uploaded.',
              style: PsType.mono(size: 11, color: PsColors.muted),
            ),
            const SizedBox(height: 16),
            Text(
              _buildVersionLabel(),
              key: const Key('account.version'),
              style: PsType.mono(size: 11, color: PsColors.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _passwordCard() {
    return _Card(
      children: [
        Text('Change password', key: const Key('account.passwordCard')),
        const SizedBox(height: 8),
        TextField(
          key: const Key('account.password.current'),
          controller: _currentPassword,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Current password'),
          onChanged: (_) => setState(() {
            _passwordError = null;
            _passwordSuccess = null;
          }),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('account.password.new'),
          controller: _newPassword,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'New password'),
          onChanged: (_) => setState(() {
            _passwordError = null;
            _passwordSuccess = null;
          }),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('account.password.confirm'),
          controller: _confirmPassword,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Confirm new password'),
          onChanged: (_) => setState(() {
            _passwordError = null;
            _passwordSuccess = null;
          }),
        ),
        if (_passwordError != null) ...[
          const SizedBox(height: 8),
          Text(
            _passwordError!,
            key: const Key('account.password.error'),
            style: PsType.body(color: PsColors.danger),
          ),
        ],
        if (_passwordSuccess != null) ...[
          const SizedBox(height: 8),
          Text(
            _passwordSuccess!,
            key: const Key('account.password.success'),
            style: PsType.body(color: PsColors.ok),
          ),
        ],
        const SizedBox(height: 12),
        PsPrimaryButton(
          key: const Key('account.password.submit'),
          label: 'Update password',
          expand: true,
          onPressed: _passwordBusy ? null : _submitPassword,
        ),
      ],
    );
  }

  Future<void> _submitPassword() async {
    final current = _currentPassword.text;
    final next = _newPassword.text;
    final confirm = _confirmPassword.text;
    if (current.isEmpty) {
      setState(() {
        _passwordError = 'Enter your current password.';
        _passwordSuccess = null;
      });
      return;
    }
    if (next.length < 10) {
      setState(() {
        _passwordError = 'New password must be at least 10 characters.';
        _passwordSuccess = null;
      });
      return;
    }
    if (next != confirm) {
      setState(() {
        _passwordError = 'New password and confirmation do not match.';
        _passwordSuccess = null;
      });
      return;
    }
    final change = widget.onChangePassword;
    if (change == null) {
      setState(() {
        _passwordError = 'Cannot reach the server right now.';
        _passwordSuccess = null;
      });
      return;
    }
    setState(() {
      _passwordBusy = true;
      _passwordError = null;
      _passwordSuccess = null;
    });
    try {
      await change(currentPassword: current, newPassword: next);
      if (!mounted) return;
      _currentPassword.clear();
      _newPassword.clear();
      _confirmPassword.clear();
      setState(() {
        _passwordBusy = false;
        _passwordSuccess = 'Password updated — other browsers were signed out';
      });
    } catch (error) {
      if (!mounted) return;
      final message = error is ApiFailure
          ? error.message
          : 'Could not change the password. Try again.';
      setState(() {
        _passwordBusy = false;
        _passwordError = message;
      });
    }
  }

  Widget _webCard() {
    return _Card(
      children: [
        Text('Web dashboard', key: const Key('account.webCard')),
        const SizedBox(height: 6),
        Text(
          'Pairing another device, such as a hardware recorder, and setting '
          'up an AI agent or MCP integration (API keys) are done in the web '
          'interface.',
          style: PsType.body(color: PsColors.muted),
        ),
        const SizedBox(height: 8),
        Text(
          widget.origin,
          key: const Key('account.webOrigin'),
          style: PsType.mono(size: 13),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PsPrimaryButton(
              key: const Key('account.openWeb'),
              label: 'Open in browser',
              onPressed: _openWeb,
            ),
            PsGhostButton(
              key: const Key('account.copyWeb'),
              label: 'Copy link',
              onPressed: _copyWeb,
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openWeb() async {
    final opener = widget.onOpenExternalUrl;
    final opened = opener == null ? false : await opener(widget.origin);
    if (!mounted || opened) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Could not open the browser. Use Copy link instead.'),
      ),
    );
  }

  Future<void> _copyWeb() async {
    await Clipboard.setData(ClipboardData(text: widget.origin));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  /// The gesture alternative (MA-17).
  ///
  /// Press-and-hold plus slide-to-cancel fails WCAG 2.5.1 and 2.5.7, so this
  /// is not a preference in the sense that skipping it would leave the app
  /// merely less convenient — for a screen reader user it is the only way in.
  /// Which is why it is forced on when one is running, and the switch says so
  /// rather than sitting there apparently disobeying them.
  Widget _recordingCard(BuildContext context) {
    final forced = MediaQuery.accessibleNavigationOf(context);
    return _Card(
      children: [
        Text(
          'recording controls',
          style: PsType.mono(size: 11, color: PsColors.muted),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Simple recording controls', style: PsType.body()),
                  const SizedBox(height: 2),
                  Text(
                    forced
                        ? 'on automatically while a screen reader is running'
                        : 'tap to start and tap to stop, instead of holding '
                              'the button down',
                    key: const Key('account.simpleControlsNote'),
                    style: PsType.mono(size: 11, color: PsColors.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Semantics(
              label: 'Simple recording controls',
              child: Switch.adaptive(
                key: const Key('account.simpleControls'),
                value: forced || _simple,
                onChanged: forced
                    ? null
                    : (value) {
                        setState(() => _simple = value);
                        widget.onSimpleControlsChanged?.call(value);
                      },
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Capture diagnostics', style: PsType.body()),
                  const SizedBox(height: 2),
                  Text(
                    'shows what the microphone is delivering while you '
                    'record · turn this on before reporting a recording that '
                    'came back empty',
                    key: const Key('account.diagnosticsNote'),
                    style: PsType.mono(size: 11, color: PsColors.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Semantics(
              label: 'Capture diagnostics',
              child: Switch.adaptive(
                key: const Key('account.captureDiagnostics'),
                value: _diagnostics,
                onChanged: (value) {
                  setState(() => _diagnostics = value);
                  widget.onCaptureDiagnosticsChanged?.call(value);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The connection check (MA-27).
  ///
  /// Sits directly under the server card, because that is where somebody looks
  /// when nothing is uploading, and the first thing it asks about is the
  /// address in the field above it.
  Widget _connectionCheckCard() {
    final run = widget.onConnectionCheck;
    if (run == null) return const SizedBox.shrink();
    final report = _connectionReport;

    return _Card(
      children: [
        Text('connection', style: PsType.mono(size: 11, color: PsColors.muted)),
        const SizedBox(height: 4),
        Text(
          'Asks the server four questions, in the order the upload path '
          'depends on them, and sends one real chunk of audio to prove the '
          'whole round trip. Use it when recordings stay queued.',
          style: PsType.mono(size: 11, color: PsColors.muted),
        ),
        const SizedBox(height: 10),
        PsGhostButton(
          key: const Key('account.connectionCheck'),
          label: _connectionChecking ? 'Checking…' : 'Run connection check',
          expand: true,
          onPressed: _connectionChecking ? null : _runConnectionCheck,
        ),
        if (report != null) ...[
          const SizedBox(height: 12),
          for (final step in report.steps) _connectionStep(step),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: PsColors.chipBg,
              borderRadius: BorderRadius.circular(PsRadii.card),
            ),
            child: Text(
              report.asText,
              key: const Key('account.connectionReport'),
              style: PsType.mono(size: 11, color: PsColors.chipInk),
            ),
          ),
          const SizedBox(height: 8),
          PsGhostButton(
            key: const Key('account.connectionCopy'),
            label: 'Copy report',
            expand: true,
            onPressed: () => _copyConnectionReport(report),
          ),
        ],
      ],
    );
  }

  Widget _connectionStep(CheckStep step) {
    final (icon, colour) = switch (step.outcome) {
      CheckOutcome.pass => (Icons.check_circle_outline, PsColors.ok),
      CheckOutcome.fail => (Icons.error_outline, PsColors.danger),
      CheckOutcome.skipped => (Icons.remove_circle_outline, PsColors.muted2),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: colour),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(step.name, style: PsType.body(color: colour)),
                Text(
                  step.detail,
                  key: Key('account.connectionStep.${step.name}'),
                  style: PsType.mono(size: 11, color: PsColors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _runConnectionCheck() async {
    final run = widget.onConnectionCheck;
    if (run == null) return;
    setState(() {
      _connectionChecking = true;
      _connectionReport = null;
    });
    CheckReport? report;
    try {
      report = await run();
    } catch (e) {
      // The check exists to replace "it didn't work" with an answer, so it
      // must not become a button that produces nothing.
      report = CheckReport(widget.origin, [
        CheckStep('The check ran', CheckOutcome.fail, '$e'),
      ]);
    } finally {
      if (mounted) {
        setState(() {
          _connectionChecking = false;
          _connectionReport = report;
        });
      }
    }
  }

  Future<void> _copyConnectionReport(CheckReport report) async {
    await Clipboard.setData(ClipboardData(text: report.asText));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Report copied.')));
  }

  /// The microphone check, and the reason this screen has one.
  ///
  /// Recording failed on a real phone for weeks while every test agreed it
  /// worked, because the app could not tell a muted microphone from a
  /// Bluetooth accessory from a broken audio plugin — it only knew that
  /// nothing arrived. This opens the microphone natively, without any of the
  /// app's own audio code in the way, and says which of those it is.
  Widget _micCheckCard() {
    final run = widget.onMicCheck;
    if (run == null) return const SizedBox.shrink();
    final report = _micReport;

    return _Card(
      children: [
        Text('microphone', style: PsType.mono(size: 11, color: PsColors.muted)),
        const SizedBox(height: 4),
        Text(
          'Opens the microphone directly and listens for two seconds. Use it '
          'when a recording comes back empty — it says whether the phone is '
          'delivering any audio at all.',
          style: PsType.mono(size: 11, color: PsColors.muted),
        ),
        const SizedBox(height: 10),
        PsGhostButton(
          key: const Key('account.micCheck'),
          label: _micChecking ? 'Listening…' : 'Run microphone check',
          expand: true,
          onPressed: _micChecking ? null : _runMicCheck,
        ),
        if (report != null) ...[
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                report.heardAudio ? Icons.check_circle_outline : Icons.mic_off,
                size: 16,
                color: report.heardAudio ? PsColors.ok : PsColors.danger,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  report.verdict,
                  key: const Key('account.micCheckVerdict'),
                  style: PsType.body(
                    color: report.heardAudio ? PsColors.ok : PsColors.danger,
                  ),
                ),
              ),
            ],
          ),
          // Said only when it is both true and useful: a silent capture with a
          // Bluetooth input present has one very likely cause, and it is one
          // the user can rule out without touching a setting.
          if (!report.heardAudio && report.hasBluetoothInput) ...[
            const SizedBox(height: 6),
            Text(
              'A Bluetooth accessory is offering itself as a microphone. Turn '
              'Bluetooth off and run this again.',
              key: const Key('account.micCheckBluetooth'),
              style: PsType.mono(size: 11, color: PsColors.tintInk),
            ),
          ],
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: PsColors.chipBg,
              borderRadius: BorderRadius.circular(PsRadii.card),
            ),
            child: Text(
              report.asText,
              key: const Key('account.micCheckReport'),
              style: PsType.mono(size: 11, color: PsColors.chipInk),
            ),
          ),
          const SizedBox(height: 8),
          PsGhostButton(
            key: const Key('account.micCheckCopy'),
            label: 'Copy report',
            expand: true,
            onPressed: () => _copyMicReport(report),
          ),
        ],
      ],
    );
  }

  Future<void> _runMicCheck() async {
    final run = widget.onMicCheck;
    if (run == null) return;
    setState(() {
      _micChecking = true;
      _micReport = null;
    });
    MicCheckReport report;
    try {
      report = await run();
    } catch (e) {
      // A diagnostic that throws tells the user less than one that says what
      // went wrong, so the failure becomes the finding.
      report = MicCheckReport({'error': '$e'});
    }
    if (!mounted) return;
    setState(() {
      _micChecking = false;
      _micReport = report;
    });
  }

  Future<void> _copyMicReport(MicCheckReport report) async {
    await Clipboard.setData(ClipboardData(text: report.asText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Report copied.',
          style: PsType.body(color: PsColors.onFill),
        ),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _serverCard(bool insecure) {
    return _Card(
      children: [
        Text(
          'your server',
          style: PsType.mono(size: 11, color: PsColors.muted),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('account.serverField'),
          controller: _server,
          keyboardType: TextInputType.url,
          autocorrect: false,
          style: PsType.mono(size: 13),
          decoration: const InputDecoration(isDense: true),
        ),
        const SizedBox(height: 8),
        // Said on the screen where the address is set, not buried in a
        // one-time warning at sign-in: an http:// server never looks safe.
        Row(
          children: [
            Icon(
              insecure ? Icons.lock_open : Icons.lock_outline,
              size: 15,
              color: insecure ? PsColors.danger : PsColors.ok,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                insecure
                    ? 'unencrypted · anything on the network between this '
                          'phone and the server can read your recordings'
                    : 'encrypted',
                key: const Key('account.insecureMarker'),
                style: PsType.mono(
                  size: 11,
                  color: insecure ? PsColors.danger : PsColors.muted,
                ),
              ),
            ),
          ],
        ),
        if (_serverError != null) ...[
          const SizedBox(height: 8),
          Text(
            _serverError!,
            key: const Key('account.serverError'),
            style: PsType.body(color: PsColors.danger),
          ),
        ],
        const SizedBox(height: 12),
        PsDefaultButton(
          key: const Key('account.changeServer'),
          label: 'Change server',
          onPressed: _busy ? null : _changeServer,
        ),
      ],
    );
  }

  Widget _devicesCard() {
    final devices = _devices;
    return _Card(
      children: [
        Text(
          'paired devices',
          style: PsType.mono(size: 11, color: PsColors.muted),
        ),
        const SizedBox(height: 10),
        if (_devicesError != null)
          Text(
            'Could not load the device list.',
            key: const Key('account.devicesError'),
            style: PsType.body(color: PsColors.muted),
          )
        else if (devices == null)
          const SizedBox.shrink()
        else if (devices.isEmpty)
          Text(
            'Nothing paired yet. An ESP32 pairs from its own setup screen.',
            key: const Key('account.noDevices'),
            style: PsType.body(color: PsColors.muted),
          )
        else
          for (final device in devices)
            Padding(
              key: Key('account.device.${device.id}'),
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          device.name.isEmpty ? 'Unnamed device' : device.name,
                          style: PsType.body(
                            color: device.revoked
                                ? PsColors.muted2
                                : PsColors.ink,
                          ),
                        ),
                        Text(
                          [
                            if (device.revoked) 'revoked',
                            '${device.recordingsIngested} recordings',
                          ].join(' · '),
                          style: PsType.mono(size: 11, color: PsColors.muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Future<void> _changeServer() async {
    final String parsed;
    try {
      parsed = normaliseOrigin(_server.text);
    } on FormatException catch (e) {
      // Its message is already written for a person and goes straight under
      // the field — the same text MA-02 shows at sign-in, so the address is
      // judged the same way in both places.
      setState(() => _serverError = e.message);
      return;
    }
    if (parsed == widget.origin) {
      setState(() => _serverError = null);
      return;
    }

    // Counted before the question is asked, because the answer changes what
    // the question is. Queued recordings were made for *this* server: they
    // cannot follow the phone to another one, and they exist nowhere else.
    // Somebody who is told the number can decide to wait for them to upload
    // instead — which is the whole point of asking rather than acting.
    final pending = await widget.pendingCount();
    final pendingDeletions = await widget.pendingCancellationCount?.call() ?? 0;
    if (!mounted) return;

    final confirmed = await _confirm(
      title: 'Point this phone at $parsed?',
      body:
          (pending > 0
              ? '$pending recording${pending == 1 ? '' : 's'} '
                    '${pending == 1 ? 'has' : 'have'} not reached '
                    '${_hostOf(widget.origin)} yet. Changing server deletes '
                    '${pending == 1 ? 'it' : 'them'} from this phone — '
                    '${pending == 1 ? 'it belongs' : 'they belong'} to the old '
                    'server and cannot be sent to the new one.\n\nStay here and '
                    'wait for the upload to finish if you want to keep '
                    '${pending == 1 ? 'it' : 'them'}.\n\nYou will also be signed '
                    'out and asked to sign in there.'
              : 'You will be signed out and asked to sign in there. This phone '
                    'pairs with each server separately, so it will register again.') +
          _pendingDeletionNotice(pendingDeletions),
      confirmLabel: pending > 0 ? 'Change server and delete' : 'Change server',
      danger: pending > 0,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _busy = true;
      _serverError = null;
    });
    try {
      await widget.onChangeServer?.call(parsed);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _serverError = e is ApiFailure ? e.message : 'Could not switch.';
      });
    }
  }

  static String _pendingDeletionNotice(int count) => count == 0
      ? ''
      : '\n\nThe server has yet to confirm $count recording deletion'
            '${count == 1 ? '' : 's'}. This phone stops retrying them when '
            'you leave. To finish those deletions, stay signed in and reconnect.';

  Future<void> _signOut() async {
    final pending = await widget.pendingCount();
    final pendingDeletions = await widget.pendingCancellationCount?.call() ?? 0;
    if (!mounted) return;

    final confirmed = await _confirm(
      title: pending > 0
          ? 'Sign out and lose $pending recording'
                '${pending == 1 ? '' : 's'}?'
          : 'Sign out?',
      body:
          (pending > 0
              // Named and counted, because "some data may be lost" is a sentence
              // people click through. These are recordings that exist nowhere else.
              ? '$pending recording${pending == 1 ? ' has' : 's have'} not '
                    'reached your server yet. Signing out deletes '
                    '${pending == 1 ? 'it' : 'them'} from this phone, and '
                    '${pending == 1 ? 'it is' : 'they are'} not stored anywhere '
                    'else.'
              : 'This phone will be un-paired and everything it holds deleted.') +
          _pendingDeletionNotice(pendingDeletions),
      confirmLabel: 'Sign out',
      danger: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    final problems = await widget.onSignOut?.call() ?? const <String>[];
    if (!mounted) return;
    setState(() => _busy = false);
    if (problems.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            problems.first,
            style: PsType.body(color: PsColors.onFill),
          ),
          backgroundColor: PsColors.ink,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
    bool danger = false,
  }) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('account.confirm'),
        backgroundColor: PsColors.card,
        title: Text(title, style: PsType.heading(19)),
        content: Text(body, style: PsType.body(color: PsColors.muted)),
        actions: [
          TextButton(
            key: const Key('account.confirm.cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Cancel', style: PsType.body(color: PsColors.muted)),
          ),
          TextButton(
            key: const Key('account.confirm.ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              confirmLabel,
              style: PsType.body(
                color: danger ? PsColors.danger : PsColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
    return answer ?? false;
  }
}

/// Just the host, for a sentence that has to name which server is which.
String _hostOf(String origin) => Uri.tryParse(origin)?.host ?? origin;

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: PsColors.card,
        borderRadius: BorderRadius.circular(PsRadii.card),
        border: Border.all(color: PsColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

const _categoryColors = ['sage', 'terracotta', 'slate', 'ochre', 'plum'];

class _CategoriesCard extends StatefulWidget {
  const _CategoriesCard({required this.api});

  final TodoCategoryApi api;

  @override
  State<_CategoriesCard> createState() => _CategoriesCardState();
}

class _CategoriesCardState extends State<_CategoriesCard> {
  List<TodoCategory>? _categories;
  Object? _error;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final categories = await widget.api.listCategories();
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _edit({TodoCategory? existing}) async {
    final categories = _categories;
    if (categories == null || _busy) return;
    final saved = await showDialog<_CategoryDraft>(
      context: context,
      builder: (dialogContext) => _CategoryEditor(
        title: existing == null ? 'Add category' : 'Edit category',
        initialName: existing?.name ?? '',
        initialColor: existing?.colorKey ?? 'slate',
        taken: [
          for (final category in categories)
            if (category.id != existing?.id) category.name,
        ],
      ),
    );
    if (saved == null || !mounted) return;
    final chosenName = saved.name;
    final chosenColor = saved.colorKey;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (existing == null) {
        await widget.api.createCategory(chosenName, colorKey: chosenColor);
      } else {
        await widget.api.updateCategory(
          existing.id,
          name: chosenName,
          colorKey: chosenColor,
        );
      }
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(TodoCategory category) async {
    final categories = _categories;
    if (categories == null || categories.length <= 1 || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('account.category.confirmDelete'),
        title: Text('Delete ${category.name}?'),
        content: const Text('To-dos stay. This category is removed from them.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('account.category.confirmDeleteYes'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.deleteCategory(category.id);
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backfill() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      final tagged = await widget.api.backfillCategories();
      if (!mounted) return;
      setState(() => _notice = 'Tagged $tagged untagged to-dos');
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final categories = _categories;
    return _Card(
      children: [
        Row(
          children: [
            Text(
              'categories',
              key: const Key('account.categories'),
              style: PsType.mono(size: 11, color: PsColors.muted),
            ),
            const Spacer(),
            if (categories != null)
              Text(
                '${categories.length} / 5',
                key: const Key('account.category.count'),
                style: PsType.mono(size: 11, color: PsColors.muted),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Up to 5 tags used by AI to organise new to-dos.',
          style: PsType.body(color: PsColors.muted),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            'Could not update categories',
            key: const Key('account.category.error'),
            style: PsType.mono(size: 11, color: PsColors.danger),
          ),
        ],
        if (categories == null)
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                key: const Key('account.category.retry'),
                onPressed: () {
                  setState(() => _error = null);
                  _load();
                },
                child: const Text('Retry'),
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
        else ...[
          for (final category in categories) ...[
            const SizedBox(height: 8),
            Row(
              key: Key('account.category.${category.id}'),
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: categoryAccent(category.colorKey),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(category.name, style: PsType.body())),
                IconButton(
                  key: Key('account.category.rename.${category.id}'),
                  tooltip: 'Rename ${category.name}',
                  onPressed: _busy ? null : () => _edit(existing: category),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                ),
                if (categories.length > 1)
                  IconButton(
                    key: Key('account.category.delete.${category.id}'),
                    tooltip: 'Delete ${category.name}',
                    onPressed: _busy ? null : () => _delete(category),
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: PsColors.danger,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          if (categories.length < 5)
            SizedBox(
              width: double.infinity,
              height: PsSizes.minTouchTarget,
              child: FilledButton(
                key: const Key('account.category.add'),
                style: FilledButton.styleFrom(
                  backgroundColor: PsColors.ink,
                  foregroundColor: PsColors.onFill,
                ),
                onPressed: _busy ? null : () => _edit(),
                child: Text('+ Add category (${categories.length}/5)'),
              ),
            )
          else
            Text(
              'Maximum of 5 categories reached',
              key: const Key('account.category.cap'),
              style: PsType.mono(size: 11, color: PsColors.muted),
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: PsSizes.minTouchTarget,
            child: OutlinedButton(
              key: const Key('account.category.backfill'),
              onPressed: _busy ? null : _backfill,
              child: const Text('Auto-tag untagged to-dos'),
            ),
          ),
          if (_notice != null) ...[
            const SizedBox(height: 6),
            Text(
              _notice!,
              key: const Key('account.category.backfillResult'),
              style: PsType.mono(size: 11, color: PsColors.muted),
            ),
          ],
        ],
      ],
    );
  }
}

class _CategoryDraft {
  const _CategoryDraft(this.name, this.colorKey);

  final String name;
  final String colorKey;
}

/// Owns the name field so the controller is disposed with the dialog, not
/// while the route is still animating closed.
class _CategoryEditor extends StatefulWidget {
  const _CategoryEditor({
    required this.title,
    required this.initialName,
    required this.initialColor,
    required this.taken,
  });

  final String title;
  final String initialName;
  final String initialColor;
  final List<String> taken;

  @override
  State<_CategoryEditor> createState() => _CategoryEditorState();
}

class _CategoryEditorState extends State<_CategoryEditor> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initialName,
  );
  late String _color = widget.initialColor;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = _name.text.trim();
    final duplicate = widget.taken.any(
      (name) => name.toLowerCase() == trimmed.toLowerCase(),
    );
    final valid = trimmed.isNotEmpty && trimmed.length <= 24 && !duplicate;
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const Key('account.category.nameField'),
            controller: _name,
            maxLength: 24,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Name',
              errorText: duplicate ? 'Category name already exists' : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final key in _categoryColors)
                ChoiceChip(
                  key: Key('account.category.color.$key'),
                  label: Text(key),
                  selected: _color == key,
                  onSelected: (_) => setState(() => _color = key),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const Key('account.category.save'),
          onPressed: valid
              ? () => Navigator.pop(context, _CategoryDraft(trimmed, _color))
              : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
