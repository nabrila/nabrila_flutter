import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'clipboard.dart';
import 'flow_tokens.g.dart';
import 'l10n.dart';
import 'loop_store.dart';

/// Shares [link]; true unless the person left without choosing where.
Future<bool> shareLink(String link) async {
  try {
    final shared = await SharePlus.instance.share(ShareParams(text: link));
    return shared.status != ShareResultStatus.dismissed;
  } on Object {
    return false;
  }
}

/// Opens [showMyReports]. Not there until this phone has sent a report.
class MyReportsButton extends StatefulWidget {
  const MyReportsButton({super.key, required this.strings, required this.load});

  final NabrilaStrings strings;
  final Future<List<SentReport>> Function() load;

  @override
  State<MyReportsButton> createState() => _MyReportsButtonState();
}

class _MyReportsButtonState extends State<MyReportsButton> {
  List<SentReport> _reports = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final reports = await widget.load();
      if (mounted) setState(() => _reports = reports);
    } on Object {
      // The report being written matters more than the list of old ones.
    }
  }

  @override
  Widget build(BuildContext context) => _reports.isEmpty
      ? const SizedBox.shrink()
      : TextButton.icon(
          onPressed: () => showMyReports(context, widget.strings, _reports),
          icon: const Icon(Icons.history),
          label: Text('${widget.strings.myReports} (${_reports.length})'),
        );
}

/// The reports this phone sent, each with Copy and Share. The links are never
/// shown (CL-26).
Future<void> showMyReports(
  BuildContext context,
  NabrilaStrings strings,
  List<SentReport> reports,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.75,
    ),
    child: SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 0, 8, 20),
        children: [
          Semantics(
            header: true,
            child: Text(
              strings.myReports,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            strings.myReportsHint,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: FlowTokens.textSoft),
          ),
          const SizedBox(height: 8),
          for (final report in reports) _Row(strings: strings, report: report),
        ],
      ),
    ),
  ),
);

class _Row extends StatefulWidget {
  const _Row({required this.strings, required this.report});

  final NabrilaStrings strings;
  final SentReport report;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _copied = false;

  Future<void> _copy() async {
    try {
      await copySecret(widget.report.link);
      if (mounted) setState(() => _copied = true);
    } on Object {
      // Nothing says it was copied; Share is right beside it.
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(whenSent(widget.report.sentAt))),
      IconButton(
        onPressed: _copy,
        tooltip: _copied ? widget.strings.copied : widget.strings.copy,
        icon: Icon(_copied ? Icons.check : Icons.copy),
      ),
      IconButton(
        onPressed: () => shareLink(widget.report.link),
        tooltip: widget.strings.share,
        icon: Icon(Icons.adaptive.share),
      ),
    ],
  );
}

/// `2026-12-24 15:43`, in the phone's time: read the same in every language.
String whenSent(DateTime at) {
  final t = at.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)}';
}
