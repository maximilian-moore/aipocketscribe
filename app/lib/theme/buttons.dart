/// The four button levels from the design brief (§2, "Button hierarchy").
///
/// They are widgets rather than `ButtonStyle` constants because two of the four
/// carry something Material's buttons do not model: the primary button's accent
/// glow is a shadow *outside* the button's own painting, and the ghost button
/// changes both its border and its text colour on press.
///
/// The hierarchy is a rule, not a menu. At most one primary button is visible
/// on a screen — it is the thing the screen is for.
library;

import 'package:flutter/material.dart';

import 'theme.dart';
import 'tokens.dart';

/// Shared shape and metrics. Every button in the product is a pill, and every
/// one of them clears the 48dp touch target.
const double _minHeight = PsSizes.minTouchTarget;
const EdgeInsets _padding = EdgeInsets.symmetric(horizontal: 22, vertical: 12);

/// How a disabled button is drawn: its own appearance, faded.
///
/// This is the dashboard's convention (`index.html`, `button:disabled{opacity:.5}`)
/// and it is the right one. Recolouring each level to a shared grey erases the
/// hierarchy at exactly the moment a user is trying to work out why nothing is
/// happening — and it made a disabled primary and a disabled default pixel-
/// identical, while dropping the ghost and danger borders to something
/// invisible against `paper`. Fading keeps each button recognisably itself.
const double _disabledOpacity = 0.5;

/// Accent fill, white text, accent glow. **One per screen, at most.**
class PsPrimaryButton extends StatelessWidget {
  const PsPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
  });

  final String label;

  /// Null disables the button. A disabled primary drops its glow as well as
  /// fading — a glowing button that does nothing reads as a broken one.
  final VoidCallback? onPressed;
  final Widget? icon;

  /// Fill the available width, as the sign-in and consent buttons do.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return _PsButtonShell(
      label: label,
      onPressed: onPressed,
      expand: expand,
      // The glow is painted by the shell, behind the fill, so it is a real
      // shadow rather than a border.
      shadows: onPressed != null ? PsShadows.accentGlow : const [],
      child: _PsButtonSurface(
        onPressed: onPressed,
        background: PsColors.accent,
        foreground: PsColors.onFill,
        label: label,
        icon: icon,
      ),
    );
  }
}

/// Ink fill, white text, no glow. The second action on a screen.
class PsDefaultButton extends StatelessWidget {
  const PsDefaultButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return _PsButtonShell(
      label: label,
      onPressed: onPressed,
      expand: expand,
      child: _PsButtonSurface(
        onPressed: onPressed,
        background: PsColors.ink,
        foreground: PsColors.onFill,
        label: label,
        icon: icon,
      ),
    );
  }
}

/// Transparent with a [PsColors.line] border. Border and text go accent/ink
/// while pressed.
class PsGhostButton extends StatefulWidget {
  const PsGhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final bool expand;

  @override
  State<PsGhostButton> createState() => _PsGhostButtonState();
}

class _PsGhostButtonState extends State<PsGhostButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return _PsButtonShell(
      label: widget.label,
      onPressed: widget.onPressed,
      expand: widget.expand,
      child: _PsButtonSurface(
        onPressed: widget.onPressed,
        background: Colors.transparent,
        foreground: _pressed ? PsColors.ink : PsColors.muted,
        border: _pressed ? PsColors.accent : PsColors.line,
        label: widget.label,
        icon: widget.icon,
        onHighlightChanged: (v) => setState(() => _pressed = v),
      ),
    );
  }
}

/// Transparent, [PsColors.danger] text, [PsColors.dangerTint] border.
///
/// Deliberately not a filled red button: a destructive action should be
/// reachable without being the loudest thing on the screen, so that it is
/// chosen on purpose rather than by reflex.
class PsDangerButton extends StatelessWidget {
  const PsDangerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return _PsButtonShell(
      label: label,
      onPressed: onPressed,
      expand: expand,
      child: _PsButtonSurface(
        onPressed: onPressed,
        background: Colors.transparent,
        foreground: PsColors.danger,
        border: PsColors.dangerTint,
        label: label,
        icon: icon,
      ),
    );
  }
}

// --- shared internals --------------------------------------------------------

/// Carries the pill shape, any shadow that has to sit *behind* the button, the
/// disabled fade, and the semantics.
class _PsButtonShell extends StatelessWidget {
  const _PsButtonShell({
    required this.child,
    required this.label,
    required this.onPressed,
    this.shadows = const [],
    this.expand = false,
  });

  final Widget child;
  final String label;
  final VoidCallback? onPressed;
  final List<BoxShadow> shadows;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;

    Widget shell = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(PsRadii.pill),
        boxShadow: shadows,
      ),
      child: child,
    );
    if (!enabled) {
      shell = Opacity(opacity: _disabledOpacity, child: shell);
    }
    if (expand) {
      shell = SizedBox(width: double.infinity, child: shell);
    }

    // An InkWell with a null onTap emits no button node at all, so a screen
    // reader would announce a disabled button as ordinary static text — the
    // user cannot tell there is a control there, let alone an unavailable one.
    // Material's own buttons always report themselves; these have to as well,
    // and this is the component every later screen builds on.
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      container: true,
      excludeSemantics: true,
      onTap: onPressed,
      child: shell,
    );
  }
}

class _PsButtonSurface extends StatelessWidget {
  const _PsButtonSurface({
    required this.onPressed,
    required this.background,
    required this.foreground,
    required this.label,
    this.border,
    this.icon,
    this.onHighlightChanged,
  });

  final VoidCallback? onPressed;
  final Color background;
  final Color foreground;
  final Color? border;
  final String label;
  final Widget? icon;
  final ValueChanged<bool>? onHighlightChanged;

  @override
  Widget build(BuildContext context) {
    // At large text scales a single ellipsized line turns "Delete" into "Del…",
    // which is an action nobody can identify. Two lines and no ellipsis instead:
    // the button grows rather than hiding what it does.
    final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
    final horizontal = scale > 1.3 ? 14.0 : _padding.horizontal / 2;

    return Material(
      color: background,
      borderRadius: BorderRadius.circular(PsRadii.pill),
      child: InkWell(
        onTap: onPressed,
        onHighlightChanged: onHighlightChanged,
        borderRadius: BorderRadius.circular(PsRadii.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: _minHeight),
          padding: EdgeInsets.symmetric(
            horizontal: horizontal,
            vertical: _padding.vertical / 2,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PsRadii.pill),
            border: border == null ? null : Border.all(color: border!),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                IconTheme(
                  data: IconThemeData(color: foreground, size: 18),
                  child: icon!,
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: PsType.sans(
                    size: 15,
                    weight: FontWeight.w600,
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
