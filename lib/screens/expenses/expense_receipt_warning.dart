import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../services/expense_service.dart';

String expenseReceiptWarningBody(
  ExpenseDocumentsPending pending, {
  required bool newlyCreated,
  bool web = kIsWeb,
}) {
  final failed = pending.failedFiles.length;
  final unlinked = pending.unlinkedDocumentCount;
  final created = newlyCreated ? 'Votre demande est créée.' : '';
  if (pending.linkDenied) {
    return [
      if (newlyCreated) created,
      ExpenseDocumentsPending.linkDeniedMessage
    ].join(' ');
  }
  if (web) {
    return [
      if (newlyCreated) created,
      'L’envoi de justificatifs est indisponible sur le Web.',
      'Vous pouvez les ajouter depuis le détail de la demande dans l’application mobile.',
    ].join(' ');
  }
  final parts = <String>[];
  if (failed > 0) {
    final subject = failed == 1
        ? "1 justificatif sur ${pending.totalDocuments} n'a pas été envoyé."
        : "$failed justificatifs sur ${pending.totalDocuments} n'ont pas été envoyés.";
    parts
        .add(newlyCreated ? 'Votre demande est créée, mais $subject' : subject);
    parts.add(pending.hasNonNetworkFailure
        ? 'Vérifiez le format des justificatifs et vos droits d’accès avant de réessayer.'
        : 'Réessayez dès que vous avez une bonne connexion.');
  } else if (newlyCreated) {
    parts.add(created);
  }
  if (unlinked == 1) {
    parts.add('1 justificatif envoyé reste à joindre à la demande.');
  } else if (unlinked > 1) {
    parts
        .add('$unlinked justificatifs envoyés restent à joindre à la demande.');
  }
  return parts.join(' ');
}

Future<bool?> confirmLeaveWithReceipts(BuildContext context, String message) =>
    showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Quitter la demande ?'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Rester'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Quitter'),
          ),
        ],
      ),
    );

class ExpenseReceiptWarning extends StatefulWidget {
  const ExpenseReceiptWarning(
      {super.key, required this.title, required this.body});

  final String title;
  final String body;

  @override
  State<ExpenseReceiptWarning> createState() => _ExpenseReceiptWarningState();
}

class _ExpenseReceiptWarningState extends State<ExpenseReceiptWarning> {
  @override
  void initState() {
    super.initState();
    _scrollIntoView();
  }

  @override
  void didUpdateWidget(ExpenseReceiptWarning oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title || oldWidget.body != widget.body) {
      _scrollIntoView();
    }
  }

  void _scrollIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.6,
        duration: const Duration(milliseconds: 220),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    const foreground = Color(0xFF78350F);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF3C4),
          border: Border.all(color: const Color(0xFFF59E0B)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.warning_amber_rounded, color: foreground),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.title,
                      style: const TextStyle(
                        color: foreground,
                        fontWeight: FontWeight.bold,
                      )),
                  const SizedBox(height: 4),
                  Text(widget.body, style: const TextStyle(color: foreground)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
