import 'dart:ui';

import 'l10n.g.dart';

/// Strings of the capture flow. English by default; `es` and `pt` follow the
/// device locale. The texts live in `packages/sdk-strings/*.json` and
/// `l10n.g.dart` is generated from them, so the React Native SDK shares them.
class NabrilaStrings with NabrilaStringGetters {
  NabrilaStrings._(this._values, this._comma);

  final Map<String, String> _values;

  /// Spanish and Portuguese write 1,5 where English writes 1.5.
  final bool _comma;

  /// Picks the language from the device locale and falls back to English.
  factory NabrilaStrings.forLocale(Locale locale) => NabrilaStrings._(
    nabrilaCatalog[locale.languageCode] ?? nabrilaStringsEn,
    const {'es', 'pt'}.contains(locale.languageCode),
  );

  String decimal(double value, int digits) {
    final text = value.toStringAsFixed(digits);
    return _comma ? text.replaceAll('.', ',') : text;
  }

  @override
  String string(String key) => _values[key] ?? nabrilaStringsEn[key] ?? key;
}
