import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Décide si la couche de fêtes tourne en version complète ou allégée.
///
/// Plutôt que de deviner l'âge du téléphone, on mesure : pendant que la
/// couche est à l'écran, on regarde le temps réel de chaque image. Si le
/// téléphone ne suit pas, on passe en version allégée (moins de flocons, pas
/// de halos, pas de boules ni de glaçons, feu d'artifice réduit) et on s'en
/// souvient pour les prochaines ouvertures.
class SeasonalQuality extends ChangeNotifier {
  static const _prefsKey = 'seasonal_lite_until_ms';

  /// Images ignorées au démarrage (compilation des shaders, premiers accès).
  static const warmUpFrames = 90;

  /// Taille d'une fenêtre de mesure.
  static const windowFrames = 180;

  /// Une image est « lente » au-delà de 24 ms (moins de ~40 images/s).
  static const slowFrameMicros = 24000;

  /// Durée pendant laquelle on reste en version allégée avant de remesurer.
  static const rememberFor = Duration(days: 45);

  bool _lite = false;
  bool _measuring = false;
  bool _painted = false;
  int _skipped = 0;
  int _goodWindows = 0;
  final List<int> _window = [];

  bool get lite => _lite;

  /// Vrai si la fenêtre montre un téléphone qui ne suit pas : plus de 30 %
  /// d'images lentes, ou une moyenne au-delà de 20 ms.
  @visibleForTesting
  static bool tooSlow(List<int> frameMicros) {
    if (frameMicros.isEmpty) return false;
    final slow = frameMicros.where((t) => t > slowFrameMicros).length;
    final average = frameMicros.reduce((a, b) => a + b) / frameMicros.length;
    return slow > frameMicros.length * 0.30 || average > 20000;
  }

  /// Relit le choix mémorisé (version allégée encore valable ?).
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final until = prefs.getInt(_prefsKey);
      if (until != null && until > DateTime.now().millisecondsSinceEpoch) {
        _setLite(true);
      }
    } catch (_) {
      // Sans préférences lisibles, on mesure simplement à nouveau.
    }
  }

  /// Commence à mesurer (sans effet si on est déjà en version allégée).
  void startMeasuring() {
    if (_measuring || _lite) return;
    _measuring = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void stopMeasuring() {
    if (!_measuring) return;
    _measuring = false;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }

  /// Appelé par la couche de fêtes à chaque image qu'elle dessine : seules
  /// ces images comptent (pas celles des autres écrans).
  void markPainted() => _painted = true;

  void _onTimings(List<FrameTiming> timings) {
    if (!_painted) return;
    _painted = false;
    for (final timing in timings) {
      if (_skipped < warmUpFrames) {
        _skipped++;
        continue;
      }
      _window.add(timing.totalSpan.inMicroseconds);
    }
    if (_window.length < windowFrames) return;
    final slow = tooSlow(_window);
    _window.clear();
    if (slow) {
      _setLite(true);
      stopMeasuring();
      _remember();
    } else if (++_goodWindows >= 3) {
      // Trois fenêtres fluides : ce téléphone suit, inutile de continuer.
      stopMeasuring();
    }
  }

  void _setLite(bool value) {
    if (_lite == value) return;
    _lite = value;
    notifyListeners();
  }

  Future<void> _remember() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        _prefsKey,
        DateTime.now().add(rememberFor).millisecondsSinceEpoch,
      );
    } catch (_) {
      // Pas grave : on remesurera à la prochaine ouverture.
    }
  }

  @override
  void dispose() {
    stopMeasuring();
    super.dispose();
  }
}
