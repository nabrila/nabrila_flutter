import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// The colors of the report screens: Nabrila's dusk blue on night, the same
/// ones the website uses. Blue is for acting; the orange is only the light
/// of the spot a person points at.
abstract final class FlowColors {
  static const night900 = Color(0xFF121A2E);
  static const night800 = Color(0xFF18223A);
  static const night700 = Color(0xFF212C47);
  static const night600 = Color(0xFF2A3654);
  static const night500 = Color(0xFF3B4A6B);
  static const ink = Color(0xFF0E1526);
  static const text = Color(0xFFE6ECF7);
  static const textSoft = Color(0xFFC3CDE0);
  static const muted = Color(0xFF8A96B0);
  static const accent = Color(0xFF8DB2EC);
  static const light = Color(0xFFFF8A1F);
  static const danger = Color(0xFFF09595);
}

/// The theme of the report screens.
ThemeData flowTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF2F5AA8),
        brightness: Brightness.dark,
      ).copyWith(
        primary: FlowColors.accent,
        onPrimary: FlowColors.ink,
        surface: FlowColors.night900,
        onSurface: FlowColors.text,
        onSurfaceVariant: FlowColors.textSoft,
        surfaceContainerLowest: FlowColors.night900,
        surfaceContainerLow: FlowColors.night800,
        surfaceContainer: FlowColors.night800,
        surfaceContainerHigh: FlowColors.night700,
        surfaceContainerHighest: FlowColors.night600,
        outline: FlowColors.night500,
        outlineVariant: FlowColors.night600,
        error: FlowColors.danger,
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: FlowColors.night900,
    // A picked chip is filled with the action blue and carries a check, so
    // the choice reads at a glance.
    chipTheme: const ChipThemeData(
      shape: StadiumBorder(),
      side: BorderSide(color: FlowColors.night500),
      selectedColor: FlowColors.accent,
      secondaryLabelStyle: TextStyle(
        color: FlowColors.ink,
        fontWeight: FontWeight.w600,
      ),
      checkmarkColor: FlowColors.ink,
      showCheckmark: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

/// A dark, frosted pill that floats over the screenshot, like the controls
/// of a photo viewer.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = 24,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: shape,
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: shape,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: FlowColors.night900.withValues(alpha: 0.74),
              borderRadius: shape,
              border: Border.all(color: const Color(0x24FFFFFF)),
            ),
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
  }
}

/// A round icon button: frosted when it floats over the screenshot.
class RoundButton extends StatelessWidget {
  const RoundButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.glass = true,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final button = IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 22),
      color: FlowColors.text,
      style: IconButton.styleFrom(
        fixedSize: const Size(44, 44),
        backgroundColor: glass ? null : FlowColors.night800,
        side: glass ? null : const BorderSide(color: FlowColors.night600),
      ),
    );
    return glass ? Glass(radius: 22, child: button) : button;
  }
}

/// Where the person is: a long dot for the current step.
class StepDots extends StatelessWidget {
  const StepDots({super.key, required this.step, this.count = 2});

  final int step;
  final int count;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == step ? 20 : 7,
            height: 7,
            decoration: BoxDecoration(
              color: i == step ? FlowColors.accent : FlowColors.night500,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    ),
  );
}
