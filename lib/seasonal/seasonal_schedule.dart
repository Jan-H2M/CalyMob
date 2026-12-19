/// Calendrier des fêtes de fin d'année pour l'écran d'accueil.
///
/// Tout est calculé à partir de la date du jour (jour + mois), sans année :
/// le même schéma revient donc chaque hiver, sans intervention. En dehors de
/// la fenêtre 1er décembre → 6 janvier, [SeasonalState.active] est faux et
/// l'écran d'accueil reste exactement comme d'habitude.
library;

enum SeasonalPhase {
  off,
  advent,
  christmasEve,
  christmas,
  betweenFeasts,
  newYearsEve,
  newYear,
  afterglow,
  epiphany,
}

class SeasonalState {
  final SeasonalPhase phase;

  /// Intensité de la neige, 0 (rien) à 1 (Noël).
  final double snow;

  /// Nombre d'ampoules allumées sur la guirlande (0 à 24). Pendant l'Avent,
  /// une ampoule de plus s'allume chaque jour, comme un calendrier.
  final int litBulbs;

  /// Guirlande dorée (Nouvel An) plutôt que multicolore (Noël).
  final bool goldLights;

  /// Bonnet de Noël sur le logo.
  final bool hat;

  /// Couronne des Rois sur le logo (Épiphanie).
  final bool crown;

  /// Feu d'artifice, 0 à 1.
  final double fireworks;

  /// Sapin d'algues sous l'eau, 0 (rien) à 1 (sapin complet avec son étoile
  /// de mer). Il pousse un peu chaque jour de l'Avent.
  final double tree;

  /// Les bulles deviennent des boules de Noël.
  final bool baubles;

  /// Étoile dans le ciel, 0 à 1 ; elle grandit jusqu'à Noël et revient pour
  /// les Rois.
  final double star;

  /// Le traîneau passe devant le logo (nuit de Noël).
  final bool sleigh;

  /// Neige posée sur la guirlande et les boutons, 0 à 1.
  final double settled;

  /// Saint-Nicolas : mitre et crosse sur le logo, bateau à vapeur,
  /// mandarines parmi les flocons.
  final bool saintNicolas;

  /// Remplace « Bienvenue » ; null = texte habituel.
  final String? greeting;

  const SeasonalState({
    required this.phase,
    this.snow = 0,
    this.litBulbs = 0,
    this.goldLights = false,
    this.hat = false,
    this.crown = false,
    this.fireworks = 0,
    this.tree = 0,
    this.baubles = false,
    this.star = 0,
    this.sleigh = false,
    this.settled = 0,
    this.saintNicolas = false,
    this.greeting,
  });

  static const off = SeasonalState(phase: SeasonalPhase.off);

  bool get active => phase != SeasonalPhase.off;

  // Égalité par valeur : l'écran d'accueil ne se reconstruit que lorsque
  // l'état change réellement.
  List<Object?> get _values => [
        phase,
        snow,
        litBulbs,
        goldLights,
        hat,
        crown,
        fireworks,
        tree,
        baubles,
        star,
        sleigh,
        settled,
        saintNicolas,
        greeting,
      ];

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SeasonalState) return false;
    final a = _values, b = other._values;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_values);

  /// Glace sur la ligne d'eau : apparaît quand il neige beaucoup.
  double get ice => ((snow - 0.45) / 0.55).clamp(0.0, 1.0);
}

class SeasonalSchedule {
  static const bulbCount = 24;

  /// État des fêtes pour un instant donné (heure locale).
  static SeasonalState at(DateTime now) {
    final m = now.month;
    final d = now.day;
    final hour = now.hour + now.minute / 60.0;

    if (m == 12) {
      if (d <= 23) {
        // Avent : la neige monte doucement, une ampoule par jour, le sapin
        // d'algues pousse. Saint-Nicolas passe dans la nuit du 5 au 6.
        final t = (d - 1) / 22.0;
        final eve = d == 5 && hour >= 17;
        String? greeting;
        if (d == 6) {
          greeting = 'Bonne Saint-Nicolas';
        } else if (eve) {
          greeting = 'Saint-Nicolas passe cette nuit';
        } else if (d >= 15) {
          greeting = 'Noël dans ${25 - d} jours';
        }
        return SeasonalState(
          phase: SeasonalPhase.advent,
          snow: 0.10 + 0.50 * t,
          litBulbs: d,
          hat: d >= 15,
          tree: d / 24.0,
          baubles: d >= 15,
          star: d >= 15 ? 0.2 + 0.8 * (d - 15) / 10.0 : 0,
          settled: ((d - 8) / 15.0).clamp(0.0, 1.0),
          saintNicolas: d == 6 || eve,
          greeting: greeting,
        );
      }
      if (d == 24) {
        return SeasonalState(
          phase: SeasonalPhase.christmasEve,
          snow: 0.85,
          litBulbs: bulbCount,
          hat: true,
          tree: 1,
          baubles: true,
          star: 0.92,
          sleigh: hour >= 17,
          settled: 1,
          greeting: 'Joyeux réveillon',
        );
      }
      if (d == 25) {
        return SeasonalState(
          phase: SeasonalPhase.christmas,
          snow: 1,
          litBulbs: bulbCount,
          hat: true,
          tree: 1,
          baubles: true,
          star: 1,
          sleigh: hour < 6,
          settled: 1,
          greeting: 'Joyeux Noël',
        );
      }
      if (d <= 30) {
        // 26 → 30 : la neige retombe un peu chaque jour.
        return SeasonalState(
          phase: SeasonalPhase.betweenFeasts,
          snow: 0.70 - 0.05 * (d - 26),
          litBulbs: bulbCount,
          hat: true,
          tree: 1,
          baubles: true,
          star: 0.8 - 0.08 * (d - 26),
          settled: 1,
          greeting: 'Bonnes fêtes',
        );
      }
      // 31 décembre : le feu d'artifice monte à partir de 18 h.
      final ramp = ((hour - 18) / 5).clamp(0.0, 1.0);
      return SeasonalState(
        phase: SeasonalPhase.newYearsEve,
        snow: 0.45,
        litBulbs: bulbCount,
        goldLights: true,
        fireworks: 0.25 + 0.75 * ramp,
        tree: 1,
        baubles: true,
        star: 0.4,
        settled: 0.8,
        greeting: 'Bon réveillon',
      );
    }

    if (m == 1) {
      if (d == 1) {
        return SeasonalState(
          phase: SeasonalPhase.newYear,
          snow: 0.35,
          litBulbs: bulbCount,
          goldLights: true,
          fireworks: 1,
          tree: 1,
          baubles: true,
          star: 0.35,
          settled: 0.65,
          greeting: 'Bonne année ${now.year}',
        );
      }
      if (d <= 5) {
        // 2 → 5 janvier : tout s'éteint et fond progressivement.
        final t = (d - 2) / 3.0;
        return SeasonalState(
          phase: SeasonalPhase.afterglow,
          snow: 0.28 - 0.18 * t,
          litBulbs:
              (bulbCount * (1 - 0.22 * (d - 1))).round().clamp(0, bulbCount),
          goldLights: true,
          tree: 0.8 - 0.2 * (d - 2),
          star: 0.3,
          settled: 0.5 - 0.13 * (d - 2),
          greeting: 'Meilleurs vœux ${now.year}',
        );
      }
      if (d == 6) {
        return const SeasonalState(
          phase: SeasonalPhase.epiphany,
          snow: 0.08,
          crown: true,
          star: 1,
          greeting: 'Bonne fête des Rois',
        );
      }
    }

    return SeasonalState.off;
  }
}
