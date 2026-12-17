/// The preferences the app keeps (MA-17, MA-24, MA-26).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/settings/app_settings.dart';

void main() {
  test('a stored choice is read back on load', () async {
    final controller = AppSettingsController(
      store: InMemorySettingsStore(simple: false),
    );
    expect(controller.state.simpleRecordingControls, isTrue);
    expect(controller.state.loaded, isFalse);

    await controller.load();

    expect(controller.state.simpleRecordingControls, isFalse);
    expect(controller.state.loaded, isTrue);
  });

  test('a fresh install taps to record', () async {
    // MA-26 flipped this. Tap-and-choose shows a timer and a level meter for
    // both kinds of recording, which holding cannot, and it is the path that
    // works with a screen reader.
    final controller = AppSettingsController(store: InMemorySettingsStore());
    await controller.load();
    expect(controller.state.simpleRecordingControls, isTrue);
    expect(controller.state.loaded, isTrue);
  });

  test('somebody who chose the gesture keeps it', () async {
    // The default changed; their answer did not. An unset preference and a
    // stored `false` are different things, and reading them the same way is
    // how a default change quietly overrides a choice somebody made.
    final controller = AppSettingsController(
      store: InMemorySettingsStore(simple: false),
    );
    await controller.load();
    expect(controller.state.simpleRecordingControls, isFalse);
  });

  test('changing it persists', () async {
    final store = InMemorySettingsStore();
    final controller = AppSettingsController(store: store);
    await controller.load();

    await controller.setSimpleRecordingControls(false);

    expect(controller.state.simpleRecordingControls, isFalse);
    expect(await store.simpleRecordingControls(), isFalse);
  });

  group('capture diagnostics', () {
    test('are off until somebody asks for them', () async {
      final controller = AppSettingsController(store: InMemorySettingsStore());
      await controller.load();
      expect(controller.state.captureDiagnostics, isFalse);
    });

    test('round-trip', () async {
      final store = InMemorySettingsStore();
      final controller = AppSettingsController(store: store);
      await controller.load();

      await controller.setCaptureDiagnostics(true);

      expect(controller.state.captureDiagnostics, isTrue);
      expect(await store.captureDiagnostics(), isTrue);

      final reopened = AppSettingsController(store: store);
      await reopened.load();
      expect(reopened.state.captureDiagnostics, isTrue);
    });
  });

  test('a store that throws does not stop the app starting', () async {
    // A preference that cannot be read is not a reason for the app not to
    // start; the defaults stand.
    final controller = AppSettingsController(store: _BrokenStore());
    await controller.load();
    expect(controller.state.simpleRecordingControls, isTrue);
    expect(controller.state.captureDiagnostics, isFalse);
    expect(controller.state.loaded, isTrue);

    // And a write that fails leaves the session's own answer alone.
    await controller.setSimpleRecordingControls(false);
    expect(controller.state.simpleRecordingControls, isFalse);
  });
}

class _BrokenStore implements SettingsStore {
  @override
  Future<bool?> simpleRecordingControls() async =>
      throw StateError('no preferences here');

  @override
  Future<void> setSimpleRecordingControls(bool value) async =>
      throw StateError('no preferences here');

  @override
  Future<bool?> captureDiagnostics() async =>
      throw StateError('no preferences here');

  @override
  Future<void> setCaptureDiagnostics(bool value) async =>
      throw StateError('no preferences here');
}
