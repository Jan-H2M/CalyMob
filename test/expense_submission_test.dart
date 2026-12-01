import 'dart:async';
import 'dart:io';

import 'package:calymob/config/firebase_config.dart';
import 'package:calymob/models/expense_claim.dart';
import 'package:calymob/providers/auth_provider.dart';
import 'package:calymob/providers/expense_provider.dart';
import 'package:calymob/providers/member_provider.dart';
import 'package:calymob/screens/expenses/create_expense_screen.dart';
import 'package:calymob/screens/expenses/edit_expense_screen.dart';
import 'package:calymob/screens/expenses/expense_detail_screen.dart';
import 'package:calymob/screens/expenses/expense_receipt_warning.dart';
import 'package:calymob/services/expense_receipt_image.dart';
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
const _jpegAsset = 'assets/images/logo-horizontal.jpg';
final _jpegBytes = File(_jpegAsset).readAsBytesSync();

class _PreparedReceipts extends ExpenseReceiptImage {
  @override
  Future<XFile> prepare(XFile file) async =>
      XFile.fromData(_jpegBytes, path: file.path);
}

FirebaseException _storageError(String code) =>
    FirebaseException(plugin: 'firebase_storage', code: code);

class _Storage extends Fake implements FirebaseStorage {
  _Storage(this.firestore);

  final _Firestore firestore;
  final attempts = <String>[];
  final paths = <String>[];
  final errors = <String, Object>{};
  final manualUploads = <String>{};
  final uploads = <_Upload>[];
  final urlCalls = <String>[];
  final committedPaths = <String>{};
  Future<String> Function(String)? urlLookup;
  int cancellations = 0;
  int unsubscribed = 0;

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
    expectSync(metadata?.contentType, 'image/jpeg');
    expectSync(path, startsWith('clubs/$_club/demandes/'));
    storage.attempts.add(file.path);
    storage.paths.add(path);
    final claimId = path.split('/')[3];
    final upload = _Upload(storage);
    storage.uploads.add(upload);
    unawaited(storage.firestore.claims.doc(claimId).get().then((claim) {
      expectSync(claim.data()?['requester_id'], _uid);
      if (storage.errors[file.path] case final error?) {
        upload.fail(error);
      } else if (!storage.manualUploads.contains(file.path)) {
        upload.succeed();
      }
    }));
    return upload;
  }

  @override
  Future<FullMetadata> getMetadata() async {
    if (storage.committedPaths.contains(path)) return _ExistingMetadata();
    throw _storageError('object-not-found');
  }

  @override
  Future<String> getDownloadURL() async {
    storage.urlCalls.add(path);
    final lookup = storage.urlLookup;
    return lookup == null ? _Storage.url(path) : await lookup(path);
  }
}

class _ExistingMetadata extends Fake implements FullMetadata {}

class _UploadSnapshot extends Fake implements TaskSnapshot {
  _UploadSnapshot(this.bytesTransferred);

  @override
  final int bytesTransferred;
}

class _Upload extends Fake implements UploadTask {
  _Upload(this.storage) {
    _events =
        StreamController.broadcast(onCancel: () => storage.unsubscribed++);
  }

  @override
  final _Storage storage;
  late final StreamController<TaskSnapshot> _events;
  final _completion = Completer<TaskSnapshot>();

  @override
  Stream<TaskSnapshot> get snapshotEvents => _events.stream;

  void progress(int bytes) => _events.add(_UploadSnapshot(bytes));

  void succeed() {
    _completion.complete(_UploadSnapshot(100));
    unawaited(_events.close());
  }

  void fail(Object error) {
    _events.addError(error);
    _completion.completeError(error);
    unawaited(_events.close());
  }

  @override
  Future<S> then<S>(
    FutureOr<S> Function(TaskSnapshot) onValue, {
    Function? onError,
  }) =>
      _completion.future.then(onValue, onError: onError);

  @override
  Future<bool> cancel() async {
    storage.cancellations++;
    if (!_completion.isCompleted) fail(_storageError('canceled'));
    return true;
  }
}

class _Firestore extends FakeFirebaseFirestore {
  Completer<void>? writeGate;
  Completer<void>? acknowledgementGate;
  Completer<void>? updateGate;
  Completer<void>? updateStarted;
  int createAttempts = 0;
  int serverReads = 0;
  int updateFailures = 0;
  int linkDenials = 0;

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
    expectSync(options?.source, Source.server);
    db.serverReads++;
    if (db.writeGate?.isCompleted == false) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
    return delegate.get(options);
  }

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) =>
      delegate.snapshots(
          includeMetadataChanges: includeMetadataChanges, source: source);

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
    expectSync(
        data.keys, unorderedEquals(['supporting_document_urls', 'updated_at']));
    if (db.updateFailures > 0) {
      db.updateFailures--;
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
    if (db.updateStarted?.isCompleted == false) db.updateStarted!.complete();
    await db.updateGate?.future;
    if ((await delegate.get()).data()?['status'] == 'approved') {
      db.linkDenials++;
      throw FirebaseException(
          plugin: 'cloud_firestore', code: 'permission-denied');
    }
    await delegate.update(data);
  }
}

class _User extends Fake implements User {
  _User(this.uid);

  @override
  final String uid;
}

class _Auth extends ChangeNotifier implements AuthProvider {
  String _currentUid = _uid;

  @override
  User get currentUser => _User(_currentUid);

  void changeAccount(String uid) {
    _currentUid = uid;
    notifyListeners();
  }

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
  Widget form, {
  _Auth? auth,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => auth ?? _Auth()),
        Provider<ExpenseReceiptImage>(create: (_) => _PreparedReceipts()),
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
  final first = XFile.fromData(_jpegBytes, path: '/first.jpg');
  final second = XFile.fromData(_jpegBytes, path: '/second.jpg');

  setUp(() {
    db = _Firestore();
    storage = _Storage(db);
    service = ExpenseService(
      firestore: db,
      storage: storage,
      firestoreTimeout: firestoreTimeout,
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
      expectSync(error.claimId, submission.claimId);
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
    expect(
        expenseReceiptWarningBody(failure, newlyCreated: true),
        "Votre demande est créée, mais 1 justificatif sur 2 n'a pas été envoyé. "
        'Réessayez dès que vous avez une bonne connexion.');
    expect(failure.failedFiles, [second]);
    expect(expenseReceiptWarningBody(failure, newlyCreated: true, web: true),
        contains('indisponible sur le Web'));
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
    expect(
        expenseReceiptWarningBody(failure, newlyCreated: true),
        "Votre demande est créée, mais 2 justificatifs sur 2 n'ont pas été envoyés. "
        'Réessayez dès que vous avez une bonne connexion.');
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
      final message = expenseReceiptWarningBody(failure, newlyCreated: true);
      expect(message,
          contains('Vérifiez le format des justificatifs et vos droits'));
      expect(message, isNot(contains('connexion')));
      expect(storage.attempts, [first.path]);
    });
  }

  test('refuses non-JPEG content before it reaches Storage', () async {
    final invalid = XFile.fromData(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]),
        path: 'image.jpg');
    final failure = await pending(submit([invalid]));
    expect(failure.failedFiles, [invalid]);
    expect(failure.hasNonNetworkFailure, isTrue);
    expect(storage.attempts, isEmpty);
  });

  testWidgets('a slow upload with steady progress finishes in one attempt',
      (tester) async {
    storage.manualUploads.add(first.path);

    final result = submit([first]);
    await tester.pump();
    for (var bytes = 10; bytes <= 30; bytes += 10) {
      await tester.pump(const Duration(seconds: 20));
      storage.uploads.single.progress(bytes);
      await tester.pump();
    }
    storage.uploads.single.succeed();
    await tester.pump();

    expect(await result, submission.claimId);
    expect(storage.attempts, [first.path]);
    expect(storage.cancellations, 0);
    expect(storage.unsubscribed, 1);
    expect((await readClaim())['supporting_document_urls'], [url(1)]);
  });

  testWidgets('cancels uploads with no new bytes and stops after three',
      (tester) async {
    storage.manualUploads.add(first.path);
    final result = pending(submit([first]));
    await tester.pump();
    for (var attempt = 1; attempt <= 3; attempt++) {
      final upload = storage.uploads.last;
      await tester.pump(const Duration(seconds: 20));
      upload.progress(1);
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));
      upload.progress(1);
      await tester.pump();
      expect(storage.cancellations, attempt - 1);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(storage.cancellations, attempt);
    }

    expect((await result).failedFiles, [first]);
    expect(storage.attempts, List.filled(3, first.path));
    expect(storage.paths.toSet(), hasLength(1));
    expect(storage.unsubscribed, 3);
  });

  testWidgets('cancels an upload at five minutes even with fresh progress',
      (tester) async {
    storage.manualUploads.add(first.path);
    final result = submit([first]);
    await tester.pump();
    for (var step = 1; step <= 14; step++) {
      await tester.pump(const Duration(seconds: 20));
      storage.uploads.single.progress(step);
      await tester.pump();
    }
    expect(storage.cancellations, 0);
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(storage.cancellations, 1);
    expect(storage.uploads, hasLength(2));
    storage.uploads.last.succeed();
    await tester.pump();

    expect(await result, submission.claimId);
    expect(storage.unsubscribed, 2);
    expect(storage.urlCalls, [storage.paths.last]);
  });

  test('retries a transient URL failure without a second putFile', () async {
    storage.urlLookup = (path) async {
      if (storage.urlCalls.length == 1) throw _storageError('unavailable');
      return _Storage.url(path);
    };

    expect(await submit([first]), submission.claimId);
    expect(storage.attempts, [first.path]);
    expect(storage.urlCalls, List.filled(2, storage.paths.single));
    expect((await readClaim())['supporting_document_urls'], [url(1)]);
  });

  testWidgets(
      'a timed-out URL stays retryable after three lookups without re-upload',
      (tester) async {
    storage.urlLookup = (_) => Completer<String>().future;
    final result = pending(submit([first]));
    await tester.pump();
    for (var attempt = 1; attempt <= 3; attempt++) {
      expect(storage.urlCalls, hasLength(attempt));
      await tester.pump(const Duration(seconds: 15));
      await tester.pump();
    }
    final failure = await result;
    expect(failure.failedFiles, isEmpty);
    expect(failure.unlinkedDocumentCount, 1);
    expect(failure.unlinkedUrls, isEmpty);
    expect(storage.cancellations, 0);

    storage.urlLookup = null;
    final retried = retry(failure);
    await tester.pump();
    expect(await retried, submission.claimId);
    expect(storage.attempts, [first.path]);
    expect(storage.urlCalls, List.filled(4, storage.paths.single));
    expect((await readClaim())['supporting_document_urls'], [url(1)]);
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
    expect(find.text('Demande non confirmée'), findsOneWidget);
    expect(find.textContaining('Votre demande est créée'), findsNothing);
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
    const good = _jpegAsset;
    const bad = 'assets/login.jpeg';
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

    expect(find.text('Justificatifs non envoyés'), findsOneWidget);
    expect(find.textContaining("1 justificatif sur 2 n'a pas été envoyé"),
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
    expect(
        find.textContaining('depuis le détail de la demande'), findsOneWidget);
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

  Future<ExpenseClaim> seedClaim({
    String owner = _uid,
    String status = 'submitted',
    List<String> urls = const [],
    List<Map<String, String>> documents = const [],
  }) async {
    final ref = db.claims.doc('existing-claim');
    await ref.set({
      'club_id': _club,
      'requester_id': owner,
      'status': status,
      'description': 'Ticket Boutique',
      'amount': 24,
      'supporting_document_urls': urls,
      'supporting_documents': documents,
    });
    return ExpenseClaim.fromFirestore(await ref.get());
  }

  Future<void> tapDetail(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await _finishTransition(tester);
  }

  Future<void> selectDetailReceipt(WidgetTester tester,
      {bool settle = true}) async {
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker, (call) async {
      expectSync(call.method, 'pickMultiImage');
      return [_jpegAsset];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    await tapDetail(tester, 'Ajouter un justificatif');
    await tester
        .tap(find.widgetWithIcon(FloatingActionButton, Icons.photo_library));
    await tester.pump();
    if (settle) {
      await _finishTransition(tester);
      await _finishTransition(tester);
    }
  }

  testWidgets(
      'adds and displays receipts on the same claim without overwriting photo_1.jpg',
      (tester) async {
    const original =
        'https://storage.test/clubs/$_club/demandes/existing-claim/photo_1.jpg';
    final claim = await seedClaim(urls: [original]);
    await _openForm(tester, service, ExpenseDetailScreen(expense: claim));
    expect(find.text('Justificatifs (1)'), findsOneWidget);

    storage.errors[_jpegAsset] = _storageError('unauthorized');
    await selectDetailReceipt(tester);
    final retryPath = storage.paths.single;
    expect(find.text('Justificatifs non envoyés'), findsOneWidget);
    expect(find.textContaining('Justificatifs ajoutés'), findsNothing);
    await tester.binding.handlePopRoute();
    await _finishTransition(tester);
    expect(find.text('Quitter la demande ?'), findsOneWidget);
    await tapDetail(tester, 'Rester');

    storage.errors.clear();
    await tapDetail(tester, "Réessayer l'envoi");
    expect(find.text('Justificatifs (2)'), findsOneWidget);
    expect(find.text('Justificatifs ajoutés à la demande.'), findsOneWidget);
    expect(storage.paths, [retryPath, retryPath]);
    expect(
        retryPath, startsWith('clubs/$_club/demandes/existing-claim/receipt_'));
    expect(retryPath, endsWith('_1.jpg'));
    expect((await readClaim())['supporting_document_urls'],
        [original, _Storage.url(retryPath)]);

    await tester.pump(const Duration(seconds: 5));
    await _finishTransition(tester);
    await selectDetailReceipt(tester);
    expect(storage.paths.last, isNot(retryPath));
    expect(find.text('Justificatifs (3)'), findsOneWidget);
    expect(db.createAttempts, 0);
  });

  test('recovers a later upload already committed when its reply was lost',
      () async {
    final claim = await seedClaim();
    storage.errors[first.path] = _storageError('unauthorized');
    late ExpenseDocumentsPending failure;
    try {
      await service.addExpenseDocuments(
        expense: claim,
        photoFiles: [first],
        isCurrentAccount: () => true,
      );
      fail('Expected incomplete later upload');
    } on ExpenseDocumentsPending catch (error) {
      failure = error;
    }
    final path = storage.paths.single;
    storage.committedPaths.add(path);
    expect(await retry(failure), claim.id);
    expect(storage.paths, [path]);
    expect(
        (await readClaim())['supporting_document_urls'], [_Storage.url(path)]);
  });

  test('permission-denied linking produces a terminal result', () async {
    final claim = await seedClaim();
    final gate = db.updateGate = Completer<void>();
    final updateStarted = db.updateStarted = Completer<void>();
    final result = service.addExpenseDocuments(
      expense: claim,
      photoFiles: [first],
      isCurrentAccount: () => true,
    );
    final failedResult = expectLater(
        result,
        throwsA(
          isA<ExpenseDocumentsPending>()
              .having((error) => error.linkDenied, 'linkDenied', isTrue),
        ));
    await updateStarted.future;
    await db.claims.doc(claim.id).update({'status': 'approved'});
    gate.complete();
    await failedResult;
    expect(db.linkDenials, 1);
    expect(storage.attempts, [first.path]);
  });

  for (final (owner, status, canAdd) in [
    ('other-member', 'submitted', false),
    (_uid, 'approved', false),
    (_uid, 'draft', true),
  ]) {
    testWidgets('receipt eligibility for $owner / $status', (tester) async {
      final claim = await seedClaim(owner: owner, status: status);
      await _openForm(tester, service, ExpenseDetailScreen(expense: claim));
      expect(find.text('Aucun justificatif reçu'), findsOneWidget);
      expect(find.text('Ajouter un justificatif'),
          canAdd ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('a switched account cannot link the in-flight receipt',
      (tester) async {
    final auth = _Auth();
    final claim = await seedClaim();
    storage.manualUploads.add(_jpegAsset);
    await _openForm(tester, service, ExpenseDetailScreen(expense: claim),
        auth: auth);
    await selectDetailReceipt(tester);
    expect(storage.attempts, [_jpegAsset]);

    auth.changeAccount('other-member');
    await tester.pump();
    storage.uploads.single.succeed();
    await _finishTransition(tester);

    expect(find.textContaining('Le compte a changé'), findsOneWidget);
    expect(find.textContaining('Justificatifs ajoutés'), findsNothing);
    expect((await readClaim())['supporting_document_urls'], isEmpty);
  });

  testWidgets('shows an admin PDF when supporting_documents is the only field',
      (tester) async {
    final claim = await seedClaim(documents: [
      {
        'url': 'https://storage.test/admin-document',
        'mimeType': 'application/pdf'
      },
    ]);
    await _openForm(tester, service, ExpenseDetailScreen(expense: claim));
    expect(find.text('Aucun justificatif reçu'), findsNothing);
    expect(find.text('Justificatifs (1)'), findsOneWidget);
    expect(find.text('PDF'), findsOneWidget);
    expect(find.byIcon(Icons.broken_image), findsNothing);
  });

  test('deduplicates admin and app documents by URL and preserves PDF metadata',
      () async {
    const pdf = 'https://storage.test/admin';
    final claim = await seedClaim(
      urls: [pdf, 'https://storage.test/member.jpg'],
      documents: [
        {'url': pdf, 'name': 'remboursement.pdf'},
        {'url': ''},
      ],
    );
    expect(claim.urlsJustificatifs, [pdf, 'https://storage.test/member.jpg']);
    expect(claim.pdfJustificatifs, {pdf});
  });

  testWidgets('approval during linking shows a terminal permission warning',
      (tester) async {
    final claim = await seedClaim();
    final gate = db.updateGate = Completer<void>();
    await _openForm(tester, service, ExpenseDetailScreen(expense: claim));
    await selectDetailReceipt(tester, settle: false);
    expect(storage.attempts, [_jpegAsset]);

    await db.claims.doc(claim.id).update({'status': 'approved'});
    gate.complete();
    await _finishTransition(tester);

    expect(find.textContaining('La demande a peut-être déjà été validée'),
        findsOneWidget);
    expect(find.text("Réessayer l'envoi"), findsNothing);
    expect(find.text('Ajouter un justificatif'), findsNothing);
    expect(find.textContaining('bonne connexion'), findsNothing);
    expect(find.textContaining('Justificatifs ajoutés'), findsNothing);
    expect(db.linkDenials, 1);
    expect((await readClaim())['supporting_document_urls'], isEmpty);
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
