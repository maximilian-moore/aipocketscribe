import 'package:flutter/material.dart';

import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';

/// The meeting consent gate (MA-07).
///
/// **This is a hard gate, not a notice.** It is shown every time, it cannot be
/// turned off, there is no "don't show again", and recording begins only on
/// explicit agreement. Cancelling aborts the capture completely — no partial
/// file, no draft note, nothing written to disk.
///
/// It is load-bearing in the gesture model: a tap is the gesture people make by
/// accident, and a meeting is the recording they least want to start by
/// accident. This dialog is what makes an accidental tap cost a dismissed
/// dialog rather than a stray recording of a room full of people who were never
/// asked. So it gates the *start* of recording rather than appearing once one
/// is under way, and it is deliberately not dismissible by the scrim or the
/// system back button: both are things a thumb does without reading.
class ConsentDialog extends StatelessWidget {
  const ConsentDialog({super.key});

  /// Show it, and answer whether the user agreed.
  ///
  /// Returns false for every kind of not-yes, including a dismissal that
  /// somehow got through — the only true result comes from pressing the
  /// primary button.
  static Future<bool> show(BuildContext context) async {
    final agreed = await showDialog<bool>(
      context: context,
      // Not dismissible by tapping outside. The dialog is the consent gate;
      // letting the scrim answer it would let a thumb answer it.
      barrierDismissible: false,
      builder: (_) => const ConsentDialog(),
    );
    return agreed ?? false;
  }

  @override
  Widget build(BuildContext context) {
    // Nor by the system back button, for the same reason.
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: PsColors.card,
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PsRadii.card),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Everyone in the room needs to know',
                  key: const Key('consent.title'),
                  style: PsType.heading(20),
                ),
                const SizedBox(height: 10),
                Text(
                  'This records every voice it can hear and sends the audio to '
                  'the server to be transcribed. Say out loud that you are '
                  'recording, and give people the chance to object.',
                  style: PsType.body(color: PsColors.muted),
                ),
                const SizedBox(height: 16),
                const _WhatGetsStored(),
                const SizedBox(height: 18),
                PsPrimaryButton(
                  key: const Key('consent.agree'),
                  label: "I've told them — start recording",
                  expand: true,
                  onPressed: () => Navigator.of(context).pop(true),
                ),
                const SizedBox(height: 8),
                PsGhostButton(
                  key: const Key('consent.cancel'),
                  label: 'Cancel',
                  expand: true,
                  onPressed: () => Navigator.of(context).pop(false),
                ),
                const SizedBox(height: 14),
                Text(
                  'shown every time · cannot be turned off',
                  key: const Key('consent.footer'),
                  textAlign: TextAlign.center,
                  style: PsType.mono(size: 11, color: PsColors.muted2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Said plainly, because "consent" to something unspecified is not consent.
class _WhatGetsStored extends StatelessWidget {
  const _WhatGetsStored();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: PsColors.chipBg,
        borderRadius: BorderRadius.circular(PsRadii.input),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'what gets stored',
            style: PsType.mono(size: 11, color: PsColors.muted2),
          ),
          const SizedBox(height: 6),
          Text(
            'audio · transcript · summary · to-dos',
            key: const Key('consent.stored'),
            style: PsType.mono(size: 12, color: PsColors.chipInk),
          ),
          const SizedBox(height: 2),
          Text(
            'retained until you delete the note',
            style: PsType.mono(size: 12, color: PsColors.chipInk),
          ),
        ],
      ),
    );
  }
}
