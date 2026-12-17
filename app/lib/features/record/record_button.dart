import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../capture/capture_controller.dart';
import '../../db/tables.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';

/// The raised accent circle in the tab bar, and the gesture it carries.
///
/// **Pointer capture, not a plain `GestureDetector`.** The design settles on a
/// notched tab bar *and* on Library ↔ To-dos being swipeable — and
/// slide-left-to-cancel is a horizontal drag that starts inside that tab bar.
/// A `GestureDetector` would enter the arena and lose the horizontal drag to
/// the page view, so cancelling would flip the page instead. Claiming the
/// pointer as soon as the press is down means the gesture cannot be stolen.
class RecordButton extends StatefulWidget {
  const RecordButton({super.key, required this.controller, this.size = 64});

  final CaptureController controller;

  final double size;

  @override
  State<RecordButton> createState() => _RecordButtonState();
}

class _RecordButtonState extends State<RecordButton> {
  int? _pointer;
  Offset _origin = Offset.zero;

  CaptureController get _c => widget.controller;

  void _down(PointerDownEvent event) {
    if (_c.value.isBusy) return;
    _pointer = event.pointer;
    _origin = event.position;
    // Claim the pointer for the rest of the gesture. This is the line that
    // stops the page swipe taking the cancel drag.
    GestureBinding.instance.pointerRouter.addRoute(event.pointer, _route);
    _c.pressDown();
  }

  void _route(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      _c.slide(event.position.dx - _origin.dx);
    } else if (event is PointerUpEvent) {
      _release(meetingAllowed: true);
    } else if (event is PointerCancelEvent) {
      _release(meetingAllowed: false);
    }
  }

  void _release({required bool meetingAllowed}) {
    final pointer = _pointer;
    if (pointer == null) return;
    GestureBinding.instance.pointerRouter.removeRoute(pointer, _route);
    _pointer = null;
    if (meetingAllowed) {
      _c.release();
    } else {
      _c.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CaptureStatus>(
      valueListenable: _c,
      builder: (context, status, _) {
        final held = status.state == CaptureState.recordingHeld;
        final nearCancel = status.slideDx <= _c.thresholds.cancelSlideDx * 0.6;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (held)
              _SlideToCancel(
                key: const Key('record.slideToCancel'),
                imminent: nearCancel,
              ),
            Listener(
              // Opaque, not deferToChild: the whole circle is the target, and
              // the default would only pick up a press that happened to land
              // on a painted descendant rather than anywhere on the button.
              behavior: HitTestBehavior.opaque,
              onPointerDown: _down,
              child: Semantics(
                button: true,
                label: 'Record',
                hint: 'Hold for a quick note, tap for a meeting',
                child: _Circle(
                  size: widget.size,
                  growing: held,
                  level: status.level,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The one escape target, reachable without lifting the finger.
class _SlideToCancel extends StatelessWidget {
  const _SlideToCancel({super.key, required this.imminent});

  /// The finger is close. The label goes `danger` so the outcome is obvious
  /// before it happens rather than after.
  final bool imminent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.chevron_left,
            size: 16,
            color: imminent ? PsColors.danger : PsColors.muted,
          ),
          Text(
            'slide to cancel',
            style: PsType.mono(
              size: 12,
              color: imminent ? PsColors.danger : PsColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

class _Circle extends StatelessWidget {
  const _Circle({
    required this.size,
    required this.growing,
    required this.level,
  });

  final double size;
  final bool growing;
  final double level;

  @override
  Widget build(BuildContext context) {
    // Breathing, not strobing: the ring follows the voice, and the growth on
    // engage is a single calm step rather than a bounce.
    final diameter = size * (growing ? 1.15 : 1.0);
    final ring = growing ? 1.0 + level * 0.35 : 1.0;

    return SizedBox(
      width: size * 1.6,
      height: size * 1.6,
      child: Center(
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (growing)
              Container(
                width: diameter * ring,
                height: diameter * ring,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: PsColors.accent.withValues(alpha: 0.16),
                ),
              ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              width: diameter,
              height: diameter,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: PsColors.accent,
                boxShadow: PsShadows.accentGlow,
              ),
              child: const Icon(
                Icons.mic_none,
                color: PsColors.onFill,
                size: 26,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Ties the button, the consent gate and the haptics together.
///
/// **The gate hangs off the controller's state, not off the gesture.** Anything
/// that puts the controller into [CaptureState.consenting] gets the dialog —
/// the record button today, the tap-only accessible path in MA-17 tomorrow —
/// so there is exactly one place a meeting can begin, and no input path can
/// route around it by forgetting to ask.
class RecordAction extends StatefulWidget {
  const RecordAction({
    super.key,
    required this.controller,
    this.size = 64,
    this.simple = false,
  });

  final CaptureController controller;
  final double size;

  /// Whether to offer the tap-only controls instead of the gesture (MA-17).
  ///
  /// The gesture is not an option for everybody: press-and-hold plus
  /// slide-to-cancel fails WCAG 2.5.1 (pointer gestures) and 2.5.7 (dragging
  /// movements), and a screen reader consumes the drag before the button ever
  /// sees it. Both paths go through the same controller and the same consent
  /// state, so neither is a second implementation of recording.
  final bool simple;

  @override
  State<RecordAction> createState() => _RecordActionState();
}

class _RecordActionState extends State<RecordAction> {
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    widget.controller
      ..onHoldEngaged ??= HapticFeedback.selectionClick
      ..onTooShort ??= HapticFeedback.heavyImpact
      ..addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (_asking) return;
    if (widget.controller.state != CaptureState.consenting) return;
    _asking = true;
    // Deliberately not awaited here: this runs from a notifier callback, and
    // the answer comes back through the controller either way.
    _ask();
  }

  Future<void> _ask() async {
    final controller = widget.controller;
    try {
      final agreed = await ConsentAsker.of(context)();
      if (agreed) {
        await controller.consentAgreed();
      } else {
        await controller.consentCancelled();
      }
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.simple
      ? SimpleRecordButton(controller: widget.controller, size: widget.size)
      : RecordButton(controller: widget.controller, size: widget.size);
}

/// The same circle, operated by ordinary taps (MA-17).
///
/// Idle, it opens [RecordModeSheet]; recording, it stops. No hold, no drag,
/// nothing that has to be done within a time limit — which is the whole
/// requirement. It sits under [RecordAction] alongside the gesture button, so
/// the consent gate, the haptics and the recording screen are reached through
/// exactly the same states either way.
class SimpleRecordButton extends StatelessWidget {
  const SimpleRecordButton({
    super.key,
    required this.controller,
    this.size = 64,
  });

  final CaptureController controller;
  final double size;

  static const _liveStates = {
    CaptureState.recordingHeld,
    CaptureState.recordingHandsFree,
    CaptureState.paused,
  };

  Future<void> _tap(BuildContext context) async {
    if (_liveStates.contains(controller.value.state)) {
      await controller.stop();
      return;
    }
    if (controller.value.isBusy) return;
    final mode = await RecordModeSheet.show(context);
    if (mode == null) return;
    if (mode == RecordingMode.quicknote) {
      await controller.startQuickNote();
    } else {
      // Straight into the consent state. `RecordAction` is listening for it
      // and puts the dialog up; nothing here can start a meeting without one.
      controller.requestMeeting();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CaptureStatus>(
      valueListenable: controller,
      builder: (context, status, _) {
        final live = _liveStates.contains(status.state);
        return Semantics(
          button: true,
          label: live ? 'Stop recording' : 'Record',
          hint: live
              ? 'Ends the recording and sends it'
              : 'Opens a choice of quick note or meeting',
          child: GestureDetector(
            key: const Key('record.simple'),
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_tap(context)),
            child: _Circle(size: size, growing: live, level: status.level),
          ),
        );
      },
    );
  }
}

/// The two-item chooser simple mode opens.
///
/// It is the "Record — before" chooser the design canvas drew and the plan
/// dropped in favour of the gesture, brought back for the one case the gesture
/// cannot serve. Its copy is the canvas's own, which is why the two cards
/// still say what each recording type costs.
class RecordModeSheet extends StatelessWidget {
  const RecordModeSheet({super.key});

  static Future<RecordingMode?> show(BuildContext context) {
    return showModalBottomSheet<RecordingMode>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const RecordModeSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: PsColors.paper,
          borderRadius: BorderRadius.circular(PsRadii.card),
          border: Border.all(color: PsColors.line),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ModeTile(
              itemKey: const Key('record.mode.quicknote'),
              icon: Icons.bolt_outlined,
              title: 'Quick note',
              subtitle: 'Starts now. Tap the button again to stop.',
              onTap: () => Navigator.of(context).pop(RecordingMode.quicknote),
            ),
            const Divider(height: 1, color: PsColors.line2),
            _ModeTile(
              itemKey: const Key('record.mode.meeting'),
              icon: Icons.groups_outlined,
              title: 'Meeting',
              subtitle: 'Asks everyone first. Consent is not optional.',
              onTap: () => Navigator.of(context).pop(RecordingMode.meeting),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    required this.itemKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final Key itemKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: title,
      hint: subtitle,
      // A plain row rather than a `ListTile`: the sheet paints its own
      // background, and a ListTile inside a decorated box has nowhere to draw
      // its ink splash — which Flutter asserts about rather than tolerating.
      child: GestureDetector(
        key: itemKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child: Row(
            children: [
              Icon(icon, color: PsColors.accent),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: PsType.sans(size: 15, weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: PsType.mono(size: 11, color: PsColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How the consent dialog is reached, injectable so a widget test can drive the
/// gesture without a navigator.
typedef ConsentAsk = Future<bool> Function();

class ConsentAsker extends InheritedWidget {
  const ConsentAsker({super.key, required this.ask, required super.child});

  final ConsentAsk ask;

  static ConsentAsk of(BuildContext context) {
    final asker = context.dependOnInheritedWidgetOfExactType<ConsentAsker>();
    assert(asker != null, 'RecordAction needs a ConsentAsker above it');
    return asker!.ask;
  }

  @override
  bool updateShouldNotify(ConsentAsker oldWidget) => ask != oldWidget.ask;
}

/// The recording mode a gesture produced, for anything that wants to report it.
extension CaptureStatusMode on CaptureStatus {
  bool get isMeeting => mode == RecordingMode.meeting;
  bool get isQuickNote => mode == RecordingMode.quicknote;
}
