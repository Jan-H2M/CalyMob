// Maquette « fêtes de fin d'année » pour l'écran d'accueil de CalyMob.
//
// Cible web uniquement, sans Firebase ni connexion : elle affiche le vrai fond
// océan et les vraies tuiles, avec la couche de fêtes par-dessus, et un
// curseur de date pour parcourir tout le calendrier.
//
//   flutter run -d chrome -t tool/seasonal_mockup/main.dart
import 'dart:async';

import 'package:calymob/config/app_colors.dart';
import 'package:calymob/seasonal/seasonal_overlay.dart';
import 'package:calymob/seasonal/seasonal_schedule.dart';
import 'package:calymob/widgets/ocean/ocean_config.dart';
import 'package:calymob/widgets/ocean_background.dart';
import 'package:calymob/widgets/profile_tile.dart';
import 'package:flutter/material.dart';

void main() => runApp(const SeasonalMockupApp());

class SeasonalMockupApp extends StatelessWidget {
  const SeasonalMockupApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'CalyMob — maquette fêtes',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorSchemeSeed: AppColors.middenblauw,
          useMaterial3: true,
        ),
        home: const _MockupPage(),
      );
}

const _months = [
  'janvier',
  'février',
  'mars',
  'avril',
  'mai',
  'juin',
  'juillet',
  'août',
  'septembre',
  'octobre',
  'novembre',
  'décembre',
];
const _weekdays = ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'];

String _formatDate(DateTime d) =>
    '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]} ${d.year}';

const _phaseLabels = {
  SeasonalPhase.off: 'Hors saison',
  SeasonalPhase.advent: 'Avent',
  SeasonalPhase.christmasEve: 'Réveillon de Noël',
  SeasonalPhase.christmas: 'Noël',
  SeasonalPhase.betweenFeasts: 'Entre les fêtes',
  SeasonalPhase.newYearsEve: 'Saint-Sylvestre',
  SeasonalPhase.newYear: 'Nouvel An',
  SeasonalPhase.afterglow: 'Début janvier',
  SeasonalPhase.epiphany: 'Épiphanie',
};

class _MockupPage extends StatefulWidget {
  const _MockupPage();

  @override
  State<_MockupPage> createState() => _MockupPageState();
}

class _MockupPageState extends State<_MockupPage> {
  // Du 28 novembre au 9 janvier : on voit aussi l'avant et l'après.
  static const _dayCount = 43;
  int _startYear =
      DateTime.now().month == 1 ? DateTime.now().year - 1 : DateTime.now().year;
  late int _dayIndex;
  double _hour = 17;
  double _timeOffset = 0;
  bool _lite = false;
  final ValueNotifier<double> _oceanClock = ValueNotifier(0);
  Timer? _player;

  DateTime get _start => DateTime(_startYear, 11, 28);

  DateTime get _now {
    final day = _start.add(Duration(days: _dayIndex));
    return DateTime(day.year, day.month, day.day, _hour.floor(),
        ((_hour % 1) * 60).round());
  }

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    final diff =
        DateTime(today.year, today.month, today.day).difference(_start).inDays;
    _dayIndex = diff.clamp(0, _dayCount - 1);
    // ?d=27&h=21 ouvre directement un jour (index depuis le 28 nov.) et une heure.
    final query = Uri.base.queryParameters;
    final d = int.tryParse(query['d'] ?? '');
    final h = double.tryParse(query['h'] ?? '');
    if (d != null) _dayIndex = d.clamp(0, _dayCount - 1);
    if (h != null) _hour = h.clamp(0.0, 23.5);
    // ?t=6 décale l'horloge des animations (pour ouvrir sur un moment précis).
    _timeOffset = double.tryParse(query['t'] ?? '') ?? 0;
    // ?lite=1 montre la version allégée (téléphones lents).
    _lite = query['lite'] == '1';
  }

  @override
  void dispose() {
    _player?.cancel();
    _oceanClock.dispose();
    super.dispose();
  }

  void _togglePlay() {
    if (_player != null) {
      _player!.cancel();
      setState(() => _player = null);
      return;
    }
    setState(() {
      if (_dayIndex >= _dayCount - 1) _dayIndex = 0;
      _player = Timer.periodic(const Duration(milliseconds: 1400), (timer) {
        if (_dayIndex >= _dayCount - 1) {
          timer.cancel();
          setState(() => _player = null);
        } else {
          setState(() => _dayIndex++);
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = _now;
    final state = SeasonalSchedule.at(now);
    return Scaffold(
      backgroundColor: const Color(0xFF0E1726),
      body: LayoutBuilder(builder: (context, constraints) {
        final phoneHeight = (constraints.maxHeight - 48).clamp(480.0, 844.0);
        final phoneWidth = phoneHeight * 390 / 844;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Center(
                child: Container(
                  width: phoneWidth,
                  height: phoneHeight,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(38),
                    border: Border.all(color: Colors.black, width: 8),
                    boxShadow: const [
                      BoxShadow(color: Colors.black54, blurRadius: 40),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(30),
                    child: _PhoneScreen(
                      state: state,
                      hour: _hour,
                      timeOffset: _timeOffset,
                      lite: _lite,
                      clock: _oceanClock,
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 430,
              child: _ControlPanel(
                now: now,
                state: state,
                start: _start,
                dayCount: _dayCount,
                dayIndex: _dayIndex,
                hour: _hour,
                playing: _player != null,
                startYear: _startYear,
                onDay: (value) => setState(() => _dayIndex = value),
                onHour: (value) => setState(() => _hour = value),
                onPlay: _togglePlay,
                onYear: (value) => setState(() => _startYear = value),
              ),
            ),
          ],
        );
      }),
    );
  }
}

/// Reprend la mise en page de LandingScreen, sans fournisseurs ni navigation.
class _PhoneScreen extends StatelessWidget {
  final SeasonalState state;
  final double hour;
  final double timeOffset;
  final bool lite;
  final ValueNotifier<double> clock;

  const _PhoneScreen({
    required this.state,
    required this.hour,
    required this.clock,
    this.timeOffset = 0,
    this.lite = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = OceanTimeColors.forHour(hour);
    final textTheme = Theme.of(context).textTheme;
    // Ciel clair : texte bleu nuit avec un halo blanc ; ciel sombre : blanc
    // chaud avec une ombre. Le message reste lisible à toute heure.
    final skyLuminance = 0.2126 * colors.skyBotR +
        0.7152 * colors.skyBotG +
        0.0722 * colors.skyBotB;
    final brightSky = skyLuminance > 0.30;
    return ColoredBox(
      color: Colors.black,
      child: OceanBackground(
        params: OceanParams(),
        fixedHour: hour,
        clock: clock,
        child: Stack(
          children: [
            Positioned.fill(
              child: SeasonalOverlay(
                state: state,
                logoCenter: Offset(colors.sunX, 1 - colors.sunY),
                night: colors.nightFactor,
                timeOffset: timeOffset,
                lite: lite,
                clock: clock,
              ),
            ),
            Column(
              children: [
                const SizedBox(height: 12),
                const Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: EdgeInsets.only(right: 16),
                    child: Icon(Icons.logout, color: Colors.white),
                  ),
                ),
                const SizedBox(height: 182),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 400),
                  child: Text(
                    state.greeting ?? 'Bienvenue',
                    key: ValueKey(state.greeting),
                    style: state.greeting == null
                        ? textTheme.bodyLarge?.copyWith(color: Colors.white70)
                        : textTheme.titleMedium?.copyWith(
                            color: brightSky
                                ? const Color(0xFF17345E)
                                : const Color(0xFFFFF1C9),
                            letterSpacing: 0.4,
                            fontWeight: FontWeight.w500,
                            shadows: brightSky
                                ? const [
                                    Shadow(blurRadius: 6, color: Colors.white),
                                    Shadow(
                                        blurRadius: 14, color: Colors.white70),
                                  ]
                                : const [
                                    Shadow(
                                        blurRadius: 3, color: Colors.black54),
                                    Shadow(
                                        blurRadius: 12, color: Colors.black38),
                                  ],
                          ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Sébastien',
                  style: textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                    shadows: const [
                      Shadow(
                          offset: Offset(0, 1),
                          blurRadius: 4,
                          color: Colors.black38),
                    ],
                  ),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          SnowTopped(
                              amount: state.settled,
                              child: ProfileTile.large(
                                  title: 'Événements',
                                  icon: Icons.event,
                                  badgeCount: 2,
                                  onTap: () {})),
                          SnowTopped(
                              amount: state.settled,
                              child: ProfileTile.large(
                                  title: 'Communication',
                                  icon: Icons.campaign,
                                  onTap: () {})),
                          SnowTopped(
                              amount: state.settled,
                              child: ProfileTile.large(
                                  title: 'Parcours',
                                  icon: Icons.route_outlined,
                                  onTap: () {})),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          SnowTopped(
                              amount: state.settled,
                              child: ProfileTile.large(
                                  title: 'Who is Who',
                                  icon: Icons.people,
                                  onTap: () {})),
                          SnowTopped(
                              amount: state.settled,
                              child: ProfileTile.large(
                                  title: 'Boutique',
                                  icon: Icons.storefront,
                                  onTap: () {})),
                          SnowTopped(
                              amount: state.settled,
                              child: ProfileTile.large(
                                  title: 'Mon Profil',
                                  icon: Icons.person,
                                  onTap: () {})),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 36),
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text('Maquette',
                      style:
                          textTheme.bodySmall?.copyWith(color: Colors.white70)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ControlPanel extends StatelessWidget {
  final DateTime now;
  final SeasonalState state;
  final DateTime start;
  final int dayCount;
  final int dayIndex;
  final double hour;
  final bool playing;
  final int startYear;
  final ValueChanged<int> onDay;
  final ValueChanged<double> onHour;
  final VoidCallback onPlay;
  final ValueChanged<int> onYear;

  const _ControlPanel({
    required this.now,
    required this.state,
    required this.start,
    required this.dayCount,
    required this.dayIndex,
    required this.hour,
    required this.playing,
    required this.startYear,
    required this.onDay,
    required this.onHour,
    required this.onPlay,
    required this.onYear,
  });

  String _effects(SeasonalState s) {
    if (!s.active) return 'écran habituel';
    final parts = <String>[
      'neige ${(s.snow * 100).round()} %',
      if (s.litBulbs > 0)
        '${s.litBulbs}/24 ampoules${s.goldLights ? ' dorées' : ''}',
      if (s.tree > 0) 'sapin ${(s.tree * 100).round()} %',
      if (s.baubles) 'boules',
      if (s.star > 0) 'étoile ${(s.star * 100).round()} %',
      if (s.ice > 0) 'glace',
      if (s.settled > 0) 'neige posée',
      if (s.hat) 'bonnet',
      if (s.saintNicolas) 'Saint-Nicolas (mitre, bateau, mandarines)',
      if (s.sleigh) 'traîneau',
      if (s.crown) 'couronne',
      if (s.fireworks > 0) 'feu d’artifice',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Calendrier des fêtes',
                    style: theme.textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(
                  'Tout dépend uniquement de la date. Le même schéma revient chaque année.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Text(_formatDate(now),
                          style: theme.textTheme.titleMedium),
                    ),
                    SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: [
                        for (final year in [2026, 2027, 2028])
                          ButtonSegment(
                              value: year,
                              label: Text('$year–${(year + 1) % 100}')),
                      ],
                      selected: {startYear},
                      onSelectionChanged: (value) => onYear(value.first),
                    ),
                  ],
                ),
                Row(
                  children: [
                    IconButton.filled(
                      onPressed: onPlay,
                      icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                      tooltip: 'Parcourir les jours',
                    ),
                    Expanded(
                      child: Slider(
                        value: dayIndex.toDouble(),
                        max: (dayCount - 1).toDouble(),
                        divisions: dayCount - 1,
                        onChanged: (value) => onDay(value.round()),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    SizedBox(
                      width: 48,
                      child: Text('${hour.floor()} h',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium),
                    ),
                    Expanded(
                      child: Slider(
                        value: hour,
                        max: 23.5,
                        divisions: 47,
                        onChanged: onHour,
                      ),
                    ),
                  ],
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.lichtblauw.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_phaseLabels[state.phase]!,
                          style: theme.textTheme.titleSmall?.copyWith(
                              color: AppColors.donkerblauw,
                              fontWeight: FontWeight.bold)),
                      const SizedBox(height: 2),
                      Text(_effects(state)),
                      if (state.greeting != null)
                        Text('Message : « ${state.greeting} »'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: dayCount,
              itemBuilder: (context, index) {
                final day = start.add(Duration(days: index));
                final s = SeasonalSchedule.at(
                    DateTime(day.year, day.month, day.day, 20));
                final selected = index == dayIndex;
                return InkWell(
                  onTap: () => onDay(index),
                  child: Container(
                    color: selected
                        ? AppColors.middenblauw.withValues(alpha: 0.12)
                        : null,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 86,
                          child: Text(
                            '${_weekdays[day.weekday - 1]} ${day.day} ${_months[day.month - 1].substring(0, 3)}.',
                            style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: selected
                                    ? FontWeight.bold
                                    : FontWeight.normal),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            s.active
                                ? '${s.greeting == null ? '' : '« ${s.greeting} » — '}${_effects(s)}'
                                : 'écran habituel',
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: s.active ? null : Colors.grey),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
