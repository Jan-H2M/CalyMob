import 'package:calymob/models/operation.dart';
import 'package:calymob/widgets/installment_due_date.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() async => initializeDateFormatting('fr_FR'));

  testWidgets('shows the configured calendar date on a narrow screen', (
    tester,
  ) async {
    final installment = PaymentInstallment.fromMap({
      'id': 'first',
      'label': 'Acompte 1',
      'due_date': Timestamp.fromDate(DateTime.utc(2027, 1, 3)),
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 220,
            child: InstallmentDueDate(dueDate: installment.dueDate),
          ),
        ),
      ),
    );
    expect(find.text('Échéance : 03/01/2027'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not invent a date when none is configured', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: InstallmentDueDate(dueDate: null)),
    );
    expect(find.textContaining('Échéance'), findsNothing);
  });
}
