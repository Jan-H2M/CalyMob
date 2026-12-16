import 'package:flutter/material.dart';

import '../utils/date_formatter.dart';

/// Term dates are calendar dates saved by CalyCompta at midnight UTC.
class InstallmentDueDate extends StatelessWidget {
  const InstallmentDueDate({super.key, required this.dueDate});

  final DateTime? dueDate;

  @override
  Widget build(BuildContext context) {
    final date = dueDate;
    if (date == null) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Text(
          'Échéance : ${DateFormatter.formatShort(date.toUtc())}',
          style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade700),
        ),
      ),
    );
  }
}
