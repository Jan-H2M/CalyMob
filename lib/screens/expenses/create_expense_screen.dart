import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path_provider/path_provider.dart';
import '../../config/firebase_config.dart';
import '../../config/app_colors.dart';
import '../../models/activity_item.dart';
import '../../models/expense_activity_summary.dart';
import '../../models/expense_reimbursement_type.dart';
import '../../providers/activity_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/expense_provider.dart';
import '../../providers/member_provider.dart';
import '../../services/boutique/member_missions_service.dart';
import '../../services/camera_permission_service.dart';
import '../../services/expense_service.dart';
import '../../utils/amount_parser.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/date_formatter.dart';
import '../../widgets/ocean/ocean_gradient_background.dart';
import 'expense_activity_picker.dart';

/// Écran de création d'une demande de remboursement
class CreateExpenseScreen extends StatefulWidget {
  final String? originatingUid;
  final String? boutiqueBatchId;
  final String? boutiqueOrderLabel;
  const CreateExpenseScreen({
    Key? key,
    this.originatingUid,
    this.boutiqueBatchId,
    this.boutiqueOrderLabel,
  }) : super(key: key);

  @override
  State<CreateExpenseScreen> createState() => _CreateExpenseScreenState();
}

class _CreateExpenseScreenState extends State<CreateExpenseScreen> {
  final _formKey = GlobalKey<FormState>();
  final _montantController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _imagePicker = ImagePicker();

  DateTime _selectedDate = DateTime.now();
  ExpenseReimbursementType? _reimbursementType;
  ActivityItem? _activity;
  ExpenseActivitySummary? _activitySummary;
  final List<XFile> _selectedPhotos = [];
  ExpenseClaimSubmission? _submission;
  ExpenseDocumentsPending? _pendingDocuments;
  bool _creationUnconfirmed = false;
  bool _isSubmitting = false;
  bool _leaveDialogOpen = false;
  bool _linkBoutique = false;
  String? _boutiqueBatchId;
  Map<String, String> _boutiqueChoices = {};
  String? _originatingUid;
  bool _identityBound = false;
  bool _accountChanged = false;

  @override
  void initState() {
    super.initState();
    if (widget.boutiqueBatchId != null) {
      _reimbursementType = ExpenseReimbursementType.boutique;
      _linkBoutique = true;
      _boutiqueBatchId = widget.boutiqueBatchId;
      _boutiqueChoices = {
        widget.boutiqueBatchId!:
            widget.boutiqueOrderLabel ?? 'Commande Boutique',
      };
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final uid = context.watch<AuthProvider>().currentUser?.uid;
    if (!_identityBound) {
      _originatingUid = widget.originatingUid ?? uid;
      _identityBound = true;
      _accountChanged = uid == null || uid != _originatingUid;
    } else if (uid != _originatingUid) {
      _accountChanged = true;
      _montantController.clear();
      _descriptionController.clear();
      _reimbursementType = null;
      _activity = null;
      _activitySummary = null;
      _selectedPhotos.clear();
      _submission = null;
      _pendingDocuments = null;
      _creationUnconfirmed = false;
      _boutiqueChoices.clear();
      _boutiqueBatchId = null;
      _linkBoutique = false;
    }
  }

  bool get _sameAccount =>
      mounted &&
      !_accountChanged &&
      _originatingUid != null &&
      context.read<AuthProvider>().currentUser?.uid == _originatingUid;

  bool get _inputsLocked =>
      _isSubmitting || _creationUnconfirmed || _pendingDocuments != null;

  bool get _hasUnsentDocuments =>
      _pendingDocuments != null ||
      (_creationUnconfirmed && _selectedPhotos.isNotEmpty);

  Future<void> _chooseActivity() async {
    if (!_sameAccount) return;
    final auth = context.read<AuthProvider>();
    final activities = context.read<ActivityProvider>();
    const clubId = FirebaseConfig.defaultClubId;
    final userId = _originatingUid!;
    final loadSummary = activities.createExpenseActivitySummaryLoader(clubId);
    final choice = await showDialog<
        ({ActivityItem? activity, ExpenseActivitySummary? summary})>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: auth,
        builder: (context, _) {
          if (!_sameAccount) {
            return AlertDialog(
              title: const Text('Le compte a changé.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Fermer'),
                ),
              ],
            );
          }
          return ExpenseActivityPicker(
            clubId: clubId,
            watchActivities: () =>
                activities.watchExpenseActivities(clubId, userId),
            loadSummary: loadSummary,
            selected: _activity,
            activityCategory: _reimbursementType?.activityCategory,
          );
        },
      ),
    );
    if (!_sameAccount || _inputsLocked || choice == null) return;
    setState(() {
      _activity = choice.activity;
      _activitySummary = choice.summary;
    });
  }

  void _changeReimbursementType(ExpenseReimbursementType? value) {
    if (value == _reimbursementType) return;
    setState(() {
      _reimbursementType = value;
      _activity = null;
      _activitySummary = null;
      if (value?.supportsBoutique != true) {
        _linkBoutique = false;
        _boutiqueBatchId = null;
        _boutiqueChoices = {};
      }
    });
  }

  double? get _expectedRefund => _activitySummary?.expectedRefund;

  bool get _amountDiffersFromExpected {
    final amount = parseAmount(_montantController.text);
    final expected = _expectedRefund;
    if (amount == null || expected == null) return false;
    return (amount * 100).round() != (expected * 100).round();
  }

  Future<void> _chooseBoutique(bool enabled) async {
    if (!_sameAccount) return;
    setState(() {
      _linkBoutique = enabled;
    });
    if (!enabled) return;
    if (widget.boutiqueBatchId != null) {
      setState(() {
        _boutiqueBatchId = widget.boutiqueBatchId;
        _boutiqueChoices = {
          widget.boutiqueBatchId!:
              widget.boutiqueOrderLabel ?? 'Commande Boutique',
        };
      });
      return;
    }
    try {
      final data = await const MemberMissionsService().expenseOrders(
        FirebaseConfig.defaultClubId,
      );
      if (_sameAccount && !_inputsLocked && _linkBoutique) {
        setState(() {
          _boutiqueChoices = {
            for (final row in data['orders'] as List)
              row['batchId'] as String:
                  row['label'] as String? ?? 'Commande Boutique',
          };
        });
      }
    } catch (_) {
      if (mounted && _sameAccount && !_inputsLocked && _linkBoutique) {
        setState(() {
          _linkBoutique = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Commandes Boutique indisponibles. La note de frais peut être introduite sans lien.',
            ),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _montantController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _pickImageFromCamera() async {
    try {
      // Vérifier/demander la permission caméra avant la capture
      final hasPermission =
          await CameraPermissionService.handlePermissionWithDialog(context);
      if (!hasPermission || !_sameAccount || _inputsLocked) return;

      final XFile? photo = await _imagePicker.pickImage(
        source: ImageSource.camera,
        maxWidth: 1920,
        maxHeight: 1080,
        imageQuality: 85,
      );

      if (_sameAccount && !_inputsLocked && photo != null) {
        setState(() {
          _selectedPhotos.add(photo);
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur lors de la prise de photo: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _pickImageFromGallery() async {
    try {
      final List<XFile> photos = await _imagePicker.pickMultiImage(
        maxWidth: 1920,
        maxHeight: 1080,
        imageQuality: 85,
      );

      if (_sameAccount && !_inputsLocked && photos.isNotEmpty) {
        setState(() {
          _selectedPhotos.addAll(photos);
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur lors de la sélection: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _removePhoto(int index) {
    setState(() {
      _selectedPhotos.removeAt(index);
    });
  }

  /// Compresse une image pour réduire sa taille
  Future<File?> _compressImage(File file) async {
    try {
      final dir = await getTemporaryDirectory();
      final targetPath =
          '${dir.path}/compressed_${DateTime.now().millisecondsSinceEpoch}.jpg';

      final result = await FlutterImageCompress.compressAndGetFile(
        file.absolute.path,
        targetPath,
        quality: 70,
        minWidth: 1200,
        minHeight: 1600,
      );

      if (result != null) {
        return File(result.path);
      }
      return file; // Retourne l'original si la compression échoue
    } catch (e) {
      debugPrint('Erreur compression: $e');
      return file; // Retourne l'original en cas d'erreur
    }
  }

  Future<void> _scanDocument() async {
    try {
      // Vérifier/demander la permission caméra avant le scanner natif.
      // VisionKit (iOS) et ML Kit (Android) exigent tous les deux la permission
      // CAMERA — sans ça, le scanner s'ouvre puis échoue silencieusement sur
      // certains OEMs (Samsung OneUI / Android 16).
      final hasPermission =
          await CameraPermissionService.handlePermissionWithDialog(context);
      if (!hasPermission || !_sameAccount || _inputsLocked) return;

      // cunning_document_scanner uses native iOS VisionKit / Android ML Kit
      // Returns List<String> with file paths on both platforms
      debugPrint('🔍 Scanner: Starting document scan...');

      final List<String>? scannedPaths =
          await CunningDocumentScanner.getPictures(
        isGalleryImportAllowed: true,
      );

      debugPrint('🔍 Scanner: Result: $scannedPaths');

      if (scannedPaths != null && scannedPaths.isNotEmpty) {
        debugPrint('🔍 Scanner: Found ${scannedPaths.length} scanned pages');

        // Compress each scanned image
        final List<XFile> compressedFiles = [];
        for (final path in scannedPaths) {
          debugPrint('🔍 Scanner: Processing path: $path');
          final originalFile = File(path);

          if (await originalFile.exists()) {
            final compressedFile = await _compressImage(originalFile);
            if (compressedFile != null) {
              compressedFiles.add(XFile(compressedFile.path));
              debugPrint(
                '🔍 Scanner: Added compressed file: ${compressedFile.path}',
              );
            }
          } else {
            debugPrint('🔍 Scanner: File does not exist at path: $path');
          }
        }

        if (!_sameAccount || _inputsLocked) return;
        debugPrint('🔍 Scanner: Total files to add: ${compressedFiles.length}');
        setState(() {
          _selectedPhotos.addAll(compressedFiles);
        });
        debugPrint('🔍 Scanner: Total photos now: ${_selectedPhotos.length}');
      } else {
        debugPrint(
          '🔍 Scanner: No documents scanned (user cancelled or empty result)',
        );
      }
    } catch (e, stackTrace) {
      debugPrint('🔍 Scanner: Error: $e');
      debugPrint('🔍 Scanner: Stack trace: $stackTrace');
      if (mounted) {
        // Check if user cancelled
        final errorMsg = e.toString().toLowerCase();
        if (errorMsg.contains('cancel') || errorMsg.contains('user')) {
          // User cancelled - no error message needed
          return;
        }

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur lors du scan: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _selectDate() async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: AppColors.middenblauw,
              onPrimary: Colors.white,
              surface: Colors.white,
              onSurface: Colors.black,
            ),
          ),
          child: child!,
        );
      },
    );

    if (_sameAccount &&
        !_inputsLocked &&
        picked != null &&
        picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
      });
    }
  }

  Future<void> _handleSubmit() async {
    if (!_sameAccount || _isSubmitting) return;

    final pending = _pendingDocuments;
    if (pending == null) {
      if (!_formKey.currentState!.validate()) return;
      if ((_linkBoutique && _boutiqueBatchId == null) ||
          ((_linkBoutique || widget.boutiqueBatchId != null) &&
              _selectedPhotos.isEmpty)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Choisissez la commande Boutique et ajoutez le ticket, ou désactivez le lien facultatif.',
            ),
          ),
        );
        return;
      }
    }

    FocusScope.of(context).unfocus();
    setState(() => _isSubmitting = true);
    try {
      final expenseProvider = context.read<ExpenseProvider>();
      if (pending != null) {
        await expenseProvider.retryExpenseDocuments(
          pending,
          isCurrentAccount: () => _sameAccount,
        );
      } else {
        final authProvider = context.read<AuthProvider>();
        final memberProvider = context.read<MemberProvider>();
        final userName = memberProvider.displayName.isNotEmpty
            ? memberProvider.displayName
            : (authProvider.displayName ??
                authProvider.currentUser?.email ??
                'Utilisateur');

        await expenseProvider.createExpense(
          submission: _submission ??= expenseProvider.startExpenseSubmission(
            FirebaseConfig.defaultClubId,
            _originatingUid!,
          ),
          isCurrentAccount: () => _sameAccount,
          userName: userName,
          montant: parseAmount(_montantController.text)!,
          description: _descriptionController.text.trim(),
          dateDepense: _selectedDate,
          operationId: _activity?.operation?.id,
          piscineSessionId: _activity?.piscineSession?.id,
          operationTitle: _activity?.titre,
          reimbursementType: _reimbursementType?.code,
          photoFiles: List.of(_selectedPhotos),
          boutiqueSupplierBatchId: _linkBoutique ? _boutiqueBatchId : null,
        );
      }

      if (!mounted || !_sameAccount) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✅ Demande créée avec succès'),
          backgroundColor: Colors.green,
        ),
      );
      Navigator.pop(context);
    } on ExpenseDocumentsPending catch (pending) {
      if (!_sameAccount) return;
      setState(() {
        _creationUnconfirmed = false;
        _pendingDocuments = pending;
      });
    } on ExpenseClaimNetworkException {
      if (!_sameAccount) return;
      setState(() => _creationUnconfirmed = true);
    } catch (e) {
      if (!mounted || !_sameAccount) return;
      setState(() => _creationUnconfirmed = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur : $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  String? get _submissionMessage {
    final pending = _pendingDocuments;
    if (pending == null) {
      return _creationUnconfirmed
          ? const ExpenseClaimNetworkException().toString()
          : null;
    }
    final failed = pending.failedFiles.length;
    final unlinked = pending.unlinkedDocumentCount;
    return [
      'Votre demande a été créée.',
      if (failed == 1) '1 justificatif n’a pas été envoyé.',
      if (failed > 1) '$failed justificatifs n’ont pas été envoyés.',
      if (unlinked == 1) '1 justificatif envoyé reste à joindre à la demande.',
      if (unlinked > 1)
        '$unlinked justificatifs envoyés restent à joindre à la demande.',
      if (kIsWeb) 'L’envoi de justificatifs est indisponible sur le Web.',
    ].join(' ');
  }

  Future<void> _confirmLeave() async {
    if (_leaveDialogOpen) return;
    _leaveDialogOpen = true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Quitter la demande ?'),
        content: const Text(
          'Il reste des justificatifs à envoyer ou à joindre. '
          'Si vous quittez le formulaire, vous ne pourrez plus reprendre cet envoi.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Rester'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Quitter'),
          ),
        ],
      ),
    );
    _leaveDialogOpen = false;
    if (mounted && leave == true) Navigator.pop(context);
  }

  Widget _buildRoundButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FloatingActionButton(
          heroTag: label,
          onPressed: onPressed,
          backgroundColor: AppColors.middenblauw,
          child: Icon(icon, color: Colors.white),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            color: Colors.white,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_sameAccount) {
      return Scaffold(
        appBar: AppBar(title: const Text('Nouvelle demande')),
        body: const Center(
          child: Text(
            'Le compte a changé. Fermez ce formulaire et recommencez.',
          ),
        ),
      );
    }
    return PopScope(
      canPop: !_isSubmitting && !_hasUnsentDocuments,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_isSubmitting && _hasUnsentDocuments) {
          _confirmLeave();
        }
      },
      child: _buildForm(),
    );
  }

  Widget _buildForm() {
    final submissionMessage = _submissionMessage;
    return OceanGradientBackground(
      creatures: CreatureSet.bubbles,
      opacity: 0.5,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          title: const Text(
            'Nouvelle demande',
            style: TextStyle(color: Colors.white),
          ),
          backgroundColor: Colors.transparent,
          elevation: 0,
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: SafeArea(
          child: GestureDetector(
            onTap: () => FocusScope.of(context).unfocus(),
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight:
                          constraints.maxHeight - 32, // Account for padding
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppColors.lichtblauw.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: AppColors.lichtblauw.withValues(alpha: 0.5),
                        ),
                      ),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            DropdownButtonFormField<ExpenseReimbursementType>(
                              key: const ValueKey('expense-reimbursement-type'),
                              initialValue: _reimbursementType,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: 'Type de remboursement',
                                prefixIcon: const Icon(
                                  Icons.tune,
                                  color: AppColors.middenblauw,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                filled: true,
                                fillColor: Colors.white,
                                suffixIcon: _reimbursementType == null
                                    ? null
                                    : IconButton(
                                        key: const ValueKey(
                                          'clear-expense-reimbursement-type',
                                        ),
                                        tooltip: 'Effacer le type',
                                        onPressed: _inputsLocked
                                            ? null
                                            : () =>
                                                _changeReimbursementType(null),
                                        icon: const Icon(Icons.clear),
                                      ),
                              ),
                              hint: const Text('Choisir un type (facultatif)'),
                              items: ExpenseReimbursementType.values
                                  .map(
                                    (type) => DropdownMenuItem(
                                      value: type,
                                      child: Text(type.label),
                                    ),
                                  )
                                  .toList(),
                              onChanged: _inputsLocked
                                  ? null
                                  : _changeReimbursementType,
                            ),

                            if (_reimbursementType?.supportsActivity ==
                                true) ...[
                              const SizedBox(height: 12),
                              ListTile(
                                key: const ValueKey('expense-activity-field'),
                                tileColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                leading: const Icon(Icons.event_outlined),
                                title: const Text('Activité (facultatif)'),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _activity?.titre ??
                                          'Pas liée à une activité',
                                    ),
                                    if (_expectedRefund != null)
                                      Text(
                                        'Remboursement attendu · '
                                        '${CurrencyFormatter.format(_expectedRefund!)}',
                                        key: const ValueKey(
                                          'expense-selected-expected-amount',
                                        ),
                                        style: const TextStyle(
                                          color: AppColors.donkerblauw,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                  ],
                                ),
                                trailing: const Icon(Icons.expand_more),
                                onTap: _inputsLocked ? null : _chooseActivity,
                              ),
                            ],

                            if (_reimbursementType?.supportsBoutique ==
                                true) ...[
                              const SizedBox(height: 12),
                              SwitchListTile(
                                tileColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                title: const Text(
                                  'Lier à une commande Boutique (facultatif)',
                                ),
                                value: _linkBoutique,
                                onChanged:
                                    _inputsLocked ? null : _chooseBoutique,
                              ),
                              if (_linkBoutique) ...[
                                const SizedBox(height: 12),
                                DropdownButtonFormField<String>(
                                  initialValue: _boutiqueBatchId,
                                  isExpanded: true,
                                  decoration: InputDecoration(
                                    labelText: 'Commande Boutique',
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    filled: true,
                                    fillColor: Colors.white,
                                  ),
                                  items: _boutiqueChoices.entries
                                      .map(
                                        (entry) => DropdownMenuItem(
                                          value: entry.key,
                                          child: Text(entry.value),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: _inputsLocked
                                      ? null
                                      : (value) => setState(() {
                                            _boutiqueBatchId = value;
                                          }),
                                ),
                              ],
                            ],

                            const SizedBox(height: 12),

                            TextFormField(
                              controller: _montantController,
                              readOnly: _inputsLocked,
                              autovalidateMode:
                                  AutovalidateMode.onUserInteraction,
                              onChanged: (_) {
                                if (_expectedRefund != null) setState(() {});
                              },
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: InputDecoration(
                                hintText: 'Montant (€)',
                                prefixIcon: const Icon(
                                  Icons.euro,
                                  color: AppColors.middenblauw,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                filled: true,
                                fillColor: Colors.white,
                              ),
                              validator: (value) {
                                if (value == null || value.isEmpty) {
                                  return 'Le montant est requis';
                                }
                                final montant = parseAmount(value);
                                if (montant == null || montant <= 0) {
                                  return 'Montant invalide';
                                }
                                return null;
                              },
                            ),
                            if (_amountDiffersFromExpected) ...[
                              const SizedBox(height: 8),
                              Container(
                                key: const ValueKey(
                                  'expense-expected-amount-warning',
                                ),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFF3C4),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: const Color(0xFFF59E0B),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Icon(
                                      Icons.info_outline,
                                      color: Color(0xFF92400E),
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'Le remboursement attendu est de '
                                        '${CurrencyFormatter.format(_expectedRefund!)}. '
                                        'Vérifiez le montant saisi si nécessaire; '
                                        'vous pouvez tout de même envoyer la demande.',
                                        style: const TextStyle(
                                          color: Color(0xFF78350F),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            const SizedBox(height: 12),

                            // Description
                            TextFormField(
                              controller: _descriptionController,
                              readOnly: _inputsLocked,
                              autovalidateMode:
                                  AutovalidateMode.onUserInteraction,
                              textCapitalization: TextCapitalization.sentences,
                              maxLines: 2,
                              textInputAction: TextInputAction.done,
                              onFieldSubmitted: (_) =>
                                  FocusScope.of(context).unfocus(),
                              decoration: InputDecoration(
                                hintText: 'Description de la dépense',
                                prefixIcon: const Icon(
                                  Icons.description,
                                  color: AppColors.middenblauw,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                filled: true,
                                fillColor: Colors.white,
                              ),
                              validator: (value) {
                                if (value == null || value.trim().isEmpty) {
                                  return 'La description est requise';
                                }
                                if (value.trim().length < 5) {
                                  return 'Description trop courte (min 5 caractères)';
                                }
                                return null;
                              },
                            ),

                            const SizedBox(height: 12),

                            // Date de la dépense
                            InkWell(
                              onTap: _inputsLocked ? null : _selectDate,
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 16,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: Colors.grey.shade400,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.calendar_today,
                                      color: AppColors.middenblauw,
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      DateFormatter.formatMedium(_selectedDate),
                                      style: const TextStyle(fontSize: 16),
                                    ),
                                  ],
                                ),
                              ),
                            ),

                            const SizedBox(height: 24),

                            // Section Justificatifs - 3 round buttons
                            const Text(
                              'Justificatifs',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Three round buttons: Scan, Photo, Gallery
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                // Scan button (not available on web)
                                if (!kIsWeb)
                                  _buildRoundButton(
                                    icon: Icons.document_scanner,
                                    label: 'Scanner',
                                    onPressed:
                                        _inputsLocked ? null : _scanDocument,
                                  ),
                                // Photo button
                                _buildRoundButton(
                                  icon: Icons.camera_alt,
                                  label: 'Photo',
                                  onPressed: _inputsLocked
                                      ? null
                                      : _pickImageFromCamera,
                                ),
                                // Gallery button
                                _buildRoundButton(
                                  icon: Icons.photo_library,
                                  label: 'Galerie',
                                  onPressed: _inputsLocked
                                      ? null
                                      : _pickImageFromGallery,
                                ),
                              ],
                            ),

                            const SizedBox(height: 16),

                            // Photos preview (disabled on web - Image.file not supported)
                            if (_selectedPhotos.isNotEmpty && !kIsWeb) ...[
                              Text(
                                '${_selectedPhotos.length} photo(s) sélectionnée(s)',
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: Colors.white70,
                                ),
                              ),
                              const SizedBox(height: 8),
                              GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  crossAxisSpacing: 8,
                                  mainAxisSpacing: 8,
                                ),
                                itemCount: _selectedPhotos.length,
                                itemBuilder: (context, index) {
                                  return Stack(
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(8),
                                        child: Image.file(
                                          File(_selectedPhotos[index].path),
                                          width: double.infinity,
                                          height: double.infinity,
                                          fit: BoxFit.cover,
                                        ),
                                      ),
                                      Positioned(
                                        top: 4,
                                        right: 4,
                                        child: InkWell(
                                          onTap: _inputsLocked
                                              ? null
                                              : () => _removePhoto(index),
                                          child: Container(
                                            padding: const EdgeInsets.all(4),
                                            decoration: const BoxDecoration(
                                              color: Colors.red,
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(
                                              Icons.close,
                                              color: Colors.white,
                                              size: 16,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: 24),
                            ] else if (_selectedPhotos.isNotEmpty &&
                                kIsWeb) ...[
                              // Web: show text only (no image preview)
                              Text(
                                '${_selectedPhotos.length} photo(s) sélectionnée(s)',
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: Colors.white70,
                                ),
                              ),
                              const SizedBox(height: 24),
                            ],

                            if (submissionMessage != null) ...[
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  submissionMessage,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],

                            if (!kIsWeb || _pendingDocuments == null)
                              Center(
                                child: FloatingActionButton.extended(
                                  onPressed:
                                      _isSubmitting ? null : _handleSubmit,
                                  backgroundColor: AppColors.middenblauw,
                                  icon: _isSubmitting
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            color: Colors.white,
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.send,
                                          color: Colors.white,
                                        ),
                                  label: Text(
                                    _isSubmitting
                                        ? 'Envoi...'
                                        : _pendingDocuments != null
                                            ? "Réessayer l'envoi"
                                            : _creationUnconfirmed
                                                ? 'Réessayer'
                                                : 'Soumettre',
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
