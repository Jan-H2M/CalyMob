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
  test('QR-only or malformed records never imply payment or a zero balance', () {
    final qrOnly = InstallmentPayment.fromMap({'status': 'qr_sent'});
    final unknown = InstallmentPayment.fromMap({'status': 'mystery', 'amount_due': 10});
    final free = InstallmentPayment.fromMap({'status': 'waived', 'amount_due': 0});
    expect(paymentPlanIsComplete(terms, [person({'deposit': qrOnly, 'balance': open})]), isFalse);
    expect(paymentPlanIsComplete(terms, [person({'deposit': unknown, 'balance': open})]), isFalse);
    expect(paymentPlanIsComplete(terms, [person({'deposit': free, 'balance': open})]), isTrue);
  });
  test('partial or undocumented payments require review before offering payment', () {
    for (final record in [
      {'status':'paid', 'amount_due':100, 'amount_paid':20},
      {'status':'unpaid', 'amount_due':100, 'amount_paid':20},
      {'status':'paid', 'amount_due':100},
    ]) {
      final payment = InstallmentPayment.fromMap(record);
      expect(paymentPlanIsComplete(terms, [person({'deposit':payment, 'balance':open})]), isFalse);
    }
    final fullyPaid = InstallmentPayment.fromMap({'status':'paid', 'amount_due':100, 'amount_paid':100});
    expect(paymentPlanIsComplete(terms, [person({'deposit':fullyPaid, 'balance':open})]), isTrue);
  });
  test('a paid parent can pay the first open guest installment', () {
    final parent = ParticipantOperation(id:'parent',operationId:'event',membreId:'member',
      prix:100,paye:true,dateInscription:DateTime(2026),
      installmentPayments:{'deposit':paid,'balance':paid});
    final guest = ParticipantOperation(id:'guest',operationId:'event',membreId:'guest',
      prix:100,isGuest:true,parentInscriptionId:'parent',dateInscription:DateTime(2026),
      installmentPayments:{'deposit':open,'balance':open});
    expect(firstPayableGroupInstallment(terms,[parent,guest]),'deposit');
    expect(firstPayableGroupInstallment(terms,[parent]),isNull);
    expect(firstPayableGroupInstallment(terms,[parent,guest.copyWith(paymentStatus:'manual_review')]),isNull);
    expect(firstPayableGroupInstallment(terms,[parent,guest.copyWith(paymentStatus:'pending_bank')]),isNull);
    expect(firstPayableGroupInstallment(terms,[parent,guest.copyWith(installmentPayments:{'balance':open})]),isNull);
  });
  test('a paid flag with an open personal installment requires review', () {
    final inconsistent = ParticipantOperation(id:'member',operationId:'event',membreId:'member',
      prix:100,paye:true,dateInscription:DateTime(2026),
      installmentPayments:{'deposit':open,'balance':paid});
    expect(paymentPlanIsComplete(terms,[inconsistent]),isFalse);
  });
  test('unconfigured personal installments require review', () {
    final oldLine = person({'deposit':paid,'balance':paid,'legacy':open});
    expect(paymentPlanIsComplete(terms,[oldLine]),isFalse);
    expect(firstPayableGroupInstallment(terms,[oldLine]),isNull);
  });
}
