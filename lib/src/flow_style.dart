import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'flow_tokens.g.dart';

/// The colors of the report screens: Nabrila's dusk blue on night, the same
/// ones the website uses. Blue is for acting; the orange is only the light
/// of the spot a person points at.
ThemeData flowTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: FlowTokens.seed,
        brightness: Brightness.dark,
      ).copyWith(
        primary: FlowTokens.accent,
        onPrimary: FlowTokens.ink,
        surface: FlowTokens.night900,
        onSurface: FlowTokens.text,
        onSurfaceVariant: FlowTokens.textSoft,
        surfaceContainerLowest: FlowTokens.night900,
        surfaceContainerLow: FlowTokens.night800,
        surfaceContainer: FlowTokens.night800,
        surfaceContainerHigh: FlowTokens.night700,
        surfaceContainerHighest: FlowTokens.night600,
        outline: FlowTokens.night500,
        outlineVariant: FlowTokens.night600,
        error: FlowTokens.danger,
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: FlowTokens.night900,
    // A picked chip is filled with the action blue and carries a check, so
    // the choice reads at a glance.
    chipTheme: const ChipThemeData(
      shape: StadiumBorder(),
      side: BorderSide(color: FlowTokens.night500),
      selectedColor: FlowTokens.accent,
      secondaryLabelStyle: TextStyle(
        color: FlowTokens.ink,
        fontWeight: FlowTokens.fontWeightChipLabel,
      ),
      checkmarkColor: FlowTokens.ink,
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
              color: FlowTokens.night900.withValues(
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
      color: FlowTokens.text,
      style: IconButton.styleFrom(
        fixedSize: const Size.square(FlowTokens.sizeRoundButton),
        backgroundColor: glass ? null : FlowTokens.night800,
        side: glass ? null : const BorderSide(color: FlowTokens.night600),
      ),
    );
    return glass
        ? Glass(radius: FlowTokens.radiusRoundButton, child: button)
        : button;
  }
}

/// Where the person is: a long dot for the current step.
class StepDots extends StatelessWidget {
  const StepDots({super.key, required this.step});

  final int step;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 2; i++)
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
              color: i == step ? FlowTokens.accent : FlowTokens.night500,
              borderRadius: BorderRadius.circular(FlowTokens.radiusStepDot),
            ),
          ),
      ],
    ),
  );
}
