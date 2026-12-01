import 'dart:async';
import 'dart:io';

import 'package:calymob/config/firebase_config.dart';
import 'package:calymob/models/expense_claim.dart';
import 'package:calymob/providers/auth_provider.dart';
import 'package:calymob/providers/expense_provider.dart';
import 'package:calymob/providers/member_provider.dart';
import 'package:calymob/screens/expenses/create_expense_screen.dart';
import 'package:calymob/screens/expenses/edit_expense_screen.dart';
import 'package:calymob/services/expense_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

const _club = FirebaseConfig.defaultClubId;
const _claimsPath = 'clubs/$_club/expense_claims';
const _uid = 'member';

FirebaseException _storageError(String code) =>
    FirebaseException(plugin: 'firebase_storage', code: code);

class _Storage extends Fake implements FirebaseStorage {
  _Storage(this.firestore);

  final _Firestore firestore;
  final attempts = <String>[];
  final paths = <String>[];
  final errors = <String, Object>{};
  final stuck = <String>{};
  int cancellations = 0;

  @override
  Reference ref([String? path]) => _StorageRef(this, path!);

  static String url(String path) => 'https://storage.test/$path';
}

class _StorageRef extends Fake implements Reference {
  _StorageRef(this.storage, this.path);

  @override
  final _Storage storage;
  final String path;

  @override
  UploadTask putFile(File file, [SettableMetadata? metadata]) {
    expect(metadata?.contentType, 'image/jpeg');
    expect(path, startsWith('clubs/$_club/demandes/'));
    storage.attempts.add(file.path);
    storage.paths.add(path);
    final claimId = path.split('/')[3];
    return _Upload(storage, () async {
      final claim = await storage.firestore.claims.doc(claimId).get();
      expect(claim.data()?['requester_id'], _uid);
      if (storage.errors[file.path] case final error?) throw error;
      if (storage.stuck.contains(file.path)) {
        return Completer<TaskSnapshot>().future;
      }
      return _UploadSnapshot();
    }());
  }

  @override
  Future<String> getDownloadURL() async => _Storage.url(path);
}

class _UploadSnapshot extends Fake implements TaskSnapshot {}

class _Upload extends Fake implements UploadTask {
  _Upload(this.storage, this.completion);

  @override
  final _Storage storage;
  final Future<TaskSnapshot> completion;

  @override
  Future<S> then<S>(
    FutureOr<S> Function(TaskSnapshot) onValue, {
    Function? onError,
  }) =>
      completion.then(onValue, onError: onError);

  @override
  Future<bool> cancel() async {
    storage.cancellations++;
    return true;
  }
}

class _Firestore extends FakeFirebaseFirestore {
  Completer<void>? writeGate;
  Completer<void>? acknowledgementGate;
  Completer<void>? updateGate;
  int createAttempts = 0;
  int serverReads = 0;
  int updateFailures = 0;

  CollectionReference<Map<String, dynamic>> get claims =>
      super.collection(_claimsPath);

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      path == _claimsPath ? _ClaimCollection(this) : super.collection(path);
}

// ignore: subtype_of_sealed_class
class _ClaimCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _ClaimCollection(this.db);

  final _Firestore db;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _ClaimReference(db, db.claims.doc(path));
}

// ignore: subtype_of_sealed_class
class _ClaimReference extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _ClaimReference(this.db, this.delegate);

  final _Firestore db;
  final DocumentReference<Map<String, dynamic>> delegate;

  @override
  String get id => delegate.id;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    expect(options?.source, Source.server);
    db.serverReads++;
    if (db.writeGate?.isCompleted == false) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
    return delegate.get(options);
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    db.createAttempts++;
    await db.writeGate?.future;
    if ((await delegate.get()).exists) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
    }
    await delegate.set(data, options);
    await db.acknowledgementGate?.future;
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    expect(
        data.keys, unorderedEquals(['supporting_document_urls', 'updated_at']));
    if (db.updateFailures > 0) {
      db.updateFailures--;
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
    await db.updateGate?.future;
    await delegate.update(data);
  }
}

class _User extends Fake implements User {
  @override
  String get uid => _uid;
}

class _Auth extends ChangeNotifier implements AuthProvider {
  @override
  User get currentUser => _User();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Member extends ChangeNotifier implements MemberProvider {
  @override
  String get displayName => 'Membre test';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _openForm(
  WidgetTester tester,
  ExpenseService service,
  Widget form,
) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
        ChangeNotifierProvider<MemberProvider>(create: (_) => _Member()),
        ChangeNotifierProvider(
          create: (_) => ExpenseProvider(expenseService: service),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => form),
              ),
              child: const Text('Ouvrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Ouvrir'));
  await _finishTransition(tester);
}

Future<void> _finishTransition(WidgetTester tester) async {
  // The expense form's background animates continuously.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _press(WidgetTester tester, String label) async {
  final button = find.widgetWithText(FloatingActionButton, label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await _finishTransition(tester);
}

void main() {
  setUpAll(() => initializeDateFormatting('fr_FR'));

  late _Firestore db;
  late _Storage storage;
  late ExpenseService service;
  late ExpenseClaimSubmission submission;
  const firestoreTimeout = Duration(milliseconds: 50);
  final first = XFile('/first.jpg');
  final second = XFile('/second.jpg');

  setUp(() {
    db = _Firestore();
    storage = _Storage(db);
    service = ExpenseService(
      firestore: db,
      storage: storage,
      firestoreTimeout: firestoreTimeout,
      uploadTimeout: const Duration(milliseconds: 10),
      retryDelay: Duration.zero,
    );
    submission = service.startExpenseSubmission(_club, _uid);
  });

  String url(int index) => _Storage.url(
      'clubs/$_club/demandes/${submission.claimId}/photo_$index.jpg');

  Future<String> submit(List<XFile> files,
          {bool Function()? isCurrentAccount}) =>
      service.createExpenseClaim(
        submission: submission,
        isCurrentAccount: isCurrentAccount ?? () => true,
        userName: 'Membre test',
        montant: 24,
        description: 'Entrées du site',
        dateDepense: DateTime(2026, 11, 24),
        photoFiles: files,
      );

  Future<ExpenseDocumentsPending> pending(Future<String> request) async {
    try {
      await request;
    } on ExpenseDocumentsPending catch (error) {
      expect(error.claimId, submission.claimId);
      return error;
    }
    throw TestFailure('Expected an incomplete receipt submission');
  }

  Future<String> retry(ExpenseDocumentsPending failure) =>
      service.retryExpenseDocuments(failure, isCurrentAccount: () => true);

  Future<Map<String, dynamic>> readClaim() async =>
      (await db.claims.get()).docs.single.data();

  test('creates the claim before uploading and stores all receipt URLs',
      () async {
    expect(await submit([first, second]), submission.claimId);
    final claim = await readClaim();
    expect(claim['source'], 'mobile');
    expect(claim['supporting_document_urls'], [url(1), url(2)]);
    expect(storage.attempts, [first.path, second.path]);
  });

  test('stores one good receipt immediately and retries only the failed file',
      () async {
    storage.errors[second.path] = _storageError('retry-limit-exceeded');

    final failure = await pending(submit([first, second]));
    expect(failure.uploadedUrls, [url(1)]);
    expect(failure.failedFiles, [second]);
    expect(failure.unlinkedUrls, isEmpty);
    expect((await readClaim())['supporting_document_urls'], [url(1)]);
    expect(
        storage.attempts, [first.path, second.path, second.path, second.path]);

    storage.errors.clear();
    expect(await retry(failure), submission.claimId);
    expect(storage.attempts.where((path) => path == first.path), hasLength(1));
    expect((await readClaim())['supporting_document_urls'], [url(1), url(2)]);
  });

  test('retries all failed files on the same claim', () async {
    for (final file in [first, second]) {
      storage.errors[file.path] = _storageError('unavailable');
    }
    final failure = await pending(submit([first, second]));
    expect(failure.failedFiles, [first, second]);
    expect(failure.uploadedUrls, isEmpty);
    expect((await readClaim())['supporting_document_urls'], isEmpty);

    storage.errors.clear();
    expect(await retry(failure), submission.claimId);
    expect(db.createAttempts, 1);
    expect((await readClaim())['supporting_document_urls'], [url(1), url(2)]);
  });

  test('retries a rejected URL update without uploading the file again',
      () async {
    db.updateFailures = 1;
    final failure = await pending(submit([first]));
    expect(failure.failedFiles, isEmpty);
    expect(failure.uploadedUrls, [url(1)]);
    expect(failure.unlinkedUrls, [url(1)]);

    await db.claims.doc(submission.claimId).update({
      'supporting_document_urls': ['https://storage.test/other-receipt'],
    });
    expect(await retry(failure), submission.claimId);
    expect(storage.attempts, [first.path]);
    expect((await readClaim())['supporting_document_urls'], [
      'https://storage.test/other-receipt',
      url(1),
    ]);
  });

  test('retries a timed-out URL update without duplicating a queued URL',
      () async {
    final gate = db.updateGate = Completer<void>();
    final failure = await pending(submit([first]));
    expect(failure.unlinkedUrls, [url(1)]);

    final retried = retry(failure);
    gate.complete();
    expect(await retried, submission.claimId);
    expect(storage.attempts, [first.path]);
    expect((await readClaim())['supporting_document_urls'], [url(1)]);
  });

  for (final code in ['unauthorized', 'invalid-argument']) {
    test('does not retry a Storage $code error', () async {
      storage.errors[first.path] = _storageError(code);
      final failure = await pending(submit([first]));
      expect(failure.failedFiles, [first]);
      expect(storage.attempts, [first.path]);
    });
  }

  test('cancels each stuck upload attempt and stops after three', () async {
    storage.stuck.add(first.path);

    final failure = await pending(submit([first]));
    expect(failure.failedFiles, [first]);
    expect(storage.attempts, List.filled(3, first.path));
    expect(storage.paths.toSet(), hasLength(1));
    expect(storage.cancellations, 3);
  });

  test('stops before uploading if the account changes during creation',
      () async {
    final gate = db.writeGate = Completer<void>();
    var accountMatches = true;
    final result = submit([first], isCurrentAccount: () => accountMatches);
    accountMatches = false;
    gate.complete();

    await expectLater(result, throwsStateError);
    expect(db.createAttempts, 1);
    expect(storage.attempts, isEmpty);
  });

  test(
      'confirms an existing claim after two offline presses and appends receipts',
      () async {
    final writeGate = db.writeGate = Completer<void>();
    final acknowledgement = db.acknowledgementGate = Completer<void>();
    final reference = db.claims.doc(submission.claimId);
    final committed = reference.snapshots().firstWhere((doc) => doc.exists);

    for (var press = 0; press < 2; press++) {
      await expectLater(
          submit([first]), throwsA(isA<ExpenseClaimNetworkException>()));
    }
    expect(storage.attempts, isEmpty);
    expect(db.createAttempts, 1);
    expect(db.serverReads, 1);

    writeGate.complete();
    await committed;
    await reference.update({
      'supporting_document_urls': ['https://storage.test/other-receipt'],
    });
    expect(await submit([first]), submission.claimId);
    expect(db.createAttempts, 1);
    expect(db.serverReads, 2);
    acknowledgement.complete();
    expect((await readClaim())['supporting_document_urls'], [
      'https://storage.test/other-receipt',
      url(1),
    ]);
  });

  testWidgets('a second offline submit press in the form creates one claim',
      (tester) async {
    final writeGate = db.writeGate = Completer<void>();
    await _openForm(tester, service, const CreateExpenseScreen());
    await tester.enterText(find.byType(TextFormField).at(0), '24');
    await tester.enterText(find.byType(TextFormField).at(1), 'Entrées du site');
    await _press(tester, 'Soumettre');
    expect(find.textContaining('Connexion indisponible'), findsOneWidget);
    await _press(tester, 'Réessayer');
    expect(find.textContaining('Connexion indisponible'), findsOneWidget);
    expect(db.createAttempts, 1);
    expect(db.serverReads, 1);

    writeGate.complete();
    await tester.pump();
    await _press(tester, 'Réessayer');
    await _finishTransition(tester);
    expect(find.byType(CreateExpenseScreen), findsNothing);
    expect(find.textContaining('Demande créée avec succès'), findsOneWidget);
    expect((await db.claims.get()).docs, hasLength(1));
    expect(db.createAttempts, 1);
  });

  testWidgets(
      'keeps an incomplete Boutique claim open and warns before leaving',
      (tester) async {
    const good = 'assets/images/logo-horizontal.jpg';
    const bad = 'assets/images/logo-vertical.png';
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'pickMultiImage');
      return [good, bad];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    storage.errors[bad] = _storageError('unauthorized');

    await _openForm(
      tester,
      service,
      const CreateExpenseScreen(boutiqueBatchId: 'batch-test'),
    );
    await tester.enterText(find.byType(TextFormField).at(0), '24');
    await tester.enterText(find.byType(TextFormField).at(1), 'Ticket Boutique');
    await _press(tester, 'Soumettre');
    expect(find.textContaining('ajoutez le ticket'), findsOneWidget);
    expect(db.createAttempts, 0);
    await tester.pump(const Duration(seconds: 5));
    await _finishTransition(tester);

    final gallery =
        find.widgetWithIcon(FloatingActionButton, Icons.photo_library);
    await tester.ensureVisible(gallery);
    await tester.tap(gallery);
    await _finishTransition(tester);
    await _press(tester, 'Soumettre');
    await _finishTransition(tester);

    expect(find.textContaining('1 justificatif n’a pas été envoyé'),
        findsOneWidget);
    expect(find.textContaining('Demande créée avec succès'), findsNothing);
    expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .every((field) => field.readOnly),
        isTrue);
    expect(tester.widget<FloatingActionButton>(gallery).onPressed, isNull);
    expect((await readClaim())['boutique_supplier_batch_id'], 'batch-test');

    await tester.binding.handlePopRoute();
    await _finishTransition(tester);
    expect(find.text('Quitter la demande ?'), findsOneWidget);
    await tester.tap(find.text('Rester'));
    await _finishTransition(tester);

    storage.errors.clear();
    await _press(tester, "Réessayer l'envoi");
    await _finishTransition(tester);
    expect(find.byType(CreateExpenseScreen), findsNothing);
    expect(db.createAttempts, 1);
    expect(storage.attempts, [good, bad, bad]);
    expect((await readClaim())['supporting_document_urls'], hasLength(2));
  });

  for (final editing in [false, true]) {
    testWidgets(
        'clears each validation error on typing (${editing ? 'edit' : 'create'})',
        (tester) async {
      final now = DateTime.now();
      await _openForm(
        tester,
        service,
        editing
            ? EditExpenseScreen(
                expense: ExpenseClaim(
                  id: 'existing',
                  clubId: _club,
                  demandeurId: _uid,
                  montant: 24,
                  description: 'Entrées du site',
                  statut: 'soumis',
                  dateDepense: now,
                  dateDemande: now,
                ),
              )
            : const CreateExpenseScreen(),
      );
      const error = 'Description trop courte (min 5 caractères)';
      final amount = find.byType(TextFormField).at(0);
      final description = find.byType(TextFormField).at(1);
      expect(find.text(error), findsNothing);
      expect(find.text('Le montant est requis'), findsNothing);
      expect(find.text('La description est requise'), findsNothing);

      await tester.enterText(amount, '0');
      await tester.enterText(description, 'Ab');
      await _press(tester, editing ? 'Enregistrer' : 'Soumettre');
      expect(find.text(error), findsOneWidget);
      expect(find.text('Montant invalide'), findsOneWidget);

      await tester.ensureVisible(description);
      await tester.enterText(description, 'Entrées du site');
      await tester.pump();
      expect(find.text(error), findsNothing);
      expect(find.text('Montant invalide'), findsOneWidget);

      await tester.ensureVisible(amount);
      await tester.enterText(amount, '24,50');
      await tester.pump();
      expect(find.text('Montant invalide'), findsNothing);
    });
  }
}
