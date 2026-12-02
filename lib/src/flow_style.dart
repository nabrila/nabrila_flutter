import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'flow_tokens.g.dart';

/// The colors of the report screens: Nabrila's dusk blue on night, the same
/// ones the website uses. Blue is for acting; the orange is only the light
/// of the spot a person points at.
abstract final class FlowColors {
  static const night900 = FlowTokens.night900;
  static const night800 = FlowTokens.night800;
  static const night700 = FlowTokens.night700;
  static const night600 = FlowTokens.night600;
  static const night500 = FlowTokens.night500;
  static const ink = FlowTokens.ink;
  static const text = FlowTokens.text;
  static const textSoft = FlowTokens.textSoft;
  static const muted = FlowTokens.muted;
  static const accent = FlowTokens.accent;
  static const light = FlowTokens.light;
  static const danger = FlowTokens.danger;
}

/// The theme of the report screens.
ThemeData flowTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: FlowTokens.seed,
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
        fontWeight: FlowTokens.fontWeightChipLabel,
      ),
      checkmarkColor: FlowColors.ink,
      showCheckmark: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(
          FlowTokens.sizeButtonMinWidth,
          FlowTokens.sizeButtonMinHeight,
        ),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(
          fontSize: FlowTokens.fontSizeButton,
          fontWeight: FlowTokens.fontWeightButton,
        ),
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
    this.radius = FlowTokens.radiusGlass,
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
            color: FlowTokens.glassShadow,
            blurRadius: FlowTokens.spaceGlassShadowBlur,
            offset: Offset(0, FlowTokens.spaceGlassShadowOffsetY),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: shape,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: FlowTokens.spaceGlassBlur,
            sigmaY: FlowTokens.spaceGlassBlur,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: FlowColors.night900.withValues(
                alpha: FlowTokens.alphaGlassFill,
              ),
              borderRadius: shape,
              border: Border.all(color: FlowTokens.glassBorder),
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
      icon: Icon(icon, size: FlowTokens.sizeRoundButtonIcon),
      color: FlowColors.text,
      style: IconButton.styleFrom(
        fixedSize: const Size.square(FlowTokens.sizeRoundButton),
        backgroundColor: glass ? null : FlowColors.night800,
        side: glass ? null : const BorderSide(color: FlowColors.night600),
      ),
    );
    return glass
        ? Glass(radius: FlowTokens.radiusRoundButton, child: button)
        : button;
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
            duration: FlowTokens.durationStepDot,
            margin: const EdgeInsets.symmetric(
              horizontal: FlowTokens.spaceStepDotGap,
            ),
            width: i == step
                ? FlowTokens.spaceStepDotActive
                : FlowTokens.spaceStepDot,
            height: FlowTokens.spaceStepDot,
            decoration: BoxDecoration(
              color: i == step ? FlowColors.accent : FlowColors.night500,
              borderRadius: BorderRadius.circular(FlowTokens.radiusStepDot),
            ),
          ),
      ],
    ),
  );
}
