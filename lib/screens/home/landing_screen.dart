import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../config/firebase_config.dart';
import '../../providers/auth_provider.dart';
import '../../providers/member_provider.dart';
import '../../providers/unread_count_provider.dart';
import '../../services/app_update_service.dart';
import '../../services/avatar_nudge_service.dart';
import '../../services/sensitive_info_service.dart';
import '../../seasonal/seasonal_overlay.dart';
import '../../seasonal/seasonal_quality.dart';
import '../../seasonal/seasonal_schedule.dart';
import '../../utils/club_role_utils.dart';
import '../../utils/solar_time.dart';
import '../../widgets/ocean_background.dart';
import '../../widgets/ocean/ocean_config.dart';
import '../../widgets/profile_tile.dart';
import '../auth/login_screen.dart';
import '../operations/operations_list_screen.dart';
import '../communication/communication_hub_screen.dart';
import '../boutique/boutique_screen.dart';
import '../profile/profile_screen.dart';
import '../profile/identite_screen.dart';
import '../profile/mes_informations_screen.dart';
import '../../widgets/profile/profile_completion_nudge_dialog.dart';
import '../profile/who_is_who_screen.dart';
import '../training/parcours_hub_screen.dart';
import '../../services/boutique/boutique_access_service.dart';

@visibleForTesting
int landingCommunicationBadgeCount({
  required bool cursorMode,
  required int announcements,
  required int teamMessages,
  required int sessionMessages,
}) =>
    cursorMode
        ? announcements + teamMessages + sessionMessages
        : announcements + teamMessages;

/// Landing page avec thème maritime animé et boutons ronds
class LandingScreen extends StatefulWidget {
  const LandingScreen({Key? key}) : super(key: key);

  @override
  State<LandingScreen> createState() => _LandingScreenState();
}

class _LandingScreenState extends State<LandingScreen>
    with WidgetsBindingObserver {
  final SensitiveInfoService _sensitiveInfoService = SensitiveInfoService();
  String _versionString = '';
  OceanParams? _oceanParams;
  bool _avatarNudgeChecked = false;

  // Fêtes de fin d'année : l'état ne dépend que de la date. Il est relu chaque
  // minute pour que l'écran change tout seul à minuit ou en soirée.
  SeasonalState _season = SeasonalSchedule.at(DateTime.now());
  Timer? _seasonTimer;
  final ValueNotifier<double> _oceanClock = ValueNotifier(0);

  // Mesure la fluidité réelle : un téléphone qui ne suit pas passe tout seul
  // en version allégée de la couche de fêtes.
  final SeasonalQuality _seasonQuality = SeasonalQuality();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _seasonTimer =
        Timer.periodic(const Duration(minutes: 1), (_) => _refreshSeason());
    _seasonQuality.addListener(_onSeasonQualityChanged);
    if (_season.active) {
      _seasonQuality.load().then((_) {
        if (mounted) _seasonQuality.startMeasuring();
      });
    }
    _loadVersionInfo();
    _loadOceanParams();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runInitialPrompts();
    });
  }

  Future<void> _runInitialPrompts() async {
    if (!mounted) return;
    _initFromMemberProvider();
    await _checkForAppUpdate();
    await _checkAvatarNudge();
  }

  /// Relit le calendrier des fêtes ; ne reconstruit l'écran que si l'état a
  /// réellement changé (jamais hors saison).
  void _refreshSeason() {
    final next = SeasonalSchedule.at(DateTime.now());
    if (mounted && next != _season) setState(() => _season = next);
  }

  void _onSeasonQualityChanged() {
    if (mounted) setState(() {});
  }

  double _oceanHour() => (_oceanParams != null && !_oceanParams!.useRealTime)
      ? _oceanParams!.fixedHour
      : SolarTime.currentTableHour();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshSeason();
      // In cursor mode this is the canonical foreground badge refresh; it
      // updates AppBadgePlus even when the derived total is zero.
      context.read<UnreadCountProvider>().refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _seasonTimer?.cancel();
    _seasonQuality.removeListener(_onSeasonQualityChanged);
    _seasonQuality.dispose();
    _oceanClock.dispose();
    super.dispose();
  }

  Future<void> _loadVersionInfo() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _versionString =
              'Version ${packageInfo.version} (${packageInfo.buildNumber})';
        });
      }
    } catch (e) {
      debugPrint('Error loading version info: $e');
    }
  }

  Future<void> _loadOceanParams() async {
    final params = await OceanParams.load();
    if (mounted) {
      setState(() => _oceanParams = params);
    }
  }

  void _initFromMemberProvider() {
    if (!mounted) return;

    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final memberProvider = Provider.of<MemberProvider>(context, listen: false);
    final uid = authProvider.currentUser?.uid;
    if (uid == null) return;

    final roles = memberProvider.clubStatuten;
    final includeAllTeamChannels = ClubRoleUtils.hasAdminAccess(
      roles,
      appRole: memberProvider.appRole,
    );

    final unreadProvider =
        Provider.of<UnreadCountProvider>(context, listen: false);
    unreadProvider.listen(
      FirebaseConfig.defaultClubId,
      uid,
      roles: roles,
      includeAllTeamChannels: includeAllTeamChannels,
      plongeurCode: memberProvider.plongeurCode,
      targetFormationLevel: memberProvider.targetFormationLevel,
      formationActive: memberProvider.formationActive,
    );
  }

  // v2.2 (Phase C 2026-05-13): the Piscine + Finances tiles have moved out
  // of the landing grid into the role-gated "Mes accès" section of Mon Profil.
  // The landing now shows 5 universal tiles in a 3+2 layout. The _clubStatuten
  // state is kept around because the avatar nudge + future onboarding banners
  // still need it.

  Future<void> _checkForAppUpdate() async {
    if (!mounted) return;
    await AppUpdateService.showUpdateDialogIfNeeded(context);
  }

  Future<void> _checkAvatarNudge() async {
    if (_avatarNudgeChecked || !mounted) return;

    final authProvider = context.read<AuthProvider>();
    final memberProvider = context.read<MemberProvider>();
    final userId = authProvider.currentUser?.uid ?? '';
    if (userId.isEmpty) return;

    _avatarNudgeChecked = true;

    try {
      // Laat eventuele andere dialogs eerst uitwerken voor we de nudge tonen.
      await Future.delayed(const Duration(milliseconds: 1200));
      if (!mounted) return;

      final hasVisiblePhoto = (memberProvider.photoUrl ?? '').isNotEmpty &&
          memberProvider.consentInternalPhoto;
      final emergency = await _sensitiveInfoService.getEmergency(
        FirebaseConfig.defaultClubId,
        userId,
      );
      if (!mounted) return;
      final needsEmergencyContact =
          AvatarNudgeService.needsEmergencyContact(emergency);
      final shouldShow = await AvatarNudgeService.shouldShow(
        userId: userId,
        hasVisiblePhoto: hasVisiblePhoto,
        needsEmergencyContact: needsEmergencyContact,
        serverSnoozedUntil: memberProvider.avatarNudgeSnoozedUntil,
      );
      if (!shouldShow || !mounted) return;

      _showAvatarNudgeDialog(
        userId,
        needsPhoto: !hasVisiblePhoto,
        needsEmergencyContact: needsEmergencyContact,
      );
    } catch (e) {
      debugPrint('Avatar nudge check failed: $e');
    }
  }

  void _showAvatarNudgeDialog(
    String userId, {
    required bool needsPhoto,
    required bool needsEmergencyContact,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ProfileCompletionNudgeDialog(
        needsPhoto: needsPhoto,
        needsEmergencyContact: needsEmergencyContact,
        onAddPhoto: () {
          Navigator.of(dialogContext).pop();
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const IdentiteScreen()),
          );
        },
        onAddEmergencyContact: () {
          Navigator.of(dialogContext).pop();
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const MesInformationsScreen()),
          );
        },
        onRemindLater: () async {
          await AvatarNudgeService.markShown(userId);
          if (!dialogContext.mounted) return;
          Navigator.of(dialogContext).pop();
        },
      ),
    );
  }

  Future<void> _handleLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text('Voulez-vous vous déconnecter ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.red),
            child: const Text('Déconnecter',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      final authProvider = context.read<AuthProvider>();
      final memberProvider = context.read<MemberProvider>();
      final unreadProvider = context.read<UnreadCountProvider>();

      await authProvider.logout();
      memberProvider.clear();
      await unreadProvider.clear();

      if (context.mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
        );
      }
    }
  }

  void _openBoutique() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const BoutiqueScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = context.watch<AuthProvider>();
    final memberProvider = context.watch<MemberProvider>();
    final unreadProvider = context.watch<UnreadCountProvider>();
    final userName = authProvider.displayName ?? 'Utilisateur';

    // Même heure que le fond océan : position du logo et clarté du ciel.
    final sky = OceanTimeColors.forHour(_oceanHour());
    final brightSky = 0.2126 * sky.skyBotR +
            0.7152 * sky.skyBotG +
            0.0722 * sky.skyBotB >
        0.30;

    if (authProvider.currentUser != null && memberProvider.isLoaded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _initFromMemberProvider();
      });
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: OceanBackground(
        params: _oceanParams,
        fixedHour: (_oceanParams != null && !_oceanParams!.useRealTime)
            ? _oceanParams!.fixedHour
            : null,
        clock: _oceanClock,
        child: Stack(children: [
        Positioned.fill(
          child: SeasonalOverlay(
            state: _season,
            clock: _oceanClock,
            // Relu à chaque image : le bonnet suit le logo sans à-coups.
            sky: () {
              final now = OceanTimeColors.forHour(_oceanHour());
              return (
                center: Offset(now.sunX, 1 - now.sunY),
                night: now.nightFactor,
                intensity: now.sunIntensity,
              );
            },
            topInset: MediaQuery.of(context).padding.top,
            // Allégé si le téléphone ne suit pas, ou si l'utilisateur a
            // demandé moins d'animations dans les réglages du téléphone.
            lite: _seasonQuality.lite ||
                MediaQuery.of(context).disableAnimations,
            onPaint: _seasonQuality.markPainted,
            waveAmp: _oceanParams?.waveAmp ?? 0.045,
            waveSpeed: _oceanParams?.waveSpeed ?? 0.7,
          ),
        ),
        SafeArea(
          child: Column(
            children: [
              // Top bar met logout
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.logout, color: Colors.white),
                      onPressed: () => _handleLogout(context),
                      tooltip: 'Déconnexion',
                    ),
                  ],
                ),
              ),

              // Logo is now rendered as sun/moon in the ocean shader layer
              const SizedBox(height: 170), // maintain spacing where logo was

              // Welcome text
              Text(
                _season.greeting ?? 'Bienvenue',
                style: _season.greeting == null
                    ? Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: Colors.white70,
                        )
                    // Message de fête : bleu nuit sur ciel clair, blanc chaud
                    // sur ciel sombre, pour rester lisible à toute heure.
                    : Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: brightSky
                              ? const Color(0xFF17345E)
                              : const Color(0xFFFFF1C9),
                          letterSpacing: 0.4,
                          fontWeight: FontWeight.w500,
                          shadows: brightSky
                              ? const [
                                  Shadow(blurRadius: 6, color: Colors.white),
                                  Shadow(blurRadius: 14, color: Colors.white70),
                                ]
                              : const [
                                  Shadow(blurRadius: 3, color: Colors.black54),
                                  Shadow(blurRadius: 12, color: Colors.black38),
                                ],
                        ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                userName,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                  shadows: [
                    const Shadow(
                        offset: Offset(0, 1),
                        blurRadius: 4,
                        color: Colors.black38),
                  ],
                ),
                textAlign: TextAlign.center,
              ),

              const Spacer(),

              // Navigation buttons — 5 tiles, 3+2 layout
              // (v2.2 2026-05-13: Piscine + Finances moved to Mon Profil → Mes accès)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    // Row 1 — Événements / Communication / Mon Carnet
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        SnowTopped(amount: _season.settled, child: ProfileTile.large(
                          title: 'Événements',
                          icon: Icons.event,
                          badgeCount: unreadProvider.eventMessages,
                          badgeUnavailable:
                              unreadProvider.usesCursorReadState &&
                                  unreadProvider.lastRefreshError != null &&
                                  !unreadProvider.hasReliableBadgeCount,
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const OperationsListScreen()),
                          ),
                        )),
                        SnowTopped(amount: _season.settled, child: ProfileTile.large(
                          title: 'Communication',
                          icon: Icons.campaign,
                          // Cursor v1's Communication badge includes session
                          // chat so it matches the app-icon total. Keep the
                          // historical formula untouched while the flag is off.
                          badgeCount: landingCommunicationBadgeCount(
                            cursorMode: unreadProvider.usesCursorReadState,
                            announcements: unreadProvider.announcements,
                            teamMessages: unreadProvider.teamMessages,
                            sessionMessages: unreadProvider.sessionMessages,
                          ),
                          badgeUnavailable:
                              unreadProvider.usesCursorReadState &&
                                  unreadProvider.lastRefreshError != null &&
                                  !unreadProvider.hasReliableBadgeCount,
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const CommunicationHubScreen()),
                          ),
                        )),
                        SnowTopped(amount: _season.settled, child: ProfileTile.large(
                          title: 'Parcours',
                          icon: Icons.route_outlined,
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const ParcoursHubScreen()),
                          ),
                        )),
                      ],
                    ),

                    const SizedBox(height: 20),

                    // Row 2 — Who is Who / Boutique / Mon Profil
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        SnowTopped(amount: _season.settled, child: ProfileTile.large(
                          title: 'Who is Who',
                          icon: Icons.people,
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const WhoIsWhoScreen()),
                          ),
                        )),
                        _BoutiqueLandingTile(
                          userId: authProvider.currentUser?.uid,
                          snow: _season.settled,
                          onTap: _openBoutique,
                        ),
                        SnowTopped(amount: _season.settled, child: ProfileTile.large(
                          title: 'Mon Profil',
                          icon: Icons.person,
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const ProfileScreen()),
                          ),
                        )),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 40),

              // Version footer
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  _versionString,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.white70,
                      ),
                ),
              ),
            ],
          ),
        ),
        ]),
      ),
    );
  }
}

class _BoutiqueLandingTile extends StatelessWidget {
  final String? userId;
  final double snow;
  final VoidCallback onTap;

  const _BoutiqueLandingTile({
    required this.userId,
    required this.snow,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (userId == null) return const SizedBox.shrink();

    return StreamBuilder<bool>(
      stream: BoutiqueAccessService().watchCanAccessBoutique(
        clubId: FirebaseConfig.defaultClubId,
        userId: userId!,
      ),
      builder: (context, snapshot) {
        if (snapshot.data != true) return const SizedBox.shrink();

        return SnowTopped(
          amount: snow,
          child: ProfileTile.large(
            title: 'Boutique',
            icon: Icons.shopping_bag_outlined,
            onTap: onTap,
          ),
        );
      },
    );
  }
}

// _GlossyButton has been promoted to lib/widgets/profile_tile.dart as
// ProfileTile.large — see Phase C (2026-05-13) refactor.
