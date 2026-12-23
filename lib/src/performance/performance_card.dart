import 'package:material_ui/material_ui.dart';

import '../flow_tokens.g.dart';
import '../l10n.dart';
import 'live_reading.dart';
import 'performance_light.dart' show levelColor;
import 'performance_rules.dart';

/// A spot in the color of [level]; hollow while there is no measure.
class LevelDot extends StatelessWidget {
  const LevelDot({super.key, required this.level});

  final Level? level;

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: level == null ? null : levelColor(level),
      border: level == null
          ? Border.all(color: levelColor(null), width: 2)
          : null,
    ),
  );
}

/// The numbers behind the light, one line each with its own color.
class PerformanceCard extends StatelessWidget {
  const PerformanceCard({
    super.key,
    required this.reading,
    required this.strings,
    required this.debug,
    required this.maxHeight,
    required this.onClose,
    required this.onHide,
  });

  final LiveReading reading;
  final NabrilaStrings strings;

  /// A debug build is slower than the app people install.
  final bool debug;
  final double maxHeight;

  /// Back to the small light, and no light at all.
  final VoidCallback onClose;
  final VoidCallback onHide;

  static const _soft = TextStyle(
    color: FlowTokens.textSoft,
    fontSize: 13,
    height: 1.3,
  );
  static const _strong = TextStyle(
    color: FlowTokens.text,
    fontSize: 13,
    height: 1.3,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Widget build(BuildContext context) {
    final s = strings;
    final smooth = reading.smoothPercent;
    final cpu = reading.cpu;
    final memory = reading.memoryMb;
    return Material(
      color: FlowTokens.floatingSurface,
      elevation: 6,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: onClose,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.liveTitle,
                          style: _strong.copyWith(fontSize: 14),
                        ),
                      ),
                      Semantics(
                        label: s.close,
                        child: const Icon(
                          Icons.expand_less,
                          size: 20,
                          color: FlowTokens.textSoft,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              _row(
                reading.smoothLevel,
                s.liveMotion,
                smooth == null
                    ? null
                    : s.liveMotionValue.replaceAll('{n}', _percent(smooth)),
              ),
              _row(reading.tapLevel, s.liveTap, _time(reading.tapMs)),
              _row(reading.stallLevel, s.liveStall, _time(reading.stallMs)),
              _row(reading.readyLevel, s.liveReady, _time(reading.readyMs)),
              _row(
                reading.requestLevel,
                s.liveRequest,
                _time(reading.requestMs),
              ),
              if (cpu != null || memory != null)
                _row(
                  null,
                  s.livePhone,
                  [
                    if (cpu != null) s.liveCpu.replaceAll('{n}', '$cpu'),
                    if (memory != null) '$memory MB',
                  ].join(' · '),
                  measured: false,
                ),
              for (final note in [
                if (reading.heat >= 2) s.liveHot,
                if (reading.powerSave) s.livePowerSave,
                if (reading.lowMemory) s.liveLowMemory,
                if (debug) s.liveDebug,
              ])
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: Text(note, style: _soft.copyWith(fontSize: 12)),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: InkWell(
                  onTap: onHide,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                    child: Text(
                      s.liveHide,
                      style: _strong.copyWith(color: FlowTokens.accent),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(
    Level? level,
    String name,
    String? value, {
    bool measured = true,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
    child: Row(
      children: [
        SizedBox(width: 10, child: measured ? LevelDot(level: level) : null),
        const SizedBox(width: 10),
        // Huge text puts the value under its name instead of cutting it.
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            children: [
              Text(name, style: _soft),
              Text(value ?? '–', style: _strong),
            ],
          ),
        ),
      ],
    ),
  );

  String _percent(double value) =>
      strings.decimal(value, value >= 99.95 || value < 90 ? 0 : 1);

  String? _time(int? ms) => ms == null
      ? null
      : ms < 1000
      ? '$ms ms'
      : '${strings.decimal(ms / 1000, 1)} s';
}
