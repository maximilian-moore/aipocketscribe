import 'dart:io';

import '../../api/credentials.dart';
import '../../db/database.dart';

/// What signing out has to leave behind: nothing.
///
/// MA-16 is explicit, and the reason is that a phone is lent, sold and stolen.
/// A "signed out" phone still holding a valid device token can keep uploading;
/// one still holding the audio files has recordings of meetings on it that
/// somebody agreed to under a different assumption.
///
/// So four things go, in an order chosen for what happens if the process dies
/// half way through:
///
/// 1. **The device token is revoked server-side first.** It is the only step
///    that needs the network and the only one whose failure matters to anyone
///    but this phone — a token left live is a credential in the wild.
/// 2. The session cookie.
/// 3. The database, which is the index of what audio exists.
/// 4. The audio files, then secure storage.
///
/// Every local step runs even if an earlier one threw. A failure to delete one
/// file must not leave the database and the token behind as well.
class SignOut {
  const SignOut({
    required this.revokeDevice,
    required this.endSession,
    required this.credentials,
    required this.database,
    required this.recordingsDir,
    this.audioCacheDir,
  });

  /// Un-pairs this phone server-side. Two callbacks rather than the two API
  /// objects they come from: this needs exactly these two calls, and taking
  /// the whole clients would mean a test had to stand up an HTTP stack to
  /// check that a directory gets emptied.
  final Future<void> Function() revokeDevice;
  final Future<void> Function() endSession;

  final CredentialStore credentials;
  final PsDatabase database;

  /// Where the audio lives. Passed in rather than looked up, so a test can
  /// point it at a temporary directory and check it really is emptied.
  final Directory recordingsDir;

  /// Where playback keeps its converted and downloaded copies (MA-21).
  ///
  /// Separate from [recordingsDir] because it holds copies of other people's
  /// voices as much as this user's: a meeting downloaded to listen to lives
  /// here, and a signed-out phone retaining nothing has to mean this too.
  /// Nullable so a caller that has no cache yet is not forced to invent one.
  final Directory? audioCacheDir;

  /// Runs the whole sequence. Returns what could not be done, for the caller
  /// to show — but the phone is signed out either way.
  Future<List<String>> call() async {
    final problems = <String>[];

    // First and alone in mattering beyond this device.
    try {
      await revokeDevice();
    } catch (e) {
      problems.add(
        'This phone could not be un-paired from the server. Remove it from '
        'the device list when you are next online.',
      );
    }

    for (final step in <(String, Future<void> Function())>[
      ('the session could not be ended cleanly', endSession),
      ('local notes could not be cleared', _wipeDatabase),
      ('some audio files could not be deleted', _wipeAudio),
      ('cached audio could not be deleted', _wipeAudioCache),
      ('stored credentials could not be cleared', credentials.clearAll),
    ]) {
      try {
        await step.$2();
      } catch (e) {
        problems.add(step.$1);
      }
    }

    return problems;
  }

  /// Clears every table rather than deleting the file: the connection is open
  /// and other code holds a reference to it, and a deleted file underneath a
  /// live handle is a much stranger state than an empty one.
  Future<void> _wipeDatabase() => database.wipe();

  Future<void> _wipeAudio() async {
    if (!recordingsDir.existsSync()) return;
    await recordingsDir.delete(recursive: true);
  }

  Future<void> _wipeAudioCache() async {
    final dir = audioCacheDir;
    if (dir == null || !dir.existsSync()) return;
    await dir.delete(recursive: true);
  }
}
