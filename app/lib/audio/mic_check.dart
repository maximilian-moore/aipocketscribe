import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A microphone check that does not go anywhere near the audio plugin.
///
/// **This exists because the app could not tell four different failures
/// apart.** "Nothing was recorded" is what the user saw whether the system was
/// muting the app, the phone had routed the capture to a Bluetooth accessory
/// that delivers nothing, the audio HAL refused the configuration, or the
/// recording path itself was broken. Each has a different fix, and only some
/// of them are ours to make — so guessing cost several rounds of changes that
/// could not have worked.
///
/// The native side opens `AudioRecord` directly and reports what it saw. If it
/// hears audio and the app does not, the bug is in this repository. If it
/// hears nothing, it is the phone, and no change here will help.
typedef MicCheckRunner = Future<MicCheckReport> Function();

/// What the native check found, and the text a person can paste into a report.
@immutable
class MicCheckReport {
  const MicCheckReport(this.values);

  /// Raw values from the platform, in the order the native side built them.
  final Map<String, Object?> values;

  /// Everything the report shows, in the order it shows it.
  ///
  /// A fixed list rather than whatever keys happen to arrive, so the text is
  /// stable enough to compare two runs by eye, and so a key added natively
  /// cannot quietly change the shape of what people are pasting.
  static const _lines = <(String, String)>[
    ('device', 'device'),
    ('android', 'android'),
    ('sdkInt', 'sdk'),
    ('permissionGranted', 'permission granted'),
    ('appOp', 'app op'),
    ('audioMode', 'audio mode'),
    ('bluetoothScoOn', 'bluetooth SCO on'),
    ('microphoneMute', 'microphone muted'),
    ('recorderState', 'AudioRecord state'),
    ('recordingState', 'recording state'),
    ('listenedMs', 'listened for (ms)'),
    ('bytesCaptured', 'bytes captured'),
    ('peakSample', 'peak sample'),
    ('readError', 'read error'),
  ];

  factory MicCheckReport.fromPlatform(Map<Object?, Object?> raw) {
    return MicCheckReport({
      for (final entry in raw.entries) entry.key.toString(): entry.value,
    });
  }

  /// The one line worth reading first.
  String get verdict {
    final verdict = values['verdict'];
    if (verdict is String) return verdict;
    final error = values['error'];
    if (error is String) return 'the check itself failed: $error';
    return 'the check returned nothing';
  }

  /// Whether the microphone delivered a sample above digital zero.
  ///
  /// The whole question, in one boolean. Bytes alone are not enough: a muted
  /// app receives frames at the usual rate with every sample set to zero.
  bool get heardAudio {
    final peak = values['peakSample'];
    return peak is int && peak > 0;
  }

  /// Whether a Bluetooth accessory is offering itself as an input.
  ///
  /// Worth its own answer because it is the most likely cause of a silent
  /// capture, and the one a user can rule out in five seconds.
  bool get hasBluetoothInput {
    final inputs = values['inputs'];
    if (inputs is! List) return false;
    return inputs.any((input) => '$input'.contains('bluetoothSco'));
  }

  /// The whole report as text, for the clipboard.
  String get asText {
    final buffer = StringBuffer('PocketScribe microphone check\n');
    for (final (key, label) in _lines) {
      final value = values[key];
      if (value == null) continue;
      buffer.writeln('$label: $value');
    }
    final inputs = values['inputs'];
    if (inputs is List && inputs.isNotEmpty) {
      buffer.writeln('inputs:');
      for (final input in inputs) {
        buffer.writeln('  $input');
      }
    }
    buffer.writeln('verdict: $verdict');
    return buffer.toString();
  }
}

/// Whether this platform has a microphone check to run at all.
///
/// Android only: the check is a method channel implemented in
/// `MainActivity`, and `app/ios/` is a real target that does not carry one.
/// Where this is false the card is not shown, which is the honest answer — a
/// button that can only ever report its own absence is worse than no button,
/// and it would report it in the red of a genuine failure.
bool get micCheckAvailable => defaultTargetPlatform == TargetPlatform.android;

/// The real one, over a method channel to `MainActivity`.
///
/// Android only. Every other platform answers that it cannot check rather than
/// throwing a missing-plugin exception at a user who pressed a button.
Future<MicCheckReport> runMicCheck() async {
  const channel = MethodChannel('org.pocketscribe.app/mic_check');
  if (defaultTargetPlatform != TargetPlatform.android) {
    return const MicCheckReport({
      'error': 'the microphone check is only built for Android',
    });
  }
  try {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('run');
    if (raw == null) {
      return const MicCheckReport({'error': 'the check returned nothing'});
    }
    return MicCheckReport.fromPlatform(raw);
  } on PlatformException catch (e) {
    return MicCheckReport({'error': e.message ?? e.code});
  } on MissingPluginException {
    return const MicCheckReport({
      'error': 'this build does not carry the microphone check',
    });
  }
}
