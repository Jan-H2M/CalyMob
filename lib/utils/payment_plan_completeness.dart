import '../models/operation.dart';
import '../models/participant_operation.dart';

/// A missing personal entry is unknown, not a paid or zero-value installment.
bool paymentPlanIsComplete(
  List<PaymentInstallment> installments,
  Iterable<ParticipantOperation> participants,
) {
  if (installments.isEmpty) return false;
  return participants.every(
    (person) => installments.every(
      (installment) =>
          installment.id.isNotEmpty &&
          (person.installmentPayments[installment.id]?.hasValidPaymentData ?? false),
    ),
  );
}
