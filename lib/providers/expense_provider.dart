import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import '../models/expense_claim.dart';
import '../services/expense_service.dart';

/// Provider pour l'état des demandes de remboursement
class ExpenseProvider with ChangeNotifier {
  final ExpenseService _expenseService;

  ExpenseProvider({ExpenseService? expenseService})
    : _expenseService = expenseService ?? ExpenseService();

  // Stream subscriptions for memory management
  StreamSubscription<List<ExpenseClaim>>? _userExpensesSubscription;
  StreamSubscription<List<ExpenseClaim>>? _pendingApprovalsSubscription;

  List<ExpenseClaim> _expenses = [];
  bool _isLoading = false;
  String? _errorMessage;

  // Getters
  List<ExpenseClaim> get expenses => _expenses;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  @override
  void dispose() {
    _userExpensesSubscription?.cancel();
    _pendingApprovalsSubscription?.cancel();
    super.dispose();
  }

  /// Écouter les demandes de l'utilisateur (stream)
  void listenToUserExpenses(String clubId, String userId) {
    // Cancel any existing subscription to prevent memory leaks
    _userExpensesSubscription?.cancel();

    debugPrint('🎧 Starting expense stream for user: $userId');
    _userExpensesSubscription = _expenseService
        .getUserExpensesStream(clubId, userId)
        .listen(
          (expenses) {
            debugPrint('📦 Stream received ${expenses.length} expenses');
            if (expenses.isNotEmpty) {
              debugPrint(
                '📦 First expense: ${expenses.first.description} (${expenses.first.montant}€)',
              );
            }
            _expenses = expenses;
            _isLoading = false;
            notifyListeners();
            debugPrint(
              '🔔 notifyListeners called, _expenses.length = ${_expenses.length}',
            );
          },
          onError: (error) {
            debugPrint('❌ Stream error: $error');
            _errorMessage = error.toString();
            _isLoading = false;
            notifyListeners();
          },
        );
  }

  /// Écouter les demandes en attente d'approbation (stream)
  void listenToPendingApprovals(String clubId, String currentUserId) {
    // Cancel any existing subscription to prevent memory leaks
    _pendingApprovalsSubscription?.cancel();

    debugPrint(
      '🎧 Starting pending approvals stream (excluding user: $currentUserId)',
    );
    _pendingApprovalsSubscription = _expenseService
        .getPendingApprovalsStream(clubId, currentUserId)
        .listen(
          (expenses) {
            debugPrint(
              '📦 Stream received ${expenses.length} pending approvals',
            );
            if (expenses.isNotEmpty) {
              debugPrint(
                '📦 First expense: ${expenses.first.description} (${expenses.first.montant}€)',
              );
            }
            _expenses = expenses;
            _isLoading = false;
            notifyListeners();
            debugPrint(
              '🔔 notifyListeners called, _expenses.length = ${_expenses.length}',
            );
          },
          onError: (error) {
            debugPrint('❌ Stream error: $error');
            _errorMessage = error.toString();
            _isLoading = false;
            notifyListeners();
          },
        );
  }

  ExpenseClaimSubmission startExpenseSubmission(String clubId, String userId) =>
      _expenseService.startExpenseSubmission(clubId, userId);

  /// Créer une nouvelle demande
  Future<String> createExpense({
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
  }) =>
      _sendExpense(
        () => _expenseService.createExpenseClaim(
          submission: submission,
          isCurrentAccount: isCurrentAccount,
          userName: userName,
          montant: montant,
          description: description,
          dateDepense: dateDepense,
          operationId: operationId,
          piscineSessionId: piscineSessionId,
          operationTitle: operationTitle,
          reimbursementType: reimbursementType,
          boutiqueSupplierBatchId: boutiqueSupplierBatchId,
          photoFiles: photoFiles,
        ),
      );

  Stream<ExpenseClaim?> watchExpense(String clubId, String claimId) =>
      _expenseService.watchExpense(clubId, claimId);

  Future<String> addExpenseDocuments({
    required ExpenseClaim expense,
    required List<XFile> photoFiles,
    required bool Function() isCurrentAccount,
  }) => _sendExpense(
    () => _expenseService.addExpenseDocuments(
      expense: expense,
      photoFiles: photoFiles,
      isCurrentAccount: isCurrentAccount,
    ),
  );

  Future<String> retryExpenseDocuments(
    ExpenseDocumentsPending pending, {
    required bool Function() isCurrentAccount,
  }) =>
      _sendExpense(
        () => _expenseService.retryExpenseDocuments(
          pending,
          isCurrentAccount: isCurrentAccount,
        ),
      );

  Future<String> _sendExpense(Future<String> Function() send) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      return await send();
    } on ExpenseDocumentsPending {
      rethrow;
    } catch (e) {
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Supprimer une demande
  Future<void> deleteExpense({
    required String clubId,
    required String expenseId,
    required String userId,
  }) async {
    try {
      _isLoading = true;
      notifyListeners();

      await _expenseService.deleteExpenseClaim(clubId, expenseId, userId);

      _isLoading = false;
      notifyListeners();

      debugPrint('✅ Demande supprimée via provider');
    } catch (e) {
      _isLoading = false;
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();

      debugPrint('❌ Erreur deleteExpense: $e');
      rethrow;
    }
  }

  /// Approuver une demande
  Future<void> approveExpense({
    required String clubId,
    required String expenseId,
    required String approverId,
    required String approverName,
  }) async {
    try {
      _isLoading = true;
      notifyListeners();

      await _expenseService.approveExpense(
        clubId,
        expenseId,
        approverId: approverId,
        approverName: approverName,
      );

      _isLoading = false;
      notifyListeners();

      debugPrint('✅ Demande approuvée via provider');
    } catch (e) {
      _isLoading = false;
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();

      debugPrint('❌ Erreur approveExpense: $e');
      rethrow;
    }
  }

  /// Refuser une demande
  Future<void> rejectExpense({
    required String clubId,
    required String expenseId,
    String? reason,
  }) async {
    try {
      _isLoading = true;
      notifyListeners();

      await _expenseService.rejectExpense(clubId, expenseId, reason: reason);

      _isLoading = false;
      notifyListeners();

      debugPrint('✅ Demande refusée via provider');
    } catch (e) {
      _isLoading = false;
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();

      debugPrint('❌ Erreur rejectExpense: $e');
      rethrow;
    }
  }

  /// Mettre à jour une demande existante
  Future<void> updateExpense({
    required String clubId,
    required String expenseId,
    required String userId,
    required double montant,
    required String description,
    required DateTime dateDepense,
  }) async {
    try {
      _isLoading = true;
      notifyListeners();

      await _expenseService.updateExpenseClaim(
        clubId: clubId,
        expenseId: expenseId,
        userId: userId,
        montant: montant,
        description: description,
        dateDepense: dateDepense,
      );

      _isLoading = false;
      notifyListeners();

      debugPrint('✅ Demande mise à jour via provider');
    } catch (e) {
      _isLoading = false;
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();

      debugPrint('❌ Erreur updateExpense: $e');
      rethrow;
    }
  }

  /// Filtrer demandes par statut
  List<ExpenseClaim> filterByStatus(String? status) {
    if (status == null || status == 'Tous') return _expenses;
    return _expenses.where((e) => e.statut == status).toList();
  }

  /// Obtenir statistiques
  /// Uses a local copy to prevent race conditions with stream updates
  Map<String, dynamic> getStats() {
    // Create a local copy to avoid race conditions during iteration
    final expensesCopy = List<ExpenseClaim>.from(_expenses);

    final total = expensesCopy.length;
    final enAttente = expensesCopy
        .where(
          (e) => e.statut == 'soumis' || e.statut == 'en_attente_validation',
        )
        .length;
    final approuves = expensesCopy
        .where((e) => e.statut == 'approuve' || e.statut == 'rembourse')
        .length;
    final refuses = expensesCopy.where((e) => e.statut == 'refuse').length;
    final montantTotal = expensesCopy.fold<double>(
      0,
      (sum, e) => sum + e.montant,
    );

    return {
      'total': total,
      'enAttente': enAttente,
      'approuves': approuves,
      'refuses': refuses,
      'montantTotal': montantTotal,
    };
  }

  /// Effacer le message d'erreur
  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }
}
