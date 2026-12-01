import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../config/app_colors.dart';
import '../../services/camera_permission_service.dart';
import '../../services/expense_receipt_image.dart';

enum ExpenseReceiptSource { scanner, camera, gallery }

Future<List<XFile>> pickExpenseReceipts(
  BuildContext context,
  ExpenseReceiptSource source, {
  required bool Function() canContinue,
}) async {
  final images =
      context.read<ExpenseReceiptImage?>() ?? const ExpenseReceiptImage();
  final prepared = <XFile>[];
  var refused = 0;
  try {
    if (source != ExpenseReceiptSource.gallery) {
      final allowed =
          await CameraPermissionService.handlePermissionWithDialog(context);
      if (!allowed || !canContinue()) return [];
    }
    final picker = ImagePicker();
    final List<XFile> selected;
    switch (source) {
      case ExpenseReceiptSource.scanner:
        final paths = await CunningDocumentScanner.getPictures(
            isGalleryImportAllowed: true);
        selected = paths?.map(XFile.new).toList() ?? [];
      case ExpenseReceiptSource.camera:
        final photo = await picker.pickImage(source: ImageSource.camera);
        selected = [if (photo != null) photo];
      case ExpenseReceiptSource.gallery:
        selected = await picker.pickMultiImage();
    }
    for (final file in selected) {
      if (!canContinue()) return [];
      try {
        prepared.add(await images.prepare(file));
      } on ExpenseReceiptImageException {
        refused++;
      }
    }
  } catch (error) {
    debugPrint('Erreur sélection justificatif : $error');
    if (context.mounted && canContinue()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Impossible de sélectionner le justificatif.'),
      ));
    }
  }
  if (!context.mounted || !canContinue()) return [];
  if (refused > 0) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text(
        'Certaines images ont été refusées. Choisissez des images qui peuvent '
        'être converties en JPEG de moins de 10 Mo.',
      ),
    ));
  }
  return prepared;
}

class ExpenseReceiptPickerButtons extends StatelessWidget {
  const ExpenseReceiptPickerButtons({super.key, required this.onPick});

  final ValueChanged<ExpenseReceiptSource>? onPick;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          if (!kIsWeb)
            _button(ExpenseReceiptSource.scanner, Icons.document_scanner,
                'Scanner'),
          _button(ExpenseReceiptSource.camera, Icons.camera_alt, 'Photo'),
          _button(ExpenseReceiptSource.gallery, Icons.photo_library, 'Galerie'),
        ],
      );

  Widget _button(ExpenseReceiptSource source, IconData icon, String label) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton(
            heroTag: null,
            tooltip: label,
            onPressed: onPick == null ? null : () => onPick!(source),
            backgroundColor: AppColors.middenblauw,
            child: Icon(icon, color: Colors.white),
          ),
          const SizedBox(height: 8),
          Text(label,
              style: const TextStyle(color: Colors.white, fontSize: 12)),
        ],
      );
}
