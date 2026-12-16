import 'package:flutter_test/flutter_test.dart';
import 'package:calymob/models/operation.dart';
import 'package:calymob/models/participant_operation.dart';
import 'package:calymob/utils/payment_plan_completeness.dart';

void main() {
  const terms = [
    PaymentInstallment(id: 'deposit', label: 'Acompte'),
    PaymentInstallment(id: 'balance', label: 'Solde'),
  ];
  ParticipantOperation person(Map<String, InstallmentPayment> payments) =>
      ParticipantOperation(
        id: 'id',
        operationId: 'event',
        membreId: 'member',
        prix: 100,
        dateInscription: DateTime(2026),
        installmentPayments: payments,
      );
  const paid = InstallmentPayment(
    status: 'paid',
    amountDue: 40,
    amountPaid: 40,
  );
  const open = InstallmentPayment(status: 'unpaid', amountDue: 60);

  test('missing and partial plans are unknown, not paid', () {
    expect(paymentPlanIsComplete(terms, [person({})]), isFalse);
    expect(
      paymentPlanIsComplete(terms, [
        person({'deposit': paid}),
      ]),
      isFalse,
    );
    expect(paymentPlanIsComplete([], [person({})]), isFalse);
  });
  test('all people must have all configured installments', () {
    final complete = person({'deposit': paid, 'balance': open});
    expect(paymentPlanIsComplete(terms, [complete]), isTrue);
    expect(paymentPlanIsComplete(terms, [complete, person({})]), isFalse);
  });
}
