import '../models/operation.dart';
import '../models/participant_operation.dart';

/// A missing personal entry is unknown, not a paid or zero-value installment.
bool paymentPlanIsComplete(
  List<PaymentInstallment> installments,
  Iterable<ParticipantOperation> participants,
) {
  if (installments.isEmpty) return false;
  final configuredIds = installments.map((item) => item.id).toSet();
  if (configuredIds.length != installments.length || configuredIds.contains('')) return false;
  return participants.every(
    (person) => !person.isPaymentInManualReview &&
        !person.isPaidAwaitingBank &&
        person.installmentPayments.keys.every(configuredIds.contains) &&
        installments.every(
      (installment) =>
          installment.id.isNotEmpty &&
          (person.installmentPayments[installment.id]?.hasValidPaymentData ?? false) &&
          (!person.isPaymentSettled ||
              ['paid', 'waived'].contains(person.installmentPayments[installment.id]?.status)),
    ),
  );
}

/// A group can pay only its earliest known open installment.
String? firstPayableGroupInstallment(
  List<PaymentInstallment> installments,
  List<ParticipantOperation> participants,
) {
  if (!paymentPlanIsComplete(installments, participants)) return null;
  for (final installment in installments) {
    for (final person in participants) {
      final payment = person.installmentPayments[installment.id]!;
      if (!person.isPaymentSettled && payment.amountDue > 0 &&
          payment.status != 'paid' && payment.status != 'waived') {
        return installment.id;
      }
    }
  }
  return null;
}
