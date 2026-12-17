import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Preferences the app keeps for itself, as opposed to credentials.
class AppSettings {
  const AppSettings({
    this.simpleRecordingControls = true,
    this.captureDiagnostics = false,
    this.loaded = false,
  });

  /// Tap to start, choose the kind, tap to stop.
  ///
  /// **On by default since MA-26**, and the reasons are worth keeping written
  /// down, because the gesture it replaced is the more interesting design.
  ///
  /// Press-and-hold has one real virtue: an unattended recording is
  /// impossible, because it ends when the thumb lifts. That is why there is no
  /// lock — a locked hold could be set down and left running in a room of
  /// people who were never asked. But holding costs three things. There is
  /// nowhere to put a timer and a level meter while a thumb is on the button,
  /// so a held quick note showed neither. It fails WCAG 2.5.1 and 2.5.7 and is
  /// unusable with a screen reader, so the tap path had to exist anyway. And
  /// hold, slide-to-cancel and release-too-short give a recording several ways
  /// to end, which is several suspects when a recording comes back empty.
  ///
  /// The privacy property survives the change, because it never lived in the
  /// gesture: consent gates meetings, it hangs off [CaptureState.consenting],
  /// and every input path reaches it.
  ///
  /// The gesture is kept behind this setting rather than deleted. It works, it
  /// is tested, and it is the accessible path's only sibling.
  final bool simpleRecordingControls;

  /// Show what the microphone is actually doing while recording (MA-24).
  ///
  /// Off by default: it is a line of numbers, and most recordings do not need
  /// one. On, it is the difference between "it didn't work" and a report
  /// somebody can act on.
  final bool captureDiagnostics;

  /// Whether the stored values have been read back yet.
  ///
  /// A screen appearing with a toggle in its default position before the
  /// answer arrives would show somebody their own setting reversed for a
  /// frame. Nothing reads this to decide *behaviour* — both recording paths
  /// are usable — only to decide whether the answer on screen is one worth
  /// trusting.
  final bool loaded;

  AppSettings copyWith({
    bool? simpleRecordingControls,
    bool? captureDiagnostics,
    bool? loaded,
  }) => AppSettings(
    simpleRecordingControls:
        simpleRecordingControls ?? this.simpleRecordingControls,
    captureDiagnostics: captureDiagnostics ?? this.captureDiagnostics,
    loaded: loaded ?? this.loaded,
  );
}

/// Where a setting is kept. An interface so a widget test needs no plugin.
///
/// Every getter answers `null` for "never set", which is what lets a default
/// change without overriding the choices people have already made.
abstract interface class SettingsStore {
  Future<bool?> simpleRecordingControls();
  Future<void> setSimpleRecordingControls(bool value);

  Future<bool?> captureDiagnostics();
  Future<void> setCaptureDiagnostics(bool value);
}

/// The real one. Preferences, not the keystore: none of this is a secret, and
/// the keystore is for things that are.
class PrefsSettingsStore implements SettingsStore {
  static const _simpleKey = 'ps_simple_recording_controls';
  static const _diagnosticsKey = 'ps_capture_diagnostics';

  @override
  Future<bool?> simpleRecordingControls() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_simpleKey);
  }

  @override
  Future<void> setSimpleRecordingControls(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_simpleKey, value);
  }

  @override
  Future<bool?> captureDiagnostics() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_diagnosticsKey);
  }

  @override
  Future<void> setCaptureDiagnostics(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_diagnosticsKey, value);
  }
}

class InMemorySettingsStore implements SettingsStore {
  InMemorySettingsStore({this.simple, this.diagnostics});

  bool? simple;
  bool? diagnostics;

  @override
  Future<bool?> simpleRecordingControls() async => simple;

  @override
  Future<void> setSimpleRecordingControls(bool value) async => simple = value;

  @override
  Future<bool?> captureDiagnostics() async => diagnostics;

  @override
  Future<void> setCaptureDiagnostics(bool value) async => diagnostics = value;
}

class AppSettingsController extends StateNotifier<AppSettings> {
  AppSettingsController({required this.store}) : super(const AppSettings());

  final SettingsStore store;

  Future<void> load() async {
    try {
      final simple = await store.simpleRecordingControls();
      final diagnostics = await store.captureDiagnostics();
      if (!mounted) return;
      state = state.copyWith(
        // **Null is not false.** An unset preference takes the current
        // default; a stored one is the user's own answer and outlives a change
        // to that default.
        simpleRecordingControls: simple ?? true,
        captureDiagnostics: diagnostics ?? false,
        loaded: true,
      );
    } catch (_) {
      // A preference that cannot be read is not a reason for the app not to
      // start. The defaults stand.
      if (mounted) state = state.copyWith(loaded: true);
    }
  }

  /// **The state moves first, and the write follows.** A toggle that waits on
  /// a disk write before it moves reads as a broken switch, and the value that
  /// matters to this session is the one in memory either way.
  Future<void> setSimpleRecordingControls(bool value) async {
    state = state.copyWith(simpleRecordingControls: value, loaded: true);
    try {
      await store.setSimpleRecordingControls(value);
    } catch (_) {
      // It will be back to the default next launch. Saying so would be worse
      // than the thing itself: nothing the user can do about it, and the
      // setting is one tap to restore.
    }
  }

  Future<void> setCaptureDiagnostics(bool value) async {
    state = state.copyWith(captureDiagnostics: value, loaded: true);
    try {
      await store.setCaptureDiagnostics(value);
    } catch (_) {
      // As above.
    }
  }
}

final settingsStoreProvider = Provider<SettingsStore>(
  (ref) => PrefsSettingsStore(),
);

final appSettingsProvider =
    StateNotifierProvider<AppSettingsController, AppSettings>((ref) {
      final controller = AppSettingsController(
        store: ref.watch(settingsStoreProvider),
      );
      // Read back immediately: nothing else would ever trigger it, and a
      // setting that only takes effect after it is changed again is a setting
      // that does not persist.
      controller.load().ignore();
      return controller;
    });
