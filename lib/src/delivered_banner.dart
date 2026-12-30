import 'package:material_ui/material_ui.dart';

import 'clipboard.dart';
import 'delivery.dart';
import 'flow_tokens.g.dart';
import 'l10n.dart';
import 'my_reports.dart';
import 'report_types.dart';

/// Link of a saved report that went out after its flow was closed, shown
/// over the app until the tester closes it.
class DeliveredBanner extends StatelessWidget {
  const DeliveredBanner({
    super.key,
    required this.delivery,
    required this.result,
    required this.strings,
  });

  final ReportDelivery delivery;
  final UploadResult result;
  final NabrilaStrings strings;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 12,
      right: 12,
      top: MediaQuery.maybePaddingOf(context)?.top ?? 24,
      child: Material(
        color: FlowTokens.floatingSurface,
        elevation: 6,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  result.held
                      ? strings.linkHeld
                      : result.linkChanged
                      ? strings.linkChanged
                      : strings.deliveredLater,
                  style: const TextStyle(
                    color: FlowTokens.floatingIcon,
                    fontSize: 14,
                  ),
                ),
              ),
              _action(Icons.copy, strings.copy, () async {
                try {
                  await copySecret(result.link);
                } on Object {
                  return;
                }
                await delivery.seen(result);
              }),
              _action(Icons.ios_share, strings.share, () async {
                if (await shareLink(result.link)) await delivery.seen(result);
              }),
              _action(
                Icons.close,
                strings.close,
                () => delivery.seen(result, dismiss: true),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// An icon button that needs no `Overlay` or localizations: the scope
  /// sits above the app's `MaterialApp`, so `IconButton` tooltips would
  /// have nowhere to show.
  Widget _action(IconData icon, String label, VoidCallback onTap) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Icon(icon, color: FlowTokens.floatingIcon, size: 22),
      ),
    ),
  );
}
