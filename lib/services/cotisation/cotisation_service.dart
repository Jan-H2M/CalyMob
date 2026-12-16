import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../models/cotisation/cotisation_models.dart';

typedef CotisationPaymentOptions = ({
  String period,
  bool alreadyCovered,
  bool hasPendingConflict,
  List<CotisationPayment> legacyPayments,
});

class CotisationService {
  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;

  CotisationService({
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _functions =
            functions ?? FirebaseFunctions.instanceFor(region: 'europe-west1');

  Stream<MembershipSeason?> watchActiveSeason(String clubId) {
    return _firestore
        .collection('clubs')
        .doc(clubId)
        .collection('membership_seasons')
        .where('is_active', isEqualTo: true)
        .limit(1)
        .snapshots()
        .map((snapshot) {
      if (snapshot.docs.isEmpty) return null;
      return MembershipSeason.fromFirestore(snapshot.docs.first);
    });
  }

  Stream<List<CotisationPayment>> watchMyPayments({
    required String clubId,
    required String memberId,
  }) {
    return _firestore
        .collection('clubs')
        .doc(clubId)
        .collection('cotisation_payments')
        .where('memberId', isEqualTo: memberId)
        .snapshots()
        .map((snapshot) {
      final payments =
          snapshot.docs.map(CotisationPayment.fromFirestore).toList();
      payments.sort((a, b) => b.id.compareTo(a.id));
      return payments;
    });
  }

  Future<CotisationPaymentOptions> getPaymentOptions(
      String clubId, String seasonId) async {
    final result =
        await _functions.httpsCallable('getCotisationPaymentOptions').call({
      'clubId': clubId,
    });
    final data = Map<String, dynamic>.from(result.data as Map);
    final period = data['period'];
    if (data['seasonId'] != seasonId ||
        (period != 'jan_dec' && period != 'sept_dec')) {
      throw StateError('The active cotisation period changed');
    }
    return (
      period: period as String,
      alreadyCovered: data['alreadyCovered'] == true,
      hasPendingConflict: data['hasPendingConflict'] == true,
      legacyPayments: (data['legacyPayments'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => CotisationPayment(
                id: item['id']?.toString() ?? '',
                status: item['status']?.toString() ?? '',
                communication: item['communication']?.toString() ?? '',
                amount: (item['amount'] as num?)?.toDouble() ?? 0,
                seasonLabel: '',
                seasonId: seasonId,
                tariffLabel: item['tariffLabel']?.toString() ?? '',
                tariffCode: item['tariffCode']?.toString() ?? '',
                period: item['period']?.toString() ?? 'jan_dec',
                iban: item['iban']?.toString(),
                bankTransactionId: item['bankTransactionId']?.toString(),
                emailSentAt:
                    DateTime.tryParse(item['emailSentAt']?.toString() ?? ''),
              ))
          .toList(),
    );
  }

  Future<String> createPayment(
    String clubId, {
    required String period,
    required String seasonId,
    required String tariffCode,
    required String? observedPendingPaymentId,
    required List<String> observedPaidPaymentIds,
    required int expectedAmountCents,
    bool cancelPending = false,
    bool resendEmail = false,
  }) async {
    final result =
        await _functions.httpsCallable('createCotisationPayment').call({
      'clubId': clubId,
      'period': period,
      'seasonId': seasonId,
      'tariffCode': tariffCode,
      'observedPendingPaymentId': observedPendingPaymentId,
      'observedPaidPaymentIds': observedPaidPaymentIds,
      'expectedAmountCents': expectedAmountCents,
      if (cancelPending) 'cancelPending': true,
      if (resendEmail) 'resendEmail': true,
    });
    final data = Map<String, dynamic>.from(result.data as Map);
    if (data['status'] == 'already_covered') return 'already_covered';
    if (data['status'] == 'cancelled_pending') return 'cancelled_pending';
    return data['emailDelivery']?.toString() ?? 'not_sent';
  }
}
