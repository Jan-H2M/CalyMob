import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' hide AuthProvider;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import '../../config/app_colors.dart';
import '../../providers/auth_provider.dart';
import '../../providers/member_provider.dart';
import '../../models/member_profile.dart';
import '../../services/profile_service.dart';
import '../../services/notification_service.dart';
import '../../services/biometric_service.dart';
import '../../services/app_update_service.dart';
import '../../providers/unread_count_provider.dart';
import '../auth/login_screen.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'ocean_settings_screen.dart';
import 'privacy_policy_screen.dart';
import 'change_password_screen.dart';
import 'notification_preferences_screen.dart';
import 'calendar_feed_screen.dart';
import '../../widgets/ocean/ocean_gradient_background.dart';
import '../../widgets/profile/birthday_sharing_switch.dart';

/// Écran des paramètres
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    this.profileService,
    this.notificationService,
    this.biometricService,
    this.runStartupChecks = true,
  });

  final ProfileService? profileService;
  final NotificationService? notificationService;
  final BiometricService? biometricService;
  final bool runStartupChecks;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final String _clubId = 'calypso';
  late final ProfileService _profileService =
      widget.profileService ?? ProfileService();
  late final NotificationService _notificationService =
      widget.notificationService ?? NotificationService();
  late final BiometricService _biometricService =
      widget.biometricService ?? BiometricService();
  final TextEditingController _phoneController = TextEditingController();

  bool _isLoading = false;
  bool _notificationsEnabled = false;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  String _biometricTypeName = 'Biométrie';
  AppUpdateStatus? _updateStatus;

  // Store-sync state (Jan-only feature)
  bool _syncingVersion = false;
  String? _liveIosVersion;
  String? _liveAndroidVersion;
  bool _liveVersionsFetched = false;

  @override
  void initState() {
    super.initState();
    if (widget.runStartupChecks) {
      _checkBiometricStatus();
      _checkForUpdate();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_liveVersionsFetched) {
      _liveVersionsFetched = true;
      final memberProvider = context.read<MemberProvider>();
      if (memberProvider.email == 'jan@h2m.ai') {
        _fetchLiveStoreVersions();
      }
    }
  }

  Future<void> _fetchLiveStoreVersions() async {
    try {
      final live = await AppUpdateService.fetchBothStoreVersions();
      if (mounted) {
        setState(() {
          _liveIosVersion = live.iosVersion;
          _liveAndroidVersion = live.androidVersion;
        });
      }
    } catch (e) {
      debugPrint('⚠️ Settings: Failed to fetch live store versions: $e');
    }
  }

  Future<void> _checkForUpdate({bool forceCheck = false}) async {
    try {
      final status =
          await AppUpdateService.checkForUpdate(forceCheck: forceCheck);
      if (mounted) {
        setState(() => _updateStatus = status);
      }
    } catch (e) {
      debugPrint('⚠️ Settings: Failed to check for update: $e');
    }
  }

  Future<void> _checkBiometricStatus() async {
    try {
      final available = await _biometricService.isBiometricAvailable();

      // Read secure storage separately - can fail after app reinstall
      // on some Android devices (KeyStore issues)
      bool enabled = false;
      bool hasCredentials = false;
      String typeName = 'Biométrie';
      try {
        enabled = await _biometricService.isBiometricLoginEnabled();
        hasCredentials = await _biometricService.hasStoredCredentials();
        typeName = await _biometricService.getBiometricTypeName();
      } catch (e, stack) {
        // SecureStorage failed - show toggle but as disabled
        // User can re-enable by logging out and back in
        FirebaseCrashlytics.instance.recordError(
          e,
          stack,
          reason:
              'settings_screen: SecureStorage read failed (KeyStore issue?)',
        );
      }

      if (mounted) {
        setState(() {
          _biometricAvailable = available;
          _biometricEnabled = enabled && hasCredentials;
          _biometricTypeName = typeName;
        });
      }
    } catch (e, stack) {
      // isBiometricAvailable itself failed - update state to show diagnostic
      FirebaseCrashlytics.instance.recordError(
        e,
        stack,
        reason: 'settings_screen: _checkBiometricStatus completely failed',
      );
      if (mounted) {
        setState(() {
          _biometricAvailable = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _toggleBiometric(bool value) async {
    if (!value) {
      // Désactiver la biométrie
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Désactiver $_biometricTypeName ?'),
          content: const Text(
            'Vous devrez saisir votre email et mot de passe pour vous connecter.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.red),
              child: const Text('Désactiver',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );

      if (confirmed == true) {
        await _biometricService.disableBiometricLogin();
        if (mounted) {
          setState(() => _biometricEnabled = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('$_biometricTypeName désactivé'),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }
    } else {
      // Activer la biométrie : demander le mot de passe pour sauvegarder les credentials
      await _enableBiometricFromSettings();
    }
  }

  Future<void> _enableBiometricFromSettings() async {
    final passwordController = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final password = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Activer $_biometricTypeName'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Entrez votre mot de passe pour activer $_biometricTypeName.',
                style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: passwordController,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Mot de passe',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.lock_outline),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Veuillez entrer votre mot de passe';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(context, passwordController.text);
              }
            },
            child: const Text('Activer'),
          ),
        ],
      ),
    );

    passwordController.dispose();

    if (password == null || !mounted) return;

    // Vérifier le mot de passe via Firebase reauthentication
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.email == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Erreur : utilisateur non connecté'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      final credential = EmailAuthProvider.credential(
        email: user.email!,
        password: password,
      );
      await user.reauthenticateWithCredential(credential);

      // Mot de passe vérifié — sauvegarder les credentials et activer la biométrie
      await _biometricService.saveCredentials(user.email!, password);

      if (mounted) {
        setState(() => _biometricEnabled = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$_biometricTypeName activé'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        String message;
        if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
          message = 'Mot de passe incorrect';
        } else if (e.code == 'too-many-requests') {
          message = 'Trop de tentatives. Réessayez plus tard.';
        } else {
          message = 'Erreur d\'authentification : ${e.message}';
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), backgroundColor: Colors.red),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur inattendue : $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _updatePhoneNumber(MemberProfile profile) async {
    _phoneController.text = profile.phoneNumber ?? '';

    final newPhone = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Numéro de téléphone'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Format international recommandé (ex: +32 474 12 34 56)',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _phoneController,
              decoration: const InputDecoration(
                labelText: 'Numéro de téléphone',
                hintText: '+32 474 12 34 56',
                prefixIcon: Icon(Icons.phone),
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.phone,
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline,
                      size: 16, color: Colors.blue.shade700),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Ce numéro sera utilisé pour WhatsApp si vous activez le partage',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context, _phoneController.text.trim());
            },
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );

    if (newPhone != null && mounted) {
      setState(() => _isLoading = true);

      try {
        final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
        await _profileService.updatePhoneNumber(
          _clubId,
          userId,
          newPhone.isEmpty ? null : newPhone,
        );

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('✅ Numéro de téléphone mis à jour'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('❌ Erreur: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    }
  }

  Future<void> _toggleNotifications(bool value, MemberProfile profile) async {
    if (value) {
      // Activer les notifications
      final permitted = await _notificationService.requestPermission();

      if (!permitted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                  'Veuillez autoriser les notifications dans les paramètres de votre appareil'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }

      setState(() => _isLoading = true);

      try {
        final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
        await _notificationService.saveTokenToFirestore(
          _clubId,
          userId,
          explicitEnable: true,
        );

        if (mounted) {
          setState(() => _notificationsEnabled = true);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('✅ Notifications activées'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('❌ Erreur: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    } else {
      // Désactiver les notifications
      setState(() => _isLoading = true);

      try {
        final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
        await _notificationService.removeTokenFromFirestore(_clubId, userId);

        if (mounted) {
          setState(() => _notificationsEnabled = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('✅ Notifications désactivées'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('❌ Erreur: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    }
  }

  Future<void> _updateContactSharing(
    bool shareEmail,
    bool sharePhone,
  ) async {
    setState(() => _isLoading = true);

    try {
      final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
      await _profileService.updateContactSharing(
        _clubId,
        userId,
        shareEmail: shareEmail,
        sharePhone: sharePhone,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Préférences de partage mises à jour'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Erreur: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _updateBirthdaySharing(bool value) async {
    setState(() => _isLoading = true);

    try {
      final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
      await _profileService.updateBirthdaySharing(
        _clubId,
        userId,
        shareBirthday: value,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Préférence anniversaire mise à jour'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Erreur: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _updateUsesCarnet(bool value) async {
    setState(() => _isLoading = true);
    try {
      final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
      await _profileService.updateUsesCarnet(_clubId, userId, value);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              value
                  ? 'Le carnet reste actif : tu recevras encore les invitations.'
                  : 'Carnet désactivé : plus d’invitations ni de notifications.',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Erreur: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _updatePhotoConsents(
    MemberProfile profile, {
    required bool consentInternal,
    required bool consentExternal,
  }) async {
    // Si on retire le consentement interne, afficher une confirmation
    if (!consentInternal && profile.hasPhoto) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('⚠️ Retirer le consentement'),
          content: const Text(
            'En retirant votre consentement, votre photo de profil sera supprimée définitivement.\n\n'
            'Cette action est conforme au RGPD (Article 17 - Droit à l\'effacement).\n\n'
            'Voulez-vous continuer ?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.red),
              child: const Text('Supprimer',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );

      if (confirmed != true) return;
    }

    setState(() => _isLoading = true);

    try {
      final userId = context.read<AuthProvider>().currentUser?.uid ?? '';
      await _profileService.updatePhotoConsents(
        _clubId,
        userId,
        consentInternal: consentInternal,
        consentExternal: consentExternal,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              consentInternal
                  ? '✅ Consentements mis à jour'
                  : '✅ Consentement retiré - Photo supprimée',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Erreur: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final userId = context.watch<AuthProvider>().currentUser?.uid ?? '';

    // Guard: don't render if user is not logged in (prevents Firestore empty path error)
    if (userId.isEmpty) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Paramètres', style: TextStyle(color: Colors.white)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: OceanGradientBackground(
        creatures: CreatureSet.bubbles,
        child: SafeArea(
          child: StreamBuilder<MemberProfile?>(
            stream: _profileService.watchProfile(_clubId, userId),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(
                    child: CircularProgressIndicator(color: Colors.white));
              }

              if (!snapshot.hasData || snapshot.data == null) {
                return const Center(
                  child: Text('Erreur de chargement du profil',
                      style: TextStyle(color: Colors.white)),
                );
              }

              final profile = snapshot.data!;
              // Alleen notificatie status syncen als we niet bezig zijn met een update
              if (!_isLoading) {
                _notificationsEnabled = profile.notificationsEnabled;
              }

              return Stack(
                children: [
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      // Contact
                      _buildSectionHeader('Contact'),
                      _buildContactSection(profile),

                      const SizedBox(height: 24),

                      // Sécurité
                      _buildSectionHeader('Sécurité'),
                      _buildSecuritySection(),
                      const SizedBox(height: 24),

                      // Notifications
                      _buildSectionHeader('Notifications'),
                      _buildNotificationsSection(profile),

                      const SizedBox(height: 24),

                      _buildSectionHeader('Carnet de plongée'),
                      _buildCarnetSection(profile),

                      const SizedBox(height: 24),

                      // Agenda
                      _buildSectionHeader('Agenda'),
                      _buildCalendarSection(),

                      const SizedBox(height: 24),

                      // Vie privée
                      _buildSectionHeader('Vie privée'),
                      _buildPrivacySection(profile),

                      const SizedBox(height: 24),

                      // Fond océan
                      _buildSectionHeader('Apparence'),
                      _buildAppearanceSection(),

                      const SizedBox(height: 24),

                      // Application
                      _buildSectionHeader('Application'),
                      _buildApplicationSection(),

                      // Admin: Version publishing (alleen zichtbaar voor admin/superadmin)
                      _buildVersionPublishSection(),

                      const SizedBox(height: 24),

                      // Mon compte
                      _buildSectionHeader('Mon compte'),
                      _buildAccountSection(profile),
                    ],
                  ),
                  if (_isLoading)
                    Container(
                      color: Colors.black54,
                      child: const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
    );
  }

  Widget _buildContactSection(MemberProfile profile) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.phone, color: Colors.blue),
            title: const Text('Numéro de téléphone'),
            subtitle: Text(
              profile.phoneNumber ?? 'Non défini',
              style: TextStyle(
                color:
                    profile.phoneNumber != null ? Colors.black87 : Colors.grey,
              ),
            ),
            trailing: const Icon(Icons.edit, size: 20),
            onTap: () => _updatePhoneNumber(profile),
          ),
          const Divider(height: 1),
          BirthdaySharingSwitch(
            value: profile.shareBirthday,
            onChanged:
                _isLoading ? null : (value) => _updateBirthdaySharing(value),
          ),
        ],
      ),
    );
  }

  Widget _buildSecuritySection() {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          // Password change option
          ListTile(
            leading: const Icon(Icons.lock_reset, color: AppColors.middenblauw),
            title: const Text('Changer mon mot de passe'),
            subtitle: const Text(
              'Modifier votre mot de passe de connexion',
              style: TextStyle(fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const ChangePasswordScreen(),
                ),
              );
            },
          ),
          // Biometric toggle (always visible, disabled with message if not available)
          const Divider(height: 1),
          if (_biometricAvailable)
            SwitchListTile(
              value: _biometricEnabled,
              onChanged: _toggleBiometric,
              title: Text('Connexion avec $_biometricTypeName'),
              subtitle: Text(
                _biometricEnabled
                    ? 'Connectez-vous rapidement avec $_biometricTypeName'
                    : 'Activez pour vous connecter rapidement',
                style: TextStyle(
                  fontSize: 12,
                  color: _biometricEnabled
                      ? Colors.green.shade700
                      : Colors.grey.shade600,
                ),
              ),
              secondary: Icon(
                _biometricTypeName == 'Face ID'
                    ? Icons.face
                    : _biometricTypeName == 'Biométrie'
                        ? Icons.lock
                        : Icons.fingerprint,
                color: _biometricEnabled ? Colors.green : Colors.grey,
                size: 28,
              ),
            )
          else
            Column(
              children: [
                ListTile(
                  leading: const Icon(
                    Icons.fingerprint,
                    color: Colors.grey,
                    size: 28,
                  ),
                  title: const Text(
                    'Connexion biométrique',
                    style: TextStyle(color: Colors.grey),
                  ),
                  subtitle: const Text(
                    'Aucune biométrie détectée. Configurez d\'abord '
                    'une empreinte digitale ou la reconnaissance faciale '
                    'dans les Paramètres de votre appareil, puis relancez l\'application.',
                    style: TextStyle(fontSize: 12, color: Colors.orange),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.refresh, color: Colors.blue),
                    tooltip: 'Vérifier à nouveau',
                    onPressed: _checkBiometricStatus,
                  ),
                ),
                // Diagnostic info for debugging
                if (_biometricService.lastDiagnostic.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      'Diagnostic: ${_biometricService.lastDiagnostic}',
                      style:
                          TextStyle(fontSize: 10, color: Colors.grey.shade500),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildNotificationsSection(MemberProfile profile) {
    final cursorReadState =
        context.watch<UnreadCountProvider>().usesCursorReadState;
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          SwitchListTile(
            value: _notificationsEnabled,
            onChanged: (value) => _toggleNotifications(value, profile),
            title: const Text('Notifications push'),
            subtitle:
                const Text('Recevoir des notifications sur les événements'),
            secondary: const Icon(Icons.notifications, color: Colors.orange),
          ),
          if (_notificationsEnabled || cursorReadState) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.tune, color: AppColors.middenblauw),
              title: const Text('Préférences de notifications'),
              subtitle: const Text(
                'Choisir quels types de notifications recevoir',
                style: TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const NotificationPreferencesScreen(),
                  ),
                );
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(
                Icons.mark_email_read,
                color: AppColors.middenblauw,
              ),
              title: const Text('Marquer tout comme lu'),
              subtitle: const Text(
                'Remettre le badge à zéro et effacer les notifications en attente',
                style: TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: _markAllAsRead,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCarnetSection(MemberProfile profile) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: SwitchListTile(
        value: profile.usesCarnet,
        onChanged: _updateUsesCarnet,
        title: const Text('J’utilise le carnet'),
        subtitle: const Text(
          'Si tu le désactives, les invitations pour enregistrer ou modifier une plongée sont acceptées automatiquement, sans notification.',
          style: TextStyle(fontSize: 12),
        ),
        secondary: Icon(
          Icons.menu_book_outlined,
          color: profile.usesCarnet ? AppColors.middenblauw : Colors.grey,
        ),
      ),
    );
  }

  Widget _buildCalendarSection() {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        leading: const Icon(Icons.calendar_month, color: AppColors.middenblauw),
        title: const Text('Synchronisation calendrier'),
        subtitle: const Text(
          'Ajouter les sorties Calypso à mon agenda personnel',
          style: TextStyle(fontSize: 12),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => const CalendarFeedScreen(),
            ),
          );
        },
      ),
    );
  }

  /// Fix #7: Marquer tout comme lu — zet wildcard baseline lokaal, reset
  /// Firestore counters, clear badge, cancel alle pending notificaties,
  /// en refresh de UnreadCountProvider.
  Future<void> _markAllAsRead() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tout marquer comme lu ?'),
        content: const Text(
          'Tous les messages et annonces non lus seront considérés comme lus. '
          'Cette action ne peut pas être annulée.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.middenblauw,
              foregroundColor: Colors.white,
            ),
            child: const Text('Confirmer'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isLoading = true);

    try {
      final unreadProvider = context.read<UnreadCountProvider>();
      // Advance both active and rollback authority. OFF/shadow also mirrors
      // these roots so re-enabling cursor mode cannot resurrect read content.
      await unreadProvider.markEventsSeen();
      await unreadProvider.markCommunicationSeen();
      if (!unreadProvider.usesCursorReadState) {
        final userId = FirebaseAuth.instance.currentUser?.uid;
        if (userId == null) {
          throw Exception('Utilisateur non connecté');
        }

        // Reset legacy Firestore counters via dot-notation.
        await FirebaseFirestore.instance
            .collection('clubs')
            .doc(_clubId)
            .collection('members')
            .doc(userId)
            .update({
          'unread_counts.announcements': 0,
          'unread_counts.event_messages': 0,
          'unread_counts.team_messages': 0,
          'unread_counts.session_messages': 0,
          'unread_counts.medical_certificates': 0,
          'unread_counts.total': 0,
          'unread_counts.last_updated': FieldValue.serverTimestamp(),
        });
      }

      // 3. Wis badge + pending notificaties
      await _notificationService.clearBadge();
      try {
        await FlutterLocalNotificationsPlugin().cancelAll();
      } catch (e) {
        debugPrint('⚠️ cancelAll failed (niet erg): $e');
      }

      // 4. Refresh de UnreadCountProvider zodat de UI direct bijwerkt
      if (mounted) {
        await unreadProvider.refresh();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Tous les messages marqués comme lus'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Erreur: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _buildPrivacySection(MemberProfile profile) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          // Consentement usage interne photo (REQUIS)
          SwitchListTile(
            value: profile.consentInternalPhoto,
            onChanged: (value) => _updatePhotoConsents(
              profile,
              consentInternal: value,
              consentExternal: value ? profile.consentExternalPhoto : false,
            ),
            title: const Text('Usage interne des photos'),
            subtitle: Text(
              profile.consentInternalPhoto
                  ? 'Vos photos sont visibles par les membres du club'
                  : 'Requis pour ajouter une photo de profil',
              style: TextStyle(
                fontSize: 12,
                color: profile.consentInternalPhoto
                    ? Colors.green.shade700
                    : Colors.orange.shade700,
              ),
            ),
            secondary: Icon(
              Icons.people,
              color:
                  profile.consentInternalPhoto ? Colors.green : Colors.orange,
            ),
          ),

          if (profile.consentInternalPhoto) ...[
            const Divider(height: 1),
            // Consentement usage externe photo (OPTIONNEL)
            SwitchListTile(
              value: profile.consentExternalPhoto,
              onChanged: (value) => _updatePhotoConsents(
                profile,
                consentInternal: profile.consentInternalPhoto,
                consentExternal: value,
              ),
              title: const Text('Usage externe des photos'),
              subtitle: const Text(
                'Autoriser l\'utilisation de vos photos sur les réseaux sociaux, site web public, publications, etc.',
                style: TextStyle(fontSize: 12),
              ),
              secondary: const Icon(Icons.public, color: Colors.blue),
            ),
          ],

          const Divider(height: 1, thickness: 2),

          SwitchListTile(
            value: profile.shareEmail,
            onChanged: (value) =>
                _updateContactSharing(value, profile.sharePhone),
            title: const Text('Partager mon email'),
            subtitle: const Text('Visible dans "Who\'s Who"'),
            secondary: const Icon(Icons.email, color: Colors.blue),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: profile.sharePhone,
            onChanged: profile.phoneNumber != null
                ? (value) => _updateContactSharing(profile.shareEmail, value)
                : null,
            title: const Text('Partager mon téléphone'),
            subtitle: Text(
              profile.phoneNumber != null
                  ? 'WhatsApp visible dans "Who\'s Who"'
                  : 'Ajoutez d\'abord un numéro de téléphone',
            ),
            secondary: Icon(
              Icons.phone,
              color: profile.phoneNumber != null ? Colors.green : Colors.grey,
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading:
                const Icon(Icons.privacy_tip, color: AppColors.middenblauw),
            title: const Text('Politique de confidentialité'),
            subtitle: const Text('RGPD et protection des données'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const PrivacyPolicyScreen(),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _forceCheckForUpdate() async {
    await _checkForUpdate(forceCheck: true);
  }

  Widget _buildAppearanceSection() {
    return Card(
      child: ListTile(
        leading: const Icon(Icons.water, color: AppColors.lichtblauw),
        title: const Text('Fond océan'),
        subtitle: const Text('Personnaliser l\'animation de fond'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const OceanSettingsScreen()),
          );
        },
      ),
    );
  }

  Widget _buildApplicationSection() {
    final hasUpdate = _updateStatus?.updateAvailable ?? false;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          ListTile(
            leading: Icon(
              hasUpdate ? Icons.system_update : Icons.check_circle,
              color: hasUpdate ? Colors.orange : Colors.green,
            ),
            title: Text(
              _updateStatus != null
                  ? 'Version ${_updateStatus!.currentVersion}'
                  : 'Version ...',
            ),
            subtitle: Text(
              hasUpdate
                  ? 'Version ${_updateStatus!.latestVersion} disponible'
                  : 'Vous êtes à jour',
              style: TextStyle(
                fontSize: 12,
                color:
                    hasUpdate ? Colors.orange.shade700 : Colors.green.shade700,
              ),
            ),
            trailing: hasUpdate
                ? ElevatedButton.icon(
                    onPressed: () =>
                        AppUpdateService.openStore(status: _updateStatus),
                    icon: const Icon(Icons.download, size: 16),
                    label: const Text('Mettre à jour'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                  )
                : IconButton(
                    icon: const Icon(Icons.refresh, size: 20),
                    tooltip: 'Vérifier les mises à jour',
                    onPressed: _forceCheckForUpdate,
                  ),
          ),
        ],
      ),
    );
  }

  /// Jan-only: Synchroniseer de gepubliceerde app-versie met de laagste live
  /// versie uit de App Store en Play Store. Zichtbaar alleen voor jan@h2m.ai.
  Widget _buildVersionPublishSection() {
    final memberProvider = context.watch<MemberProvider>();

    // Uitsluitend zichtbaar voor Jan
    if (memberProvider.email != 'jan@h2m.ai') return const SizedBox.shrink();

    final publishedVersion = _updateStatus?.latestVersion;
    final iosLabel =
        _liveIosVersion != null ? _liveIosVersion! : 'en cours…';
    final androidLabel =
        _liveAndroidVersion != null ? _liveAndroidVersion! : 'en cours…';

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Card(
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: ListTile(
          leading: const Icon(Icons.sync, color: AppColors.middenblauw),
          title: const Text('Synchroniser la version'),
          subtitle: Text(
            'iOS : $iosLabel   Android : $androidLabel\n'
            'Publiée : ${publishedVersion ?? '…'}',
            style: const TextStyle(fontSize: 12),
          ),
          isThreeLine: true,
          trailing: ElevatedButton(
            onPressed: _syncingVersion ? null : _syncStoreVersion,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.middenblauw,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              textStyle:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            child: _syncingVersion
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  )
                : const Text('Synchroniser'),
          ),
        ),
      ),
    );
  }

  /// Synchroniseer settings/app_version met de laagste live store-versie.
  /// Publiceert NIET de versie van het toestel dat de knop indrukt.
  Future<void> _syncStoreVersion() async {
    setState(() => _syncingVersion = true);

    try {
      // Haal live versies op uit beide stores
      final live = await AppUpdateService.fetchBothStoreVersions();
      if (mounted) {
        setState(() {
          _liveIosVersion = live.iosVersion;
          _liveAndroidVersion = live.androidVersion;
        });
      }

      // Fout als een of beide stores niet bereikbaar zijn
      if (!live.canSync) {
        final failedStore = live.bothFailed
            ? 'App Store et Play Store'
            : live.iosFailed
                ? 'App Store (iOS)'
                : 'Play Store (Android)';
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Impossible de lire la version sur le $failedStore. '
                'Synchronisation annulée.',
              ),
              backgroundColor: AppColors.error,
            ),
          );
        }
        return;
      }

      // Kies de laagste versie zodat gebruikers op beide platforms worden bediend
      final syncVersion =
          AppUpdateService.pickLowestVersion(live.iosVersion, live.androidVersion)!;

      // Bevestigingsdialoog
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Synchroniser la version ?'),
          content: Text(
            'iOS : ${live.iosVersion}   Android : ${live.androidVersion}\n\n'
            'La version la plus basse ($syncVersion) sera publiée dans '
            'Firestore. Tous les utilisateurs avec une version antérieure '
            'verront une notification de mise à jour.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.middenblauw,
                foregroundColor: Colors.white,
              ),
              child: const Text('Synchroniser'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      // Lees bestaande data om minSupportedVersion te bewaren
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('app_version')
          .get();

      final existingData = doc.exists ? doc.data() ?? {} : {};

      await FirebaseFirestore.instance
          .collection('settings')
          .doc('app_version')
          .set({
        'version': syncVersion,
        'buildNumber': null,
        'forceRefresh': false,
        'message': null,
        'updatedAt': FieldValue.serverTimestamp(),
        'source': 'calymob_admin_sync',
        'minSupportedVersion': existingData['minSupportedVersion'],
      });

      // Clear cache zodat de nieuwe status direct zichtbaar is
      AppUpdateService.clearCache();
      await _checkForUpdate();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Version $syncVersion synchronisée avec succès !'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingVersion = false);
    }
  }

  Widget _buildAccountSection(MemberProfile profile) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text(
              'Déconnexion',
              style: TextStyle(color: Colors.red),
            ),
            subtitle: const Text(
              'Se déconnecter de CalyMob',
              style: TextStyle(fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right, color: Colors.red),
            onTap: _handleLogout,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.delete_forever, color: Colors.red),
            title: const Text(
              'Supprimer mon compte',
              style: TextStyle(color: Colors.red),
            ),
            subtitle: const Text(
              'Suppression définitive de toutes vos données',
              style: TextStyle(fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right, color: Colors.red),
            onTap: () => _showDeleteAccountDialog(profile),
          ),
        ],
      ),
    );
  }

  Future<void> _handleLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text('Voulez-vous vous déconnecter ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.red),
            child: const Text(
              'Déconnecter',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await context.read<AuthProvider>().logout();
    if (!mounted) return;
    context.read<MemberProvider>().clear();
    await context.read<UnreadCountProvider>().clear();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _showDeleteAccountDialog(MemberProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red, size: 28),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Supprimer votre compte ?',
                style: TextStyle(color: Colors.red),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '⚠️ Cette action est irréversible !',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.red,
                      ),
                    ),
                    SizedBox(height: 8),
                    Text(
                      'Toutes vos données personnelles seront supprimées :',
                      style: TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _buildDeleteInfoItem(
                  Icons.person, 'Vos informations personnelles'),
              _buildDeleteInfoItem(Icons.photo, 'Votre photo de profil'),
              _buildDeleteInfoItem(
                  Icons.notifications, 'Vos préférences de notifications'),
              _buildDeleteInfoItem(
                  Icons.fingerprint, 'Vos données biométriques locales'),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline,
                        size: 20, color: Colors.blue.shade700),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Conformément au RGPD, vos inscriptions aux activités et notes de frais seront anonymisées mais conservées pour des raisons légales.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Supprimer définitivement'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await _performAccountDeletion();
    }
  }

  Widget _buildDeleteInfoItem(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.grey.shade600),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                color: Colors.grey.shade700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _performAccountDeletion() async {
    setState(() => _isLoading = true);

    try {
      final authProvider = context.read<AuthProvider>();
      await authProvider.deleteAccount(clubId: _clubId);

      if (mounted) {
        // Afficher un message de confirmation
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Votre compte a été supprimé'),
            backgroundColor: Colors.green,
            duration: Duration(seconds: 3),
          ),
        );

        // Naviguer vers l'écran de login (remplace toute la stack)
        Navigator.of(context)
            .pushNamedAndRemoveUntil('/login', (route) => false);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                '❌ Erreur: ${e.toString().replaceFirst('Exception: ', '')}'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }
}
