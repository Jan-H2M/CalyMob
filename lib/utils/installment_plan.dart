import '../models/operation.dart';
import '../models/participant_operation.dart';

/// Opening payment lines for a registration on an event with a payment plan.
///
/// Mirrors `installmentPayments` in functions/src/inscription/eventWaitlist.js:
/// supplements are added to the first instalment with an amount, and an
/// instalment of 0 is waived. Returns an empty map when the event has no plan
/// or the tariff has no instalment amounts, so nothing is waived by mistake.
Map<String, InstallmentPayment> initialInstallmentPayments({
  required Operation operation,
  required String? tariffId,
  double supplementTotal = 0,
}) {
  if (!operation.paymentPlanEnabled || tariffId == null) return const {};
  final tariffs = operation.eventTariffs.where((t) => t.id == tariffId);
  if (tariffs.isEmpty) return const {};
  final amounts = tariffs.first.installmentAmounts;
  if (!operation.paymentInstallments.any((i) => (amounts[i.id] ?? 0) > 0)) {
    return const {};
  }

  final result = <String, InstallmentPayment>{};
  var supplementApplied = supplementTotal <= 0;
  for (final installment in operation.paymentInstallments) {
    var amount = amounts[installment.id] ?? 0;
    if (!amount.isFinite || amount < 0) amount = 0;
    if (!supplementApplied && amount > 0) {
      amount += supplementTotal;
      supplementApplied = true;
    }
    result[installment.id] = InstallmentPayment(
      status: amount > 0 ? 'unpaid' : 'waived',
      amountDue: amount,
    );
  }
  return result;
}
