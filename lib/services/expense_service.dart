import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import '../models/expense_claim.dart';
import 'expense_receipt_image.dart';

/// One client-generated document ID and creation write per form.
class ExpenseClaimSubmission {
  ExpenseClaimSubmission._(
    this._reference,
    this._clubId,
    this._userId, {
    String photoPrefix = 'photo_',
  }) : _photoPrefix = photoPrefix;

  final DocumentReference<Map<String, dynamic>> _reference;
  final String _clubId;
  final String _userId;
  Future<void>? _createWrite;
  bool _confirmed = false;
  final String _photoPrefix;
  final _startedAdditionalUploads = <String>{};

  String get claimId => _reference.id;
}

class ExpenseClaimNetworkException implements Exception {
  const ExpenseClaimNetworkException();

  @override
  String toString() =>
      'Connexion indisponible. La création de la demande n’a pas pu être '
      'confirmée. Vérifiez votre connexion, puis réessayez.';
}

/// A created claim whose receipts still need to be uploaded or linked.
class ExpenseDocumentsPending implements Exception {
  ExpenseDocumentsPending._(
    this._submission,
    Map<int, XFile> failedUploads,
    List<String> pendingDownloadPaths,
    List<String> uploadedUrls,
    List<String> unlinkedUrls, {
    required this.totalDocuments,
    this.hasNonNetworkFailure = false,
    this.linkDenied = false,
  })  : _failedUploads = Map.unmodifiable(failedUploads),
        _pendingDownloadPaths = List.unmodifiable(pendingDownloadPaths),
        uploadedUrls = List.unmodifiable(uploadedUrls),
        unlinkedUrls = List.unmodifiable(unlinkedUrls);

  final ExpenseClaimSubmission _submission;
  final Map<int, XFile> _failedUploads;
  final List<String> _pendingDownloadPaths;
  final List<String> uploadedUrls;
  final List<String> unlinkedUrls;
  final int totalDocuments;
  final bool hasNonNetworkFailure;
  final bool linkDenied;
  static const linkDeniedMessage =
      'Impossible de joindre les justificatifs. La demande a peut-être déjà été validée '
      'ou vous n’avez plus le droit de la modifier.';

  String get claimId => _submission.claimId;
  Iterable<XFile> get failedFiles => _failedUploads.values;
  int get unlinkedDocumentCount =>
      _pendingDownloadPaths.length + unlinkedUrls.length;
}

/// Service de gestion des demandes de remboursement.
///
/// Stap 6 van de legacy-migratie: de app gebruikt nu de CANONICAL-collectie
/// `expense_claims` (Engelse veldnamen) i.p.v. de legacy `demandes_remboursement`.
/// De server-side reverse-mirror houdt de oude map synchroon voor leden die nog
/// een oudere app-versie draaien. De app schrijft GEEN `_sync` (server-eigendom);
/// `source: 'mobile'` blijft wél meegegeven zodat de bevestigingsmail werkt.
class ExpenseService {
  final FirebaseFirestore _firestore;

  final FirebaseStorage? _storage;
  final Duration _firestoreTimeout;
  final Duration _retryDelay;

  ExpenseService({
    FirebaseFirestore? firestore,
    FirebaseStorage? storage,
    Duration firestoreTimeout = const Duration(seconds: 10),
    Duration retryDelay = const Duration(milliseconds: 250),
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _storage = storage,
        _firestoreTimeout = firestoreTimeout,
        _retryDelay = retryDelay;

  static const String _collection = 'expense_claims';
  static const _uploadStallTimeout = Duration(seconds: 30);
  static const _uploadAttemptLimit = Duration(minutes: 5);
  static const _downloadUrlTimeout = Duration(seconds: 15);
  static const _cancelTimeout = Duration(seconds: 5);

  /// Stream des demandes de l'utilisateur
  Stream<List<ExpenseClaim>> getUserExpensesStream(
    String clubId,
    String userId,
  ) {
    return _firestore
        .collection('clubs/$clubId/$_collection')
        .where('requester_id', isEqualTo: userId)
        .snapshots()
        .map((snapshot) {
          final expenses = snapshot.docs
              .map((doc) => ExpenseClaim.fromFirestore(doc))
              .toList();
          expenses.sort((a, b) => b.dateDemande.compareTo(a.dateDemande));
          debugPrint(
            '💸 ${expenses.length} demandes chargées pour user $userId',
          );
          return expenses;
        });
  }

  /// Stream des demandes en attente d'approbation (statuts canonical)
  Stream<List<ExpenseClaim>> getPendingApprovalsStream(
    String clubId,
    String currentUserId,
  ) {
    return _firestore
        .collection('clubs/$clubId/$_collection')
        .where('status', whereIn: ['submitted', 'pending_approval'])
        .snapshots()
        .map((snapshot) {
          final expenses = snapshot.docs
              .map((doc) => ExpenseClaim.fromFirestore(doc))
              .toList();
          expenses.sort((a, b) => b.dateDemande.compareTo(a.dateDemande));
          debugPrint('✅ ${expenses.length} demandes en attente d\'approbation');
          return expenses;
        });
  }

  ExpenseClaimSubmission startExpenseSubmission(String clubId, String userId) {
    return ExpenseClaimSubmission._(
      _firestore.collection('clubs/$clubId/$_collection').doc(),
      clubId,
      userId,
    );
  }

  /// Créer une nouvelle demande de remboursement (canonical)
  Future<String> createExpenseClaim({
    required ExpenseClaimSubmission submission,
    required bool Function() isCurrentAccount,
    required String userName,
    required double montant,
    required String description,
    required DateTime dateDepense,
    String? operationId,
    String? piscineSessionId,
    String? operationTitle,
    String? reimbursementType,
    String? boutiqueSupplierBatchId,
    List<XFile> photoFiles = const [],
  }) async {
    _checkAccount(isCurrentAccount);
    await _ensureClaimExists(submission, {
      'club_id': submission._clubId,
      'requester_id': submission._userId,
      'requester_name': userName,
      'amount': montant,
      'description': description,
      if (reimbursementType != null && reimbursementType.isNotEmpty)
        'reimbursement_type': reimbursementType,
      'status': 'submitted',
      'expense_date': Timestamp.fromDate(dateDepense),
      'requested_at': Timestamp.now(),
      if (operationId != null || piscineSessionId != null) ...{
        if (piscineSessionId != null)
          'piscine_session_id': piscineSessionId
        else
          'operation_id': operationId,
        if (operationTitle != null && operationTitle.isNotEmpty)
          'operation_title': operationTitle,
      },
      if (boutiqueSupplierBatchId != null)
        'boutique_supplier_batch_id': boutiqueSupplierBatchId,
      'fiscal_year_id': 'FY${dateDepense.year}',
      'source': 'mobile',
      'supporting_document_urls': <String>[],
      'created_at': FieldValue.serverTimestamp(),
      'updated_at': FieldValue.serverTimestamp(),
    });

    return _sendDocuments(
      _newDocumentBatch(submission, photoFiles),
      isCurrentAccount,
    );
  }

  Future<void> _ensureClaimExists(
    ExpenseClaimSubmission submission,
    Map<String, dynamic> data,
  ) async {
    if (submission._confirmed) return;

    try {
      final queuedWrite = submission._createWrite;
      final Future<void> confirmation;
      if (queuedWrite == null) {
        confirmation = submission._reference.set(data).then<void>(
          (_) {
            submission._confirmed = true;
          },
          onError: (Object error, StackTrace stack) {
            // Only a rejected write can be attempted again. A timeout leaves
            // the SDK write queued, so retain it through the next submit.
            submission._createWrite = null;
            Error.throwWithStackTrace(error, stack);
          },
        );
        submission._createWrite = confirmation;
      } else {
        confirmation = Future.any([
          queuedWrite,
          _confirmExistingClaim(submission, queuedWrite),
        ]);
      }
      await confirmation.timeout(_firestoreTimeout);
    } on TimeoutException {
      throw const ExpenseClaimNetworkException();
    } on FirebaseException catch (error) {
      if (_isTransient(error)) throw const ExpenseClaimNetworkException();
      rethrow;
    }
  }

  Future<void> _confirmExistingClaim(
    ExpenseClaimSubmission submission,
    Future<void> queuedWrite,
  ) async {
    try {
      final doc = await submission._reference.get(
        const GetOptions(source: Source.server),
      );
      // A server read can still include local writes. Storage needs the
      // committed document, and members may be denied reads of a missing one.
      if (doc.exists &&
          !doc.metadata.hasPendingWrites &&
          doc.data()?['requester_id'] == submission._userId) {
        submission._confirmed = true;
        return;
      }
    } on FirebaseException {
      // The original write is still the source of truth if the read fails.
    }
    await queuedWrite;
  }

  Stream<ExpenseClaim?> watchExpense(String clubId, String claimId) =>
      _firestore
          .collection('clubs/$clubId/$_collection')
          .doc(claimId)
          .snapshots(includeMetadataChanges: true)
          .where((doc) => !doc.metadata.hasPendingWrites)
          .map((doc) => doc.exists ? ExpenseClaim.fromFirestore(doc) : null);

  Future<String> addExpenseDocuments({
    required ExpenseClaim expense,
    required List<XFile> photoFiles,
    required bool Function() isCurrentAccount,
  }) {
    _checkAccount(isCurrentAccount);
    final claims =
        _firestore.collection('clubs/${expense.clubId}/$_collection');
    final submission = ExpenseClaimSubmission._(
      claims.doc(expense.id),
      expense.clubId,
      expense.demandeurId,
      photoPrefix: 'receipt_${claims.doc().id}_',
    );
    return _sendDocuments(
        _newDocumentBatch(submission, photoFiles), isCurrentAccount);
  }

  Future<void> _confirmExistingBatch(
    ExpenseDocumentsPending pending,
    bool Function() isCurrentAccount,
  ) async {
    final submission = pending._submission;
    try {
      final doc = await submission._reference
          .get(const GetOptions(source: Source.server))
          .timeout(_firestoreTimeout);
      _checkAccount(isCurrentAccount);
      final data = doc.data();
      if (data?['requester_id'] != submission._userId ||
          !const ['draft', 'submitted'].contains(data?['status'])) {
        throw _denyDocumentLink(pending);
      }
      submission._confirmed = true;
    } catch (error) {
      if (error is FirebaseException && error.code == 'permission-denied') {
        throw _denyDocumentLink(pending);
      }
      if (_isTransient(error)) throw pending;
      rethrow;
    }
  }

  ExpenseDocumentsPending _newDocumentBatch(
    ExpenseClaimSubmission submission,
    List<XFile> files,
  ) =>
      ExpenseDocumentsPending._(
        submission,
        files.asMap(),
        [],
        [],
        [],
        totalDocuments: files.length,
      );

  ExpenseDocumentsPending _denyDocumentLink(ExpenseDocumentsPending pending) =>
      ExpenseDocumentsPending._(
        pending._submission,
        pending._failedUploads,
        pending._pendingDownloadPaths,
        pending.uploadedUrls,
        pending.unlinkedUrls,
        totalDocuments: pending.totalDocuments,
        hasNonNetworkFailure: pending.hasNonNetworkFailure,
        linkDenied: true,
      );

  Future<String> retryExpenseDocuments(
    ExpenseDocumentsPending pending, {
    required bool Function() isCurrentAccount,
  }) async {
    if (pending.linkDenied) throw pending;
    return _sendDocuments(pending, isCurrentAccount);
  }

  Future<String> _sendDocuments(
    ExpenseDocumentsPending pending,
    bool Function() isCurrentAccount,
  ) async {
    _checkAccount(isCurrentAccount);
    final submission = pending._submission;
    if (!submission._confirmed) {
      await _confirmExistingBatch(pending, isCurrentAccount);
    }
    final failedUploads = <int, XFile>{};
    final pathsToResolve = [...pending._pendingDownloadPaths];
    final pendingDownloadPaths = <String>[];
    final uploadedUrls = [...pending.uploadedUrls];
    final unlinkedUrls = [...pending.unlinkedUrls];
    var hasNonNetworkFailure = false;
    var linkDenied = false;

    if (kIsWeb) {
      failedUploads.addAll(pending._failedUploads);
    } else {
      final clubId = submission._clubId;
      for (final entry in pending._failedUploads.entries) {
        _checkAccount(isCurrentAccount);
        final path =
            'clubs/$clubId/demandes/${submission.claimId}/${submission._photoPrefix}${entry.key + 1}.jpg';
        try {
          if (!await ExpenseReceiptImage.isUploadableJpeg(entry.value)) {
            throw const ExpenseReceiptImageException();
          }
          _checkAccount(isCurrentAccount);
          await _retryStorage(
            () => _uploadReceipt(submission, path, entry.value, isCurrentAccount),
            isCurrentAccount,
          );
          pathsToResolve.add(path);
        } catch (error) {
          debugPrint('Erreur envoi justificatif : $error');
          failedUploads[entry.key] = entry.value;
          hasNonNetworkFailure |= !_isTransient(error);
        }
      }
    }

    for (final path in pathsToResolve) {
      _checkAccount(isCurrentAccount);
      try {
        final ref = (_storage ?? FirebaseStorage.instance).ref(path);
        final url = await _retryStorage(
          () => ref.getDownloadURL().timeout(_downloadUrlTimeout),
          isCurrentAccount,
        );
        uploadedUrls.add(url);
        unlinkedUrls.add(url);
      } catch (error) {
        debugPrint('Erreur récupération du lien du justificatif : $error');
        pendingDownloadPaths.add(path);
        hasNonNetworkFailure |= !_isTransient(error);
      }
    }

    _checkAccount(isCurrentAccount);
    if (unlinkedUrls.isNotEmpty) {
      try {
        await submission._reference.update({
          'supporting_document_urls': FieldValue.arrayUnion(unlinkedUrls),
          'updated_at': FieldValue.serverTimestamp(),
        }).timeout(_firestoreTimeout);
        unlinkedUrls.clear();
      } catch (error) {
        debugPrint('Erreur enregistrement des justificatifs : $error');
        linkDenied =
            error is FirebaseException && error.code == 'permission-denied';
      }
    }

    if (failedUploads.isNotEmpty ||
        pendingDownloadPaths.isNotEmpty ||
        unlinkedUrls.isNotEmpty) {
      throw ExpenseDocumentsPending._(
        submission,
        failedUploads,
        pendingDownloadPaths,
        uploadedUrls,
        unlinkedUrls,
        totalDocuments: pending.totalDocuments,
        hasNonNetworkFailure: hasNonNetworkFailure,
        linkDenied: linkDenied,
      );
    }
    return submission.claimId;
  }

  Future<void> _uploadReceipt(
    ExpenseClaimSubmission submission,
    String path,
    XFile file,
    bool Function() isCurrentAccount,
  ) async {
    final ref = (_storage ?? FirebaseStorage.instance).ref(path);
    if (submission._photoPrefix != 'photo_' &&
        !submission._startedAdditionalUploads.add(path)) {
      // A prior attempt may have committed even if the client lost its reply.
      try {
        await ref.getMetadata().timeout(_downloadUrlTimeout);
        return;
      } on FirebaseException catch (error) {
        if (error.code != 'object-not-found') rethrow;
      }
    }
    _checkAccount(isCurrentAccount);
    await _waitForUpload(ref.putFile(
      File(file.path),
      SettableMetadata(contentType: 'image/jpeg'),
    ));
  }

  Future<T> _retryStorage<T>(
    Future<T> Function() attempt,
    bool Function() isCurrentAccount,
  ) async {
    const maxAttempts = 3;
    for (var number = 1;; number++) {
      _checkAccount(isCurrentAccount);
      try {
        return await attempt();
      } catch (error) {
        if (number == maxAttempts || !_isTransient(error)) rethrow;
        await Future<void>.delayed(_retryDelay * number);
      }
    }
  }

  Future<void> _waitForUpload(UploadTask task) async {
    final completion = Completer<void>();
    StreamSubscription<TaskSnapshot>? snapshots;
    Timer? stallTimer;
    var bytesTransferred = 0;
    var timedOut = false;

    void fail(Object error, StackTrace stack) {
      if (!completion.isCompleted) completion.completeError(error, stack);
    }

    void resetStallTimer() {
      stallTimer?.cancel();
      stallTimer = Timer(_uploadStallTimeout, () {
        fail(
          TimeoutException('Envoi du justificatif interrompu'),
          StackTrace.current,
        );
      });
    }

    final absoluteTimer = Timer(_uploadAttemptLimit, () {
      fail(
        TimeoutException('Durée maximale d’envoi du justificatif dépassée'),
        StackTrace.current,
      );
    });
    try {
      resetStallTimer();
      snapshots = task.snapshotEvents.listen((snapshot) {
        if (completion.isCompleted) return;
        final previousBytes = bytesTransferred;
        bytesTransferred = snapshot.bytesTransferred;
        if (bytesTransferred > previousBytes) resetStallTimer();
      }, onError: fail);
      // Firebase can report the same error on the stream and on the task.
      // Consume both, including errors delivered after a timeout.
      unawaited(task.then<void>((_) {
        if (!completion.isCompleted) completion.complete();
      }, onError: fail));
      await completion.future;
    } on TimeoutException {
      timedOut = true;
      rethrow;
    } finally {
      stallTimer?.cancel();
      absoluteTimer.cancel();
      if (timedOut) await _cancelUpload(task);
      try {
        await snapshots?.cancel().timeout(_cancelTimeout);
      } catch (error) {
        debugPrint('Erreur arrêt du suivi de l’envoi : $error');
      }
    }
  }

  Future<void> _cancelUpload(UploadTask task) async {
    try {
      await task.cancel().timeout(_cancelTimeout);
    } catch (error) {
      debugPrint('Erreur annulation de l’envoi : $error');
    }
  }

  static bool _isTransient(Object error) =>
      error is TimeoutException ||
      error is SocketException ||
      (error is FirebaseException &&
          const {
            'retry-limit-exceeded',
            'network-request-failed',
            'unavailable',
            'deadline-exceeded',
          }.contains(error.code));

  static void _checkAccount(bool Function() isCurrentAccount) {
    if (!isCurrentAccount()) throw StateError('Le compte a changé.');
  }

  /// Supprimer une demande (seulement si statut soumis/submitted)
  Future<void> deleteExpenseClaim(
    String clubId,
    String expenseId,
    String userId,
  ) async {
    try {
      final docRef = _firestore
          .collection('clubs/$clubId/$_collection')
          .doc(expenseId);
      final doc = await docRef.get();
      if (!doc.exists) {
        throw Exception('Demande non trouvée');
      }
      final data = doc.data()!;
      final requesterId = data['requester_id'] ?? data['demandeur_id'];
      if (requesterId != userId) {
        throw Exception('Vous ne pouvez supprimer que vos propres demandes');
      }
      final status = (data['status'] ?? data['statut'])?.toString();
      if (status != 'submitted' && status != 'soumis') {
        throw Exception('Impossible de supprimer une demande déjà validée');
      }
      await docRef.delete();
      debugPrint('✅ Demande supprimée: $expenseId');
    } catch (e) {
      debugPrint('❌ Erreur suppression demande: $e');
      rethrow;
    }
  }

  /// Obtenir les catégories disponibles
  static List<String> getCategories() {
    return [
      'Transport',
      'Matériel',
      'Restauration',
      'Hébergement',
      'Formation',
      'Autre',
    ];
  }

  /// Approuver une demande de remboursement (canonical)
  Future<void> approveExpense(
    String clubId,
    String demandeId, {
    required String approverId,
    required String approverName,
  }) async {
    await _firestore
        .collection('clubs/$clubId/$_collection')
        .doc(demandeId)
        .update({
          'status': 'approved',
          'approved_by': approverId,
          'approved_by_name': approverName,
          'approved_at': FieldValue.serverTimestamp(),
          'updated_at': FieldValue.serverTimestamp(),
        });
  }

  /// Refuser une demande de remboursement (canonical)
  Future<void> rejectExpense(
    String clubId,
    String demandeId, {
    String? reason,
  }) async {
    final updates = <String, dynamic>{
      'status': 'rejected',
      'updated_at': FieldValue.serverTimestamp(),
    };
    if (reason != null && reason.isNotEmpty) {
      updates['rejection_reason'] = reason;
    }
    await _firestore
        .collection('clubs/$clubId/$_collection')
        .doc(demandeId)
        .update(updates);
  }

  /// Mettre à jour une demande de remboursement existante (canonical)
  Future<void> updateExpenseClaim({
    required String clubId,
    required String expenseId,
    required String userId,
    required double montant,
    required String description,
    required DateTime dateDepense,
  }) async {
    try {
      debugPrint('💸 Mise à jour demande: $expenseId');
      final docRef = _firestore
          .collection('clubs/$clubId/$_collection')
          .doc(expenseId);
      final doc = await docRef.get();
      if (!doc.exists) {
        throw Exception('Demande introuvable');
      }
      final data = doc.data()!;
      final requesterId = data['requester_id'] ?? data['demandeur_id'];
      if (requesterId != userId) {
        throw Exception('Vous ne pouvez modifier que vos propres demandes');
      }
      final status = (data['status'] ?? data['statut'])?.toString();
      if (status != 'submitted' && status != 'soumis') {
        throw Exception('Impossible de modifier une demande déjà validée');
      }
      final fiscalYearId = 'FY${dateDepense.year}';
      await docRef.update({
        'amount': montant,
        'description': description,
        'expense_date': Timestamp.fromDate(dateDepense),
        'fiscal_year_id': fiscalYearId,
        'updated_at': FieldValue.serverTimestamp(),
      });
      debugPrint('✅ Demande mise à jour: $expenseId');
    } catch (e) {
      debugPrint('❌ Erreur mise à jour demande: $e');
      rethrow;
    }
  }
}
