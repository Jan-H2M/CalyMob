import 'package:calymob/services/operation_service.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const clubId = 'club';
  const operationId = 'event';
  late FakeFirebaseFirestore firestore;
  late OperationService service;

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    service = OperationService(firestore: firestore);
    await firestore.doc('clubs/$clubId/operations/$operationId').set({
      'type': 'evenement',
      'titre': 'Vodelée',
      'statut': 'brouillon',
    });
  });

  Future<void> addInscription(String id, [String? status]) => firestore
      .doc('clubs/$clubId/operations/$operationId/inscriptions/$id')
      .set({if (status != null) 'registration_status': status});

  Future<String?> statut() async =>
      (await firestore.doc('clubs/$clubId/operations/$operationId').get())
          .data()?['statut'] as String?;

  test('counts waitlisted but not canceled inscriptions', () async {
    await addInscription('a');
    await addInscription('b', 'waitlisted');
    await addInscription('c', 'canceled');

    expect(await service.countActiveInscriptions(clubId, operationId), 2);
  });

  test('removes an event without inscriptions', () async {
    await service.removeOperation(
      clubId: clubId,
      operationId: operationId,
      actorId: 'uid',
      actorName: 'Sébastien',
    );

    final data =
        (await firestore.doc('clubs/$clubId/operations/$operationId').get())
            .data()!;
    expect(data['statut'], 'supprime');
    expect(data['canceled_by'], 'uid');
    expect(data['canceled_source'], 'calymob');
  });

  test('removes an event whose only inscriptions are canceled', () async {
    await addInscription('c', 'canceled');

    await service.removeOperation(
      clubId: clubId,
      operationId: operationId,
      actorId: 'uid',
      actorName: 'Sébastien',
    );

    expect(await statut(), 'supprime');
  });

  test('refuses to remove an event with an inscription', () async {
    await addInscription('a');

    await expectLater(
      service.removeOperation(
        clubId: clubId,
        operationId: operationId,
        actorId: 'uid',
        actorName: 'Sébastien',
      ),
      throwsA(isA<OperationHasInscriptionsException>()
          .having((e) => e.count, 'count', 1)),
    );
    expect(await statut(), 'brouillon');
  });
}
