import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../services/profile_photo_camera_capture_session.dart';

/// Écran de capture photo avec vérification que le visage est bien positionné
class FaceCameraScreen extends StatefulWidget {
  const FaceCameraScreen({super.key, this.captureSession});

  final ProfilePhotoCameraCaptureSession? captureSession;

  @override
  State<FaceCameraScreen> createState() => _FaceCameraScreenState();
}

class _FaceCameraScreenState extends State<FaceCameraScreen> {
  CameraController? _cameraController;
  bool _isInitialized = false;
  bool _isProcessing = false;
  String? _errorMessage;
  File? _capturedPhoto;
  bool _showConfirmation = false;
  late final ProfilePhotoCameraCaptureSession _captureSession;

  @override
  void initState() {
    super.initState();
    _captureSession =
        widget.captureSession ?? ProfilePhotoCameraCaptureSession();
    _initializeCamera();
  }

  @override
  void dispose() {
    _cameraController?.dispose();
    unawaited(_captureSession.discard());
    super.dispose();
  }

  /// Initialiser la caméra
  Future<void> _initializeCamera() async {
    try {
      // Defense in depth : vérifier la permission caméra avant toute init.
      // Le flow amont (profile_screen._addOrChangePhoto) la demande déjà,
      // mais sans cette vérification ici, availableCameras() / initialize()
      // échouent silencieusement sur Android 13+ (surtout Samsung OneUI/Android 16).
      final camStatus = await Permission.camera.status;
      if (!camStatus.isGranted) {
        final requested = await Permission.camera.request();
        if (!requested.isGranted) {
          if (mounted) {
            setState(() {
              _errorMessage =
                  'Accès caméra refusé. Activez la caméra dans les réglages de l\'appareil pour prendre une photo de profil.';
            });
          }
          return;
        }
      }

      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() {
          _errorMessage = 'Aucune caméra disponible sur cet appareil';
        });
        return;
      }

      // Trouver la caméra frontale
      final frontCamera = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );

      _cameraController = CameraController(
        frontCamera,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );

      await _cameraController!.initialize();

      if (mounted) {
        setState(() {
          _isInitialized = true;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Erreur d\'initialisation de la caméra: $e';
      });
    }
  }

  /// Capturer la photo
  Future<void> _capturePhoto() async {
    if (_cameraController == null || !_cameraController!.value.isInitialized) {
      return;
    }

    try {
      setState(() => _isProcessing = true);

      // Prendre la photo
      final image = await _cameraController!.takePicture();
      await _captureSession.beginCapture(image.path);

      // Copier dans un dossier temporaire contrôlé par CalyMob. La session
      // conserve aussi le chemin cache original du plugin caméra.
      final Directory tempDir = await getTemporaryDirectory();
      final String fileName =
          'profile_photo_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final String newPath = '${tempDir.path}/$fileName';
      await _captureSession.createPreviewCopy(
        newPath,
        copyPath: (sourcePath, destinationPath) async {
          await File(sourcePath).copy(destinationPath);
        },
      );

      if (!mounted) {
        await _captureSession.discard();
        return;
      }

      // Afficher l'écran de confirmation
      setState(() {
        _capturedPhoto = File(newPath);
        _showConfirmation = true;
        _isProcessing = false;
      });
    } catch (e) {
      await _captureSession.discard();
      if (mounted) {
        _showError('Erreur lors de la capture: $e');
        setState(() => _isProcessing = false);
      }
    }
  }

  /// Confirmer la photo et la retourner
  Future<void> _confirmPhoto() async {
    if (_capturedPhoto != null && mounted) {
      setState(() => _isProcessing = true);
      try {
        final source = await _captureSession.confirm();
        if (mounted) Navigator.of(context).pop(source);
      } catch (e) {
        if (mounted) {
          _showError('Erreur lors de la confirmation: $e');
          setState(() => _isProcessing = false);
        }
      }
    }
  }

  /// Reprendre une nouvelle photo
  Future<void> _retakePhoto() async {
    setState(() {
      _isProcessing = true;
      _capturedPhoto = null;
      _showConfirmation = false;
    });
    await _captureSession.discard();
    if (mounted) setState(() => _isProcessing = false);
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          _showConfirmation ? 'Vérifier la photo' : 'Photo de profil',
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: _errorMessage != null
          ? _buildErrorView()
          : !_isInitialized
              ? _buildLoadingView()
              : _showConfirmation
                  ? _buildConfirmationView()
                  : _buildCameraView(),
    );
  }

  Widget _buildConfirmationView() {
    return Column(
      children: [
        // Photo preview met cirkel overlay
        Expanded(
          child: Stack(
            children: [
              // Photo
              Center(
                child: Image.file(
                  _capturedPhoto!,
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: double.infinity,
                ),
              ),
              // Overlay met cirkel
              CustomPaint(
                size: MediaQuery.of(context).size,
                painter: FaceOverlayPainter(),
              ),
            ],
          ),
        ),

        // Vraag aan gebruiker
        Container(
          padding: const EdgeInsets.all(20),
          color: Colors.black,
          child: Column(
            children: [
              const Icon(Icons.help_outline, color: Colors.orange, size: 32),
              const SizedBox(height: 12),
              const Text(
                'Est-ce que votre visage est bien visible\ndans le cercle ?',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Votre photo doit montrer clairement votre visage\npour être reconnu par les autres membres.',
                style: TextStyle(color: Colors.grey[400], fontSize: 14),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),

              // Boutons
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // Reprendre
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isProcessing ? null : _retakePhoto,
                      icon: const Icon(Icons.refresh, color: Colors.white),
                      label: const Text(
                        'Reprendre',
                        style: TextStyle(color: Colors.white),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Colors.white),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  // Confirmer
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _isProcessing ? null : _confirmPhoto,
                      icon: const Icon(Icons.check, color: Colors.white),
                      label: const Text(
                        'Oui, confirmer',
                        style: TextStyle(color: Colors.white),
                      ),
                      style: ElevatedButton.styleFrom(
                        foregroundColor: Colors.white, backgroundColor: Colors.green,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildErrorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 64, color: Colors.red),
            const SizedBox(height: 16),
            Text(
              _errorMessage!,
              style: const TextStyle(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Retour'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingView() {
    return const Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircularProgressIndicator(color: Colors.white),
          SizedBox(height: 16),
          Text(
            'Initialisation de la caméra...',
            style: TextStyle(color: Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraView() {
    final size = MediaQuery.of(context).size;
    final cameraAspectRatio = _cameraController!.value.aspectRatio;

    return Stack(
      children: [
        // Aperçu caméra
        SizedBox(
          width: size.width,
          height: size.height,
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: size.width,
              height: size.width * cameraAspectRatio,
              child: CameraPreview(_cameraController!),
            ),
          ),
        ),

        // Overlay avec cercle de guidage
        CustomPaint(size: size, painter: FaceOverlayPainter()),

        // Titre compact en haut (ne couvre pas le cercle)
        Positioned(
          top: 12,
          left: 16,
          right: 16,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.diversity_3,
                  color: Colors.lightBlueAccent,
                  size: 22,
                ),
                SizedBox(width: 8),
                Text(
                  'Who\'s Who Calypso',
                  style: TextStyle(
                    color: Colors.lightBlueAccent,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ),

        // Instructions en bas (au-dessus du bouton de capture)
        Positioned(
          bottom: 140,
          left: 16,
          right: 16,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                const Text(
                  'Positionnez votre visage dans le cercle',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  'Votre photo permet aux membres de vous reconnaître 🤿',
                  style: TextStyle(color: Colors.grey[300], fontSize: 12),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),

        // Bouton de capture en bas
        Positioned(
          bottom: 40,
          left: 0,
          right: 0,
          child: Center(
            child: GestureDetector(
              onTap: _isProcessing ? null : _capturePhoto,
              child: Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: !_isProcessing ? Colors.white : Colors.grey,
                  border: Border.all(color: Colors.white, width: 4),
                ),
                child: _isProcessing
                    ? const Padding(
                        padding: EdgeInsets.all(20.0),
                        child: CircularProgressIndicator(strokeWidth: 3),
                      )
                    : const Icon(
                        Icons.camera_alt,
                        size: 40,
                        color: Colors.black,
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Painter pour l'overlay de guidage du visage
class FaceOverlayPainter extends CustomPainter {
  FaceOverlayPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = Colors.white.withValues(alpha: 0.8);

    // Dessiner un cercle au centre
    final center = Offset(size.width / 2, size.height / 2 - 50);
    final radius = size.width * 0.35;

    canvas.drawCircle(center, radius, paint);

    // Ajouter un overlay sombre autour du cercle
    final overlayPaint = Paint()..color = Colors.black.withValues(alpha: 0.5);

    final path = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
      ..addOval(Rect.fromCircle(center: center, radius: radius))
      ..fillType = PathFillType.evenOdd;

    canvas.drawPath(path, overlayPaint);
  }

  @override
  bool shouldRepaint(FaceOverlayPainter oldDelegate) {
    return false;
  }
}
