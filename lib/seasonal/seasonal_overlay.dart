import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'seasonal_schedule.dart';

/// Ce que l'océan affiche à cet instant : centre du logo (fractions de
/// l'écran), facteur nuit et intensité du logo.
typedef SeasonalSky = ({Offset center, double night, double intensity});

/// Couche de fêtes dessinée par-dessus l'océan : neige, guirlande, étoile,
/// traîneau, glace, sapin d'algues, boules, feu d'artifice, Saint-Nicolas,
/// bonnet / mitre / couronne sur le logo. Tout est tracé par calcul (aucune
/// image), comme le reste de l'écran d'accueil. Ne capte aucun toucher.
class SeasonalOverlay extends StatefulWidget {
  final SeasonalState state;

  /// Centre du logo soleil/lune, en fraction de l'écran (x depuis la gauche,
  /// y depuis le haut). Null = rien sur le logo.
  final Offset? logoCenter;

  /// Largeur affichée du logo, en pixels logiques.
  final double logoSize;

  /// 0 = plein jour, 1 = nuit. L'étoile brille surtout la nuit.
  final double night;

  /// Ciel en direct : relu à chaque image, pour que ce que porte le logo le
  /// suive exactement (position, nuit, intensité). Prioritaire sur
  /// [logoCenter] et [night].
  final SeasonalSky Function()? sky;

  /// Mêmes valeurs que le shader de l'océan, pour suivre la vague.
  final double waveAmp;
  final double waveSpeed;

  /// Hauteur de la barre d'état / encoche : la guirlande passe juste dessous.
  final double topInset;

  /// Version allégée pour les téléphones qui ne suivent pas : moins de
  /// flocons, pas de halos, pas de boules ni de glaçons, feu d'artifice réduit.
  final bool lite;

  /// Appelé à chaque image dessinée (mesure de fluidité).
  final VoidCallback? onPaint;

  /// Horloge de l'océan (voir OceanBackground.clock). Quand elle est fournie,
  /// la glace, le bateau et la neige suivent exactement la même vague que le
  /// shader ; sinon la couche utilise sa propre horloge.
  final ValueListenable<double>? clock;

  /// Décalage des animations autres que la vague, en secondes (maquette).
  final double timeOffset;

  const SeasonalOverlay({
    super.key,
    required this.state,
    this.logoCenter,
    this.logoSize = 120,
    this.night = 0,
    this.sky,
    this.waveAmp = 0.045,
    this.waveSpeed = 0.7,
    this.topInset = 0,
    this.lite = false,
    this.onPaint,
    this.clock,
    this.timeOffset = 0,
  });

  @override
  State<SeasonalOverlay> createState() => _SeasonalOverlayState();
}

class _SeasonalOverlayState extends State<SeasonalOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _time = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      _time.value = elapsed.inMicroseconds / 1e6;
    });
    if (_needsTicker) _ticker.start();
  }

  bool get _needsTicker => widget.state.active && widget.clock == null;

  @override
  void didUpdateWidget(SeasonalOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Hors saison, le ticker est arrêté : aucun coût le reste de l'année.
    if (_needsTicker && !_ticker.isActive) _ticker.start();
    if (!_needsTicker && _ticker.isActive) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.active) return const SizedBox.shrink();
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _SeasonalPainter(
            time: widget.clock ?? _time,
            offset: widget.timeOffset,
            topInset: widget.topInset,
            lite: widget.lite,
            onPaint: widget.onPaint,
            state: widget.state,
            logoCenter: widget.logoCenter,
            logoSize: widget.logoSize,
            night: widget.night,
            sky: widget.sky,
            waveAmp: widget.waveAmp,
            waveSpeed: widget.waveSpeed,
          ),
        ),
      ),
    );
  }
}

/// Neige posée sur le haut d'un bouton rond. [amount] de 0 à 1.
class SnowCap extends StatelessWidget {
  final double amount;
  final double diameter;

  const SnowCap({super.key, required this.amount, this.diameter = 90});

  @override
  Widget build(BuildContext context) {
    if (amount <= 0) return const SizedBox.shrink();
    return IgnorePointer(
      child: CustomPaint(
        size: Size(diameter, diameter),
        painter: _SnowCapPainter(amount),
      ),
    );
  }
}

/// Pose la neige sur le bouton rond d'une tuile de l'écran d'accueil.
class SnowTopped extends StatelessWidget {
  final double amount;
  final Widget child;

  const SnowTopped({super.key, required this.amount, required this.child});

  @override
  Widget build(BuildContext context) {
    if (amount <= 0) return child;
    return Stack(
      alignment: Alignment.topCenter,
      clipBehavior: Clip.none,
      children: [child, SnowCap(amount: amount)],
    );
  }
}

class _SnowCapPainter extends CustomPainter {
  final double amount;

  _SnowCapPainter(this.amount);

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final c = Offset(r, r);
    // L'arc s'arrête avant la pastille de notifications (en haut à droite).
    const from = pi + 0.80, to = 2 * pi - 0.80;
    const steps = 48;
    final thickness = 1.5 + 5.5 * amount;
    Offset at(double a, double radius) =>
        c + Offset(cos(a) * radius, sin(a) * radius);
    final path = Path();
    for (var i = 0; i <= steps; i++) {
      final k = i / steps;
      final a = from + (to - from) * k;
      // Profil doux : nul aux bords, plein au sommet, avec de légères bosses.
      final bump = pow(sin(pi * k), 0.7).toDouble();
      final rr = r + thickness * bump * (0.9 + 0.1 * sin(k * 17));
      final p = at(a, rr);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    for (var i = steps; i >= 0; i--) {
      final k = i / steps;
      final a = from + (to - from) * k;
      final bump = pow(sin(pi * k), 0.7).toDouble();
      final drip = (1.2 + 1.6 * sin(k * 23 + 1)) * bump * amount;
      final p = at(a, r - 0.5 - drip);
      path.lineTo(p.dx, p.dy);
    }
    path.close();
    // Ombre portée très légère sur le bouton.
    canvas.drawPath(
      path.shift(const Offset(0, 1.5)),
      Paint()..color = const Color(0xFF0A2A4A).withValues(alpha: 0.14),
    );
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white, Color(0xFFDCEBF7)],
        ).createShader(Rect.fromLTWH(0, -thickness, size.width, r * 0.6)),
    );
  }

  @override
  bool shouldRepaint(_SnowCapPainter old) => old.amount != amount;
}

/// Pseudo-aléatoire déterministe : même indice → même valeur, sans état.
double _hash(int i, int salt) {
  final x = sin(i * 127.1 + salt * 311.7) * 43758.5453;
  return x - x.floorToDouble();
}

double _cosh(double x) => (exp(x) + exp(-x)) / 2;

class _SeasonalPainter extends CustomPainter {
  /// Temps de l'océan : c'est lui qui positionne la vague.
  final ValueListenable<double> time;

  /// Décalage appliqué aux autres animations uniquement.
  final double offset;
  final double topInset;
  final bool lite;
  final VoidCallback? onPaint;
  final SeasonalState state;
  final Offset? logoCenter;
  final double logoSize;
  final double night;
  final SeasonalSky Function()? sky;
  final double waveAmp;
  final double waveSpeed;

  _SeasonalPainter({
    required this.time,
    required this.offset,
    required this.topInset,
    required this.lite,
    required this.onPaint,
    required this.state,
    required this.logoCenter,
    required this.logoSize,
    required this.night,
    required this.sky,
    required this.waveAmp,
    required this.waveSpeed,
  }) : super(repaint: time);

  static const _bulbColors = [
    Color(0xFFE53935),
    Color(0xFFFFC107),
    Color(0xFF43A047),
    Color(0xFF29B6F6),
  ];
  static const _silhouette = Color(0xFF0E1D36);

  /// Hauteur de la vague à l'abscisse [x] — même formule que shaders/ocean.frag.
  double _waveY(double x, double t, Size size) {
    final xf = x / size.width * 2 * pi;
    // Toujours l'horloge de l'océan, jamais le temps décalé.
    final tt = time.value * waveSpeed;
    final v =
        0.6 * sin(xf * 0.8 + tt * 0.3) + 0.2 * sin(xf * 1.5 + tt * 0.5 + 1.2);
    return size.height * (1 - (0.56 + v * waveAmp));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    onPaint?.call();
    final t = time.value + offset;
    final live = sky?.call();
    final center = live?.center ?? logoCenter;
    _night = live?.night ?? night;
    final intensity = live?.intensity ?? 1.0;
    final logo = center == null
        ? null
        : Offset(center.dx * size.width, center.dy * size.height);

    if (state.star > 0) _paintStar(canvas, size, t, logo);
    if (state.fireworks > 0) _paintFireworks(canvas, size, t);
    if (state.sleigh) _paintSleigh(canvas, size, t, logo);
    if (state.tree > 0) _paintTree(canvas, size, t);
    if (state.baubles) _paintBaubles(canvas, size, t);
    if (state.saintNicolas) _paintSteamboat(canvas, size, t);
    if (state.ice > 0) _paintIce(canvas, size, t);
    if (state.snow > 0) _paintSnow(canvas, size, t);
    if (state.litBulbs > 0 || state.phase == SeasonalPhase.advent) {
      _paintGarland(canvas, size, t);
    }
    if (logo != null && (state.hat || state.crown || state.saintNicolas)) {
      // Près du bord droit, l'accessoire penche vers la gauche pour rester
      // dans l'écran.
      final mirror = center!.dx > 0.62;
      // Ce que porte le logo le suit : il pâlit avec lui au crépuscule, et la
      // nuit il s'assombrit et bleuit comme la lune.
      final tint = (0.44 * _night).clamp(0.0, 1.0);
      final alpha = (0.45 + 0.55 * intensity).clamp(0.45, 1.0);
      // En plein jour il n'y a rien à atténuer : pas de calque.
      final layered = !lite && (alpha < 0.99 || tint > 0.01);
      if (layered) {
        canvas.saveLayer(
          Rect.fromCircle(center: logo, radius: logoSize * 1.3),
          Paint()
            ..color = Colors.white.withValues(alpha: alpha)
            ..colorFilter = ColorFilter.mode(
              const Color(0xFF0B1A38).withValues(alpha: tint),
              BlendMode.srcATop,
            ),
        );
      }
      if (state.saintNicolas) {
        _paintMitre(canvas, logo, mirror);
      } else if (state.hat) {
        _paintHat(canvas, logo, mirror);
      }
      if (state.crown) _paintCrown(canvas, logo, t);
      if (layered) canvas.restore();
    }
  }

  /// Facteur nuit de l'image en cours (voir [paint]).
  double _night = 0;

  // --------------------------------------------------------------- étoile
  void _paintStar(Canvas canvas, Size size, double t, Offset? logo) {
    final visible = state.star * (0.22 + 0.78 * _night);
    // Du côté opposé au logo, pour ne pas le recouvrir.
    final left = logo == null || logo.dx > size.width * 0.5;
    final c = Offset(size.width * (left ? 0.20 : 0.80), size.height * 0.19);
    final twinkle = 0.92 + 0.08 * sin(t * 1.7) + 0.03 * sin(t * 4.1);
    final radius = (7 + 11 * state.star) * twinkle;
    // Halo en deux couches, très doux (pas en version allégée).
    if (!lite) {
      canvas.drawCircle(
        c,
        radius * 2.6,
        Paint()
          ..color = const Color(0xFFFFF3C4).withValues(alpha: 0.10 * visible)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 1.6),
      );
      canvas.drawCircle(
        c,
        radius * 0.9,
        Paint()
          ..color = const Color(0xFFFFFBEA).withValues(alpha: 0.35 * visible)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.5),
      );
    }
    // Rayons fins qui s'estompent : un trait dégradé par branche.
    void ray(double angle, double length, double width) {
      final end = c + Offset(cos(angle) * length, sin(angle) * length);
      canvas.drawLine(
        c,
        end,
        Paint()
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..shader = ui.Gradient.linear(c, end, [
            const Color(0xFFFFFDF2).withValues(alpha: visible),
            const Color(0xFFFFFDF2).withValues(alpha: 0),
          ]),
      );
    }

    ray(-pi / 2, radius * 1.5, 1.4);
    ray(pi / 2, radius * 2.6, 1.4);
    ray(0, radius * 1.1, 1.2);
    ray(pi, radius * 1.1, 1.2);
    for (final a in [pi / 4, 3 * pi / 4, -pi / 4, -3 * pi / 4]) {
      ray(a, radius * 0.55, 0.8);
    }
    canvas.drawCircle(
        c, 1.6, Paint()..color = Colors.white.withValues(alpha: visible));
  }

  // ------------------------------------------------------------- traîneau
  void _paintSleigh(Canvas canvas, Size size, double t, Offset? logo) {
    const period = 16.0, flight = 10.0;
    final age = t % period;
    if (age > flight) return;
    final u = age / flight;
    final baseY = (logo?.dy ?? size.height * 0.22) + 4;
    Offset path(double k) => Offset(
          -160 + (size.width + 320) * k,
          baseY + 22 - 58 * sin(pi * k),
        );
    final pos = path(u);
    final ahead = path(u + 0.01);
    final heading = atan2(ahead.dy - pos.dy, ahead.dx - pos.dx);
    // Poussière d'étoiles dans le sillage.
    for (var i = 0; i < (lite ? 0 : 26); i++) {
      final back = 0.012 + i * 0.011;
      if (u - back < 0) break;
      final p = path(u - back) +
          Offset((_hash(i, 41) - 0.5) * 10,
              6 + (_hash(i, 42) - 0.5) * 12 + i * 0.5);
      final glint = 0.5 + 0.5 * sin(t * 6 + i * 1.7);
      canvas.drawCircle(
        p,
        0.5 + 0.9 * _hash(i, 43),
        Paint()
          ..color = const Color(0xFFFFF4CF)
              .withValues(alpha: (1 - i / 26) * 0.75 * glint),
      );
    }
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    canvas.rotate(heading);
    canvas.scale(0.56);
    final fill = Paint()..color = _silhouette.withValues(alpha: 0.94);
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = const Color(0xFFBFD4F2).withValues(alpha: 0.42);
    final line = Paint()
      ..color = _silhouette.withValues(alpha: 0.94)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // Traîneau : caisse galbée et patin recourbé.
    final body = Path()
      ..moveTo(-118, -10)
      ..quadraticBezierTo(-126, -26, -112, -30)
      ..quadraticBezierTo(-104, -14, -86, -12)
      ..lineTo(-66, -12)
      ..quadraticBezierTo(-56, -12, -54, -22)
      ..quadraticBezierTo(-46, -8, -52, 6)
      ..quadraticBezierTo(-56, 14, -68, 14)
      ..lineTo(-104, 14)
      ..quadraticBezierTo(-116, 12, -118, -10)
      ..close();
    canvas.drawPath(body, fill);
    canvas.drawPath(body, rim);
    canvas.drawPath(
      Path()
        ..moveTo(-122, 22)
        ..lineTo(-60, 22)
        ..quadraticBezierTo(-42, 22, -40, 8)
        ..quadraticBezierTo(-39, 2, -45, 2),
      line,
    );
    canvas.drawLine(const Offset(-106, 14), const Offset(-108, 22), line);
    canvas.drawLine(const Offset(-70, 14), const Offset(-68, 22), line);
    // Père Noël : buste, tête, bonnet, et la hotte derrière lui.
    canvas.drawCircle(const Offset(-104, -24), 11, fill);
    canvas.drawPath(
      Path()
        ..moveTo(-92, -12)
        ..quadraticBezierTo(-92, -30, -82, -30)
        ..quadraticBezierTo(-72, -30, -70, -12)
        ..close(),
      fill,
    );
    canvas.drawCircle(const Offset(-80, -35), 6.2, fill);
    canvas.drawPath(
      Path()
        ..moveTo(-86, -38)
        ..quadraticBezierTo(-82, -48, -70, -46)
        ..quadraticBezierTo(-66, -45, -64, -40)
        ..quadraticBezierTo(-72, -42, -74, -37)
        ..close(),
      Paint()..color = const Color(0xFFC0423D),
    );
    canvas.drawCircle(const Offset(-63.5, -39.5), 2,
        Paint()..color = const Color(0xFFF3F3F0));
    // Rennes : corps fuselé, encolure, bois ramifiés, pattes au galop.
    for (var i = 0; i < 3; i++) {
      final ox = -14.0 + i * 48;
      final g = sin(t * 8.5 + i * 1.5);
      final bob = cos(t * 8.5 + i * 1.5) * 1.5;
      canvas.save();
      canvas.translate(ox, bob);
      final deer = Path()
        ..moveTo(-15, 0)
        ..quadraticBezierTo(-14, -8, 0, -7)
        ..quadraticBezierTo(10, -7, 14, -12)
        ..lineTo(19, -20)
        ..quadraticBezierTo(22, -24, 27, -21)
        ..lineTo(30, -17)
        ..quadraticBezierTo(27, -14, 23, -15)
        ..quadraticBezierTo(20, -6, 15, 3)
        ..quadraticBezierTo(0, 8, -15, 4)
        ..close();
      canvas.drawPath(deer, fill);
      canvas.drawPath(deer, rim);
      // Queue.
      canvas.drawLine(const Offset(-15, 0), const Offset(-19, -3), line);
      // Bois.
      final antler = Paint()
        ..color = _silhouette.withValues(alpha: 0.94)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(
        Path()
          ..moveTo(22, -23)
          ..quadraticBezierTo(19, -31, 22, -37)
          ..moveTo(20.5, -30)
          ..lineTo(16, -34)
          ..moveTo(21, -33)
          ..lineTo(26, -36),
        antler,
      );
      // Pattes : deux segments, tendues vers l'avant et l'arrière.
      void leg(double hipX, double reach) {
        final knee = Offset(hipX + reach * 5, 10);
        final hoof = Offset(hipX + reach * 12, 17 - reach.abs() * 3);
        canvas.drawPath(
          Path()
            ..moveTo(hipX, 3)
            ..lineTo(knee.dx, knee.dy)
            ..lineTo(hoof.dx, hoof.dy),
          line..strokeWidth = 1.7,
        );
      }

      leg(11, 0.5 + 0.5 * g);
      leg(8, 0.9 * g);
      leg(-10, -0.5 - 0.5 * g);
      leg(-12, -0.9 * g);
      if (i == 2) {
        // Le nez rouge du premier renne, avec une petite lueur.
        canvas.drawCircle(
          const Offset(30.5, -17.5),
          5,
          Paint()
            ..color = const Color(0xFFFF6B5E).withValues(alpha: 0.45)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
        );
        canvas.drawCircle(const Offset(30.5, -17.5), 2,
            Paint()..color = const Color(0xFFFF6B5E));
      }
      canvas.restore();
    }
    // Rênes : une courbe souple du traîneau au premier renne.
    canvas.drawPath(
      Path()
        ..moveTo(-72, -22)
        ..quadraticBezierTo(-20, -2, 100, -14),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = _silhouette.withValues(alpha: 0.85),
    );
    canvas.restore();
  }

  // ---------------------------------------------------------------- neige
  void _paintSnow(Canvas canvas, Size size, double t) {
    final count = ((18 + 110 * state.snow) * (lite ? 0.45 : 1)).round();
    final paint = Paint()..style = PaintingStyle.fill;
    final arm = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final travel = size.height * 0.50 + 30;
    for (var i = 0; i < count; i++) {
      // Trois plans : la plupart des flocons sont lointains, petits et pâles.
      final depth = pow(_hash(i, 1), 1.8).toDouble(); // 0 = loin, 1 = proche
      final radius = 0.5 + 1.7 * depth;
      final speed = 12 + 34 * depth; // px/s
      final y = ((_hash(i, 2) * travel + t * speed) % travel) - 15;
      final sway = sin(t * (0.35 + 0.5 * _hash(i, 3)) + _hash(i, 4) * 6.283) *
          (5 + 12 * depth);
      final x = _hash(i, 5) * size.width + sway;
      // Les flocons fondent en touchant l'eau.
      final melt = ((_waveY(x, t, size) - y) / 46).clamp(0.0, 1.0);
      if (melt <= 0.01) continue;
      if (state.saintNicolas && _hash(i, 8) < 0.07) {
        _paintMandarin(canvas, Offset(x, y), melt);
        continue;
      }
      final alpha = (0.22 + 0.62 * depth) * melt;
      if (depth > 0.80 && !lite) {
        // Les plus proches : cristal à six branches, avec barbules.
        arm
          ..color = Colors.white.withValues(alpha: alpha)
          ..strokeWidth = 0.7;
        final rot = t * (0.2 + 0.5 * _hash(i, 6)) + i;
        final r = radius * 2.1;
        for (var k = 0; k < 6; k++) {
          final a = rot + k * pi / 3;
          final dir = Offset(cos(a), sin(a));
          final c = Offset(x, y);
          canvas.drawLine(c, c + dir * r, arm);
          final mid = c + dir * (r * 0.6);
          for (final side in [-1.0, 1.0]) {
            final b = a + side * pi / 3.2;
            canvas.drawLine(
                mid, mid + Offset(cos(b), sin(b)) * (r * 0.28), arm);
          }
        }
      } else {
        paint
          ..color = Colors.white.withValues(alpha: alpha)
          ..maskFilter = !lite && depth < 0.25
              ? const MaskFilter.blur(BlurStyle.normal, 0.8)
              : null;
        canvas.drawCircle(Offset(x, y), radius, paint);
      }
    }
  }

  void _paintMandarin(Canvas canvas, Offset c, double alpha) {
    canvas.drawCircle(
      c,
      3.6,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.4, -0.5),
          colors: [
            const Color(0xFFFFC46B).withValues(alpha: alpha),
            const Color(0xFFF57C00).withValues(alpha: alpha),
          ],
        ).createShader(Rect.fromCircle(center: c, radius: 3.6)),
    );
    canvas.drawOval(
      Rect.fromCenter(
          center: c + const Offset(1.4, -3.8), width: 3.2, height: 1.6),
      Paint()..color = const Color(0xFF3D8B40).withValues(alpha: alpha),
    );
  }

  // ---------------------------------------------------------------- glace
  void _paintIce(Canvas canvas, Size size, double t) {
    final ice = state.ice;
    final rim = Path();
    for (var x = 0.0; x <= size.width + 4; x += 4) {
      final y = _waveY(x, t, size);
      if (x == 0) {
        rim.moveTo(x, y);
      } else {
        rim.lineTo(x, y);
      }
    }
    // Givre : un liseré clair, puis un reflet plus large et très transparent.
    canvas.drawPath(
      rim.shift(const Offset(0, 2)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5 + 5 * ice
        ..color = Colors.white.withValues(alpha: 0.06 + 0.07 * ice),
    );
    canvas.drawPath(
      rim,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 + 1.4 * ice
        ..color = Colors.white.withValues(alpha: 0.35 + 0.40 * ice),
    );
    if (lite) return; // version allégée : le liseré seul
    final floes = 2 + (3 * ice).round();
    for (var i = 0; i < floes; i++) {
      final drift = (_hash(i, 21) + t * 0.003 * (0.5 + _hash(i, 22))) % 1.0;
      final x = -30 + drift * (size.width + 60);
      final w = 20 + 24 * _hash(i, 23);
      final y = _waveY(x, t, size);
      final slope = atan2(_waveY(x + 8, t, size) - _waveY(x - 8, t, size), 16);
      final h1 = 3.5 + 2.5 * _hash(i, 24), h2 = 5 + 2 * _hash(i, 25);
      canvas.save();
      canvas.translate(x, y - 0.5);
      canvas.rotate(slope);
      // Partie immergée, bleutée et translucide.
      canvas.drawPath(
        Path()
          ..moveTo(-w / 2, 0)
          ..lineTo(w / 2, 0)
          ..lineTo(w / 2 - 5, 4.5)
          ..lineTo(-w / 2 + 4, 5.5)
          ..close(),
        Paint()..color = const Color(0xFFA7D8F0).withValues(alpha: 0.45),
      );
      // Partie émergée : blanc cassé, facette éclairée à gauche.
      final top = Path()
        ..moveTo(-w / 2, 0)
        ..lineTo(-w / 2 + 4, -h1)
        ..lineTo(-w / 10, -h2)
        ..lineTo(w / 4, -h1 * 0.9)
        ..lineTo(w / 2, 0)
        ..close();
      canvas.drawPath(
        top,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Colors.white, Color(0xFFD3E9F6)],
          ).createShader(Rect.fromLTWH(-w / 2, -h2, w, h2)),
      );
      canvas.drawLine(
        Offset(-w / 10, -h2),
        Offset(-w / 20, 0),
        Paint()
          ..color = const Color(0xFF9CC7E0).withValues(alpha: 0.5)
          ..strokeWidth = 0.6,
      );
      canvas.restore();
    }
  }

  // ------------------------------------------------------ sapin d'algues
  void _paintTree(Canvas canvas, Size size, double t) {
    final g = state.tree;
    final cx = size.width * 0.5;
    final baseY = size.height - 2;
    final height = size.height * 0.485 * g;
    final levels = (lite ? 4 + 7 * g : 5 + 15 * g).round();
    final maxHalf = size.width * 0.25 * (0.5 + 0.5 * g);
    // La tige ondule comme une algue dans le courant.
    Offset spine(double k) => Offset(
          cx + sin(t * 0.55 + k * 2.6) * 6 * k * k,
          baseY - height * k,
        );
    // Lueur d'ensemble, pour détacher le sapin du fond sans le durcir.
    final glow = Rect.fromCenter(
      center: Offset(cx, baseY - height * 0.45),
      width: maxHalf * 2.6,
      height: height * 1.15,
    );
    if (!lite) {
      canvas.drawOval(
        glow,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF7CE0B0).withValues(alpha: 0.10),
              const Color(0xFF7CE0B0).withValues(alpha: 0),
            ],
          ).createShader(glow),
      );
    }
    final stalk = Path()..moveTo(cx, baseY);
    for (var i = 1; i <= 28; i++) {
      final p = spine(i / 28);
      stalk.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      stalk,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xFF0F5A36).withValues(alpha: 0.75),
    );
    final ornaments = <(Offset, bool)>[];
    // Du bas vers le haut : les étages du haut passent devant.
    for (var i = 0; i < levels; i++) {
      final k = i / levels;
      final attach = spine(k + 0.8 / levels);
      final half = maxHalf * pow(1 - k, 0.85) + 5;
      final drop = height / levels * 1.5;
      final light =
          Color.lerp(const Color(0xFF2FA06A), const Color(0xFF7FE0AE), k)!;
      final dark =
          Color.lerp(const Color(0xFF0E5C3A), const Color(0xFF1F8A58), k)!;
      for (final side in [-1.0, 1.0]) {
        final wobble = sin(t * 0.9 + i * 0.6 + side * 1.3) * 2.2;
        final tip =
            Offset(attach.dx + side * half + wobble, attach.dy + drop * 0.9);
        final ctrlTop = Offset(attach.dx + side * half * 0.58, attach.dy - 2);
        final ctrlBottom =
            Offset(attach.dx + side * half * 0.46, attach.dy + drop * 0.62);
        final frond = Path()
          ..moveTo(attach.dx, attach.dy)
          ..quadraticBezierTo(ctrlTop.dx, ctrlTop.dy, tip.dx, tip.dy)
          ..quadraticBezierTo(
              ctrlBottom.dx, ctrlBottom.dy, attach.dx, attach.dy + drop * 0.32)
          ..close();
        canvas.drawPath(
          frond,
          Paint()
            ..shader = LinearGradient(
              begin: side < 0 ? Alignment.centerRight : Alignment.centerLeft,
              end: side < 0 ? Alignment.centerLeft : Alignment.centerRight,
              colors: [
                dark.withValues(alpha: 0.62),
                light.withValues(alpha: 0.50),
              ],
            ).createShader(Rect.fromPoints(attach, tip)),
        );
        // Nervure claire, très fine.
        if (!lite) {
          canvas.drawPath(
            Path()
              ..moveTo(attach.dx, attach.dy + drop * 0.12)
              ..quadraticBezierTo((ctrlTop.dx + ctrlBottom.dx) / 2,
                  (ctrlTop.dy + ctrlBottom.dy) / 2 - 1, tip.dx, tip.dy),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.6
              ..color = Colors.white.withValues(alpha: 0.16),
          );
        }
        if (state.baubles && i % 3 == (side > 0 ? 1 : 2) && k < 0.9) {
          ornaments.add((tip + const Offset(0, 3.2), (i ~/ 3).isEven));
        }
      }
    }
    for (final (pos, alt) in ornaments) {
      final base = state.goldLights || alt
          ? const Color(0xFFFFCF5C)
          : const Color(0xFFE0524E);
      final pulse = 0.75 + 0.25 * sin(t * 1.3 + pos.dx * 0.1);
      if (!lite) {
        canvas.drawCircle(
          pos,
          5.5,
          Paint()
            ..color = base.withValues(alpha: 0.22 * pulse)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5),
        );
      }
      canvas.drawCircle(
        pos,
        2.5,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.45, -0.5),
            colors: [Color.lerp(base, Colors.white, 0.7)!, base],
          ).createShader(Rect.fromCircle(center: pos, radius: 2.5)),
      );
    }
    if (g >= 0.95) _paintStarfish(canvas, spine(1) + const Offset(0, -7), t);
  }

  /// Étoile de mer au sommet : cinq bras arrondis, légèrement vivants.
  void _paintStarfish(Canvas canvas, Offset c, double t) {
    final rot = sin(t * 0.7) * 0.10 - pi / 2;
    final star = Path();
    const arms = 5;
    const steps = 60;
    for (var i = 0; i <= steps; i++) {
      final a = rot + i / steps * 2 * pi;
      // Rayon polaire lisse : cinq lobes aux pointes adoucies.
      final lobe = pow((cos(arms * (a - rot)) + 1) / 2, 1.6).toDouble();
      final rr = 4.2 + 6.3 * lobe;
      final p = c + Offset(cos(a) * rr, sin(a) * rr);
      if (i == 0) {
        star.moveTo(p.dx, p.dy);
      } else {
        star.lineTo(p.dx, p.dy);
      }
    }
    star.close();
    if (!lite) {
      canvas.drawCircle(
        c,
        17,
        Paint()
          ..color = const Color(0xFFFFC27A).withValues(alpha: 0.28)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      );
    }
    canvas.drawPath(
      star,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFFFFD08A), Color(0xFFF2853A)],
        ).createShader(Rect.fromCircle(center: c, radius: 11)),
    );
    // Petits points clairs le long des bras.
    for (var k = 0; k < arms; k++) {
      final a = rot + k * 2 * pi / arms;
      for (final d in [3.0, 5.5, 8.0]) {
        canvas.drawCircle(
          c + Offset(cos(a) * d, sin(a) * d),
          0.55,
          Paint()..color = Colors.white.withValues(alpha: 0.55),
        );
      }
    }
  }

  // --------------------------------------------- bulles = boules de Noël
  void _paintBaubles(Canvas canvas, Size size, double t) {
    if (lite) return;
    const palette = [Color(0xFFD9534F), Color(0xFFF2C14E), Color(0xFF3FA36C)];
    for (var i = 0; i < 8; i++) {
      final sway = sin(t * (0.4 + 0.5 * _hash(i, 31)) + i) * 8;
      final x = _hash(i, 32) * size.width + sway;
      final surface = _waveY(x, t, size) + 16;
      final span = size.height - surface;
      final y = size.height -
          ((_hash(i, 33) * span + t * (9 + 13 * _hash(i, 34))) % span);
      final r = 3.2 + 3.6 * _hash(i, 35);
      final fade = ((y - surface) / 40).clamp(0.0, 1.0) * 0.9;
      final base = state.goldLights
          ? const Color(0xFFF2C14E)
          : palette[i % palette.length];
      final c = Offset(x, y);
      // Verre teinté : corps translucide, liseré clair, reflet.
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.35, -0.45),
            colors: [
              Color.lerp(base, Colors.white, 0.6)!
                  .withValues(alpha: 0.75 * fade),
              base.withValues(alpha: 0.55 * fade),
              base.withValues(alpha: 0.70 * fade),
            ],
            stops: const [0, 0.7, 1],
          ).createShader(Rect.fromCircle(center: c, radius: r)),
      );
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6
          ..color = Colors.white.withValues(alpha: 0.35 * fade),
      );
      canvas.drawCircle(c + Offset(-r * 0.35, -r * 0.4), r * 0.18,
          Paint()..color = Colors.white.withValues(alpha: 0.8 * fade));
      // Attache dorée et son anneau.
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(
                center: c + Offset(0, -r - 0.8), width: r * 0.55, height: 1.8),
            const Radius.circular(0.6)),
        Paint()..color = const Color(0xFFF6DFA0).withValues(alpha: fade),
      );
      canvas.drawCircle(
        c + Offset(0, -r - 2.6),
        1.1,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = const Color(0xFFF6DFA0).withValues(alpha: fade),
      );
    }
  }

  // ---------------------------------------------- bateau de Saint-Nicolas
  void _paintSteamboat(Canvas canvas, Size size, double t) {
    const period = 40.0;
    final u = (t % period) / period;
    final x = -80 + (size.width + 160) * u;
    final y = _waveY(x, t, size);
    final slope = atan2(_waveY(x + 14, t, size) - _waveY(x - 14, t, size), 28);
    // Panache de fumée : il s'élargit, pâlit et reste derrière le bateau.
    for (var i = 0; i < 9; i++) {
      final age = (t * 0.32 + i / 9) % 1.0;
      canvas.drawCircle(
        Offset(x - 3 - 46 * age + sin(age * 9 + i) * 2, y - 36 - 34 * age),
        2.5 + 8 * age,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.42 * (1 - age) * (1 - age))
          ..maskFilter =
              lite ? null : MaskFilter.blur(BlurStyle.normal, 1.5 + 4 * age),
      );
    }
    canvas.save();
    canvas.translate(x, y + 2);
    // Le bateau tangue moins que la vague : il est lourd.
    canvas.rotate(slope * 0.55);
    canvas.scale(0.70);
    // Reflet sur l'eau.
    canvas.drawOval(
      const Rect.fromLTWH(-38, 3, 78, 9),
      Paint()
        ..color = const Color(0xFF0A1F3A).withValues(alpha: 0.22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    // Coque : étrave relevée, liseré rouge, ligne de flottaison claire.
    final hull = Path()
      ..moveTo(-40, -9)
      ..lineTo(40, -9)
      ..quadraticBezierTo(47, -9, 50, -13)
      ..quadraticBezierTo(44, 2, 32, 5)
      ..lineTo(-32, 5)
      ..quadraticBezierTo(-40, 3, -40, -9)
      ..close();
    canvas.drawPath(
      hull,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF25364F), Color(0xFF131E30)],
        ).createShader(const Rect.fromLTWH(-40, -13, 90, 18)),
    );
    canvas.drawPath(
      Path()
        ..moveTo(-40, -9)
        ..lineTo(40, -9)
        ..quadraticBezierTo(47, -9, 50, -13),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xFFC0423D),
    );
    // Cabine, toit, hublots éclairés.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(-25, -22, 40, 13), const Radius.circular(1.5)),
      Paint()..color = const Color(0xFFF7F1E3),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(-27, -24, 44, 2.6), const Radius.circular(1.2)),
      Paint()..color = const Color(0xFFC0423D),
    );
    for (var i = 0; i < 4; i++) {
      final c = Offset(-18.5 + i * 9, -15.5);
      canvas.drawCircle(
        c,
        4,
        Paint()
          ..color = const Color(0xFFFFD36B).withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      );
      canvas.drawCircle(c, 1.9, Paint()..color = const Color(0xFFFFD36B));
    }
    // Cheminée à bandes.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(-7, -40, 8, 16), const Radius.circular(1)),
      Paint()..color = const Color(0xFFC0423D),
    );
    canvas.drawRect(const Rect.fromLTWH(-7, -40, 8, 3.2),
        Paint()..color = const Color(0xFF131E30));
    canvas.drawRect(const Rect.fromLTWH(-7, -33.5, 8, 1.6),
        Paint()..color = const Color(0xFFF7F1E3));
    // Mât et petit pavillon qui flotte.
    canvas.drawLine(
      const Offset(34, -9),
      const Offset(34, -27),
      Paint()
        ..color = const Color(0xFF131E30)
        ..strokeWidth = 1,
    );
    final wave = sin(t * 5) * 1.5;
    canvas.drawPath(
      Path()
        ..moveTo(34, -27)
        ..quadraticBezierTo(39, -28 + wave, 44, -24)
        ..quadraticBezierTo(39, -22 - wave, 34, -20)
        ..close(),
      Paint()..color = const Color(0xFFF2C14E),
    );
    canvas.restore();
  }

  // ------------------------------------------------------------ guirlande
  void _paintGarland(Canvas canvas, Size size, double t) {
    const n = SeasonalSchedule.bulbCount;
    const spans = 3;
    // Assez haut pour passer au-dessus du logo, même à midi.
    final top = max(28.0, topInset + 2);
    // Les ampoules s'arrêtent avant l'icône de déconnexion (en haut à droite).
    final usable = (size.width - 60) / size.width;
    const sag = 17.0;
    final wire = Path();
    for (var i = 0; i <= 150; i++) {
      final p = _garlandPoint(i / 150, size.width, top, sag, spans);
      if (i == 0) {
        wire.moveTo(p.dx, p.dy);
      } else {
        wire.lineTo(p.dx, p.dy);
      }
    }
    if (state.settled > 0) {
      // Neige posée sur le fil : un liseré clair, juste au-dessus.
      canvas.drawPath(
        wire.shift(const Offset(0, -1.1)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 0.6 + 1.6 * state.settled
          ..color = Colors.white.withValues(alpha: 0.85),
      );
    }
    canvas.drawPath(
      wire,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = const Color(0xFF123524).withValues(alpha: 0.80),
    );
    for (var i = 0; i < n; i++) {
      final anchor =
          _garlandPoint((i + 0.5) / n * usable, size.width, top, sag, spans);
      // Chaque ampoule pend, à peine inclinée, et se balance un rien.
      final tilt = sin(t * 0.8 + i * 0.9) * 0.10 + (_hash(i, 9) - 0.5) * 0.25;
      final lit = i < state.litBulbs;
      final base = state.goldLights
          ? (i.isEven ? const Color(0xFFFFD979) : const Color(0xFFFFF3D6))
          : _bulbColors[i % _bulbColors.length];
      canvas.save();
      canvas.translate(anchor.dx, anchor.dy);
      canvas.rotate(tilt);
      final bulb = Rect.fromCenter(
          center: const Offset(0, 6.2), width: 4.6, height: 6.8);
      if (lit) {
        final twinkle =
            0.78 + 0.22 * sin(t * (1.1 + 0.8 * _hash(i, 7)) + i * 1.3);
        if (!lite) {
          canvas.drawCircle(
            const Offset(0, 6.2),
            9,
            Paint()
              ..color = base.withValues(alpha: 0.26 * twinkle)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
          );
        }
        canvas.drawOval(
          bulb,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(-0.3, -0.4),
              colors: [
                Color.lerp(base, Colors.white, 0.65)!,
                Color.lerp(base, Colors.white, 0.10 * twinkle)!,
              ],
            ).createShader(bulb),
        );
      } else {
        canvas.drawOval(
            bulb, Paint()..color = Colors.white.withValues(alpha: 0.10));
        canvas.drawOval(
          bulb,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.5
            ..color = Colors.white.withValues(alpha: 0.22),
        );
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(
                center: const Offset(0, 1.8), width: 2.8, height: 2.6),
            const Radius.circular(0.6)),
        Paint()..color = const Color(0xFF123524).withValues(alpha: 0.85),
      );
      if (state.settled > 0.2) {
        canvas.drawOval(
          Rect.fromCenter(
              center: const Offset(0, 0.4),
              width: 3.4,
              height: 1.2 + 1.2 * state.settled),
          Paint()..color = Colors.white.withValues(alpha: 0.9),
        );
      }
      canvas.restore();
    }
  }

  /// Chaînette : chaque travée suit y = cosh, la courbe d'un fil suspendu.
  Offset _garlandPoint(
      double u, double width, double top, double sag, int spans) {
    final scaled = u * spans;
    final local = scaled - scaled.floorToDouble();
    const a = 1.6;
    // 1 aux points d'attache, 0 au creux.
    final c = (_cosh(a * (2 * local - 1)) - 1) / (_cosh(a) - 1);
    return Offset(u * width, top + sag * (1 - c));
  }

  // --------------------------------------------------------------- bonnet
  void _paintHat(Canvas canvas, Offset logo, bool mirror) {
    final s = logoSize / 120 * 0.86;
    canvas.save();
    canvas.translate(logo.dx, logo.dy);
    if (mirror) canvas.scale(-1, 1);
    canvas.translate(17 * s / 0.86, -41 * s / 0.86);
    canvas.rotate(0.28);
    canvas.scale(s);
    // Ombre douce sous le bonnet.
    canvas.drawOval(
      const Rect.fromLTWH(-34, 2, 68, 10),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    final cone = Path()
      ..moveTo(-30, 0)
      ..quadraticBezierTo(-22, -38, 4, -51)
      ..quadraticBezierTo(32, -58, 45, -31)
      ..quadraticBezierTo(31, -41, 22, -23)
      ..quadraticBezierTo(26, -9, 30, 0)
      ..close();
    canvas.drawPath(
      cone,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFE2524C), Color(0xFFC33A36), Color(0xFF9E2622)],
          stops: [0, 0.55, 1],
        ).createShader(const Rect.fromLTWH(-30, -58, 80, 60)),
    );
    // Pli du tissu et reflet.
    canvas.drawPath(
      Path()
        ..moveTo(20, -24)
        ..quadraticBezierTo(8, -30, 2, -14),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = const Color(0xFF7E1C19).withValues(alpha: 0.45),
    );
    canvas.drawPath(
      Path()
        ..moveTo(-20, -8)
        ..quadraticBezierTo(-14, -34, 6, -45),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.16),
    );
    // Bord en fourrure : petites touffes plutôt qu'un rectangle.
    final fur = Paint()..color = const Color(0xFFFDFDFB);
    final furShade = Paint()..color = const Color(0xFFD9E3EC);
    for (var i = 0; i <= 12; i++) {
      final x = -33.0 + i * 5.5;
      canvas.drawCircle(Offset(x, 4.5 + sin(i * 1.9) * 0.8), 5.6, furShade);
    }
    for (var i = 0; i <= 12; i++) {
      final x = -33.0 + i * 5.5;
      canvas.drawCircle(Offset(x, 2.2 + sin(i * 1.9) * 0.8), 5.6, fur);
    }
    // Pompon.
    canvas.drawCircle(const Offset(46.5, -27), 7.8, furShade);
    canvas.drawCircle(const Offset(45.5, -28.5), 7.4, fur);
    canvas.restore();
  }

  // ------------------------------------------------- mitre et crosse
  void _paintMitre(Canvas canvas, Offset logo, bool mirror) {
    final s = logoSize / 120;
    const gold = Color(0xFFF2C14E);
    const goldLight = Color(0xFFFFE7A3);
    canvas.save();
    canvas.translate(logo.dx, logo.dy);
    if (mirror) canvas.scale(-1, 1);
    canvas.scale(s);
    // Crosse : hampe fine, volute en spirale, petit nœud.
    final crook = Path()
      ..moveTo(-64, 56)
      ..lineTo(-64, -30)
      ..cubicTo(-64, -58, -38, -58, -38, -36)
      ..cubicTo(-38, -22, -55, -22, -55, -34)
      ..cubicTo(-55, -41, -46, -41, -46, -35);
    canvas.drawPath(
      crook.shift(const Offset(1, 1.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.black.withValues(alpha: 0.15)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.drawPath(
      crook,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..shader = const LinearGradient(
          colors: [goldLight, gold, Color(0xFFC9972E)],
        ).createShader(const Rect.fromLTWH(-66, -58, 30, 114)),
    );
    canvas.drawCircle(const Offset(-64, -28), 3.2, Paint()..color = gold);
    // Mitre.
    canvas.translate(0, -43);
    canvas.drawOval(
      const Rect.fromLTWH(-24, 0, 48, 8),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    final mitre = Path()
      ..moveTo(-22, 0)
      ..lineTo(-25, -24)
      ..quadraticBezierTo(-19, -42, 0, -58)
      ..quadraticBezierTo(19, -42, 25, -24)
      ..lineTo(22, 0)
      ..close();
    canvas.drawPath(
      mitre,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFE2524C), Color(0xFFC33A36), Color(0xFF9E2622)],
        ).createShader(const Rect.fromLTWH(-25, -58, 50, 58)),
    );
    // Galon doré le long des bords, bandeau, croix fine.
    canvas.drawPath(
      mitre,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeJoin = StrokeJoin.round
        ..color = gold,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(-23, -7, 46, 7), const Radius.circular(1.5)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [goldLight, gold],
        ).createShader(const Rect.fromLTWH(-23, -7, 46, 7)),
    );
    final cross = Paint()
      ..color = gold
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(0, -44), const Offset(0, -16), cross);
    canvas.drawLine(const Offset(-8, -33), const Offset(8, -33), cross);
    canvas.restore();
  }

  // ------------------------------------------------------------- couronne
  void _paintCrown(Canvas canvas, Offset logo, double t) {
    final s = logoSize / 120 * 0.9;
    canvas.save();
    canvas.translate(logo.dx, logo.dy - 47 * logoSize / 120);
    canvas.scale(s);
    canvas.drawOval(
      const Rect.fromLTWH(-32, 0, 64, 9),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    // Cinq pointes aux creux arrondis.
    final crown = Path()
      ..moveTo(-32, 0)
      ..lineTo(-36, -27)
      ..quadraticBezierTo(-27, -12, -18, -22)
      ..lineTo(-18, -32)
      ..quadraticBezierTo(-9, -14, 0, -24)
      ..lineTo(0, -36)
      ..quadraticBezierTo(9, -14, 18, -24)
      ..lineTo(18, -32)
      ..quadraticBezierTo(27, -12, 36, -27)
      ..lineTo(32, 0)
      ..close();
    canvas.drawPath(
      crown,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFE7A3), Color(0xFFF2C14E), Color(0xFFC9972E)],
        ).createShader(const Rect.fromLTWH(-36, -36, 72, 36)),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(-32, -8, 64, 8), const Radius.circular(2)),
      Paint()..color = const Color(0xFFD9A93A),
    );
    canvas.drawLine(
      const Offset(-30, -8.5),
      const Offset(30, -8.5),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.45)
        ..strokeWidth = 0.8,
    );
    // Perles aux pointes, pierres sur le bandeau.
    const tips = [
      Offset(-36, -27),
      Offset(-18, -32),
      Offset(0, -36),
      Offset(18, -32),
      Offset(36, -27),
    ];
    for (var i = 0; i < tips.length; i++) {
      final glow = 0.75 + 0.25 * sin(t * 1.8 + i * 1.9);
      canvas.drawCircle(
          tips[i], 2.6, Paint()..color = Colors.white.withValues(alpha: glow));
    }
    const stones = [Color(0xFFD9534F), Color(0xFF3FA36C), Color(0xFF4A8FD9)];
    for (var i = 0; i < 5; i++) {
      final c = Offset(-22.0 + i * 11, -4);
      canvas.drawCircle(c, 2.1, Paint()..color = stones[i % 3]);
      canvas.drawCircle(c + const Offset(-0.6, -0.7), 0.6,
          Paint()..color = Colors.white.withValues(alpha: 0.8));
    }
    canvas.restore();
  }

  // ------------------------------------------------------- feu d'artifice
  void _paintFireworks(Canvas canvas, Size size, double t) {
    final surface = size.height * 0.42;
    const period = 4.2;
    // Un feu d'artifice ne se voit que sur un ciel sombre : rien en plein jour.
    final strength = state.fireworks * ((_night - 0.25) / 0.45).clamp(0.0, 1.0);
    if (strength < 0.05) return;
    final bursts = lite ? 2 : (2 + 4 * strength).round();
    const palette = [
      Color(0xFFFFD98A),
      Color(0xFFFF9FBF),
      Color(0xFF9FE7F2),
      Color(0xFFFFF6E0),
      Color(0xFFFFB56B),
      Color(0xFFC7B6FF),
    ];
    final dot = Paint();
    for (var b = 0; b < bursts; b++) {
      final shifted = t + b * period / bursts + _hash(b, 50) * 0.8;
      final cycle = (shifted / period).floor();
      final age = (shifted % period) / period; // 0..1
      final seed = b * 97 + cycle * 13;
      final c = Offset(
        (0.14 + 0.72 * _hash(seed, 11)) * size.width,
        (0.14 + 0.52 * _hash(seed, 12)) * surface,
      );
      final color = palette[(_hash(seed, 13) * palette.length).floor()];
      // Saule doré (retombée longue) ou chrysanthème (boule nette).
      final willow = _hash(seed, 17) < 0.35;
      const launch = 0.20;
      if (age < launch) {
        // Montée : un point clair et une traîne qui s'efface.
        final k = age / launch;
        for (var j = 0; j < 9; j++) {
          final kk = k - j * 0.035;
          if (kk < 0) break;
          final y = surface - (surface - c.dy) * Curves.easeOut.transform(kk);
          final wobble = sin(kk * 18 + seed) * 1.2;
          dot.color = const Color(0xFFFFF1D6)
              .withValues(alpha: 0.7 * (1 - j / 9) * (1 - 0.5 * k));
          canvas.drawCircle(Offset(c.dx + wobble, y), 1.1 - j * 0.08, dot);
        }
        continue;
      }
      final k = (age - launch) / (1 - launch);
      final reach = (34 + 46 * _hash(seed, 14)) * (willow ? 0.8 : 1.0);
      final gravity = willow ? 95.0 : 40.0;
      final count = lite ? 14 : (willow ? 22 : 30);
      if (k < 0.10 && !lite) {
        // Éclair bref au moment de l'éclatement.
        canvas.drawCircle(
          c,
          14,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.5 * (1 - k / 0.10))
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
        );
      }
      if (!lite) {
        canvas.drawCircle(
          c,
          reach * 0.9,
          Paint()
            ..color = color.withValues(alpha: 0.06 * (1 - k))
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
        );
      }
      for (var r = 0; r < count; r++) {
        final a = r * 2 * pi / count + _hash(seed, 15) * 0.8;
        final v = reach * (0.72 + 0.28 * _hash(seed + r * 7, 16));
        // Chaque étincelle laisse une traîne de points qui rapetissent.
        final trail = lite ? 3 : 8;
        for (var j = 0; j < trail; j++) {
          final kk = k - j * (willow ? 0.022 : 0.016);
          if (kk <= 0) break;
          final out = 1 - pow(1 - kk, 3).toDouble();
          final p = c +
              Offset(cos(a) * v * out, sin(a) * v * out + gravity * kk * kk);
          if (p.dy > surface) continue;
          var alpha =
              pow(1 - k, willow ? 1.1 : 1.6).toDouble() * (1 - j / trail);
          // Scintillement en fin de vie.
          if (k > 0.55 && j == 0) {
            alpha *= 0.45 + 0.55 * sin(t * 26 + r * 2.3).abs();
          }
          dot.color = (j == 0
                  ? Color.lerp(Colors.white, color, (k * 1.6).clamp(0.0, 1.0))!
                  : color)
              .withValues(alpha: (alpha * 0.95).clamp(0.0, 1.0));
          canvas.drawCircle(p, j == 0 ? 1.15 : 0.95 - j * 0.085, dot);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_SeasonalPainter old) =>
      old.state != state ||
      old.logoCenter != logoCenter ||
      old.logoSize != logoSize ||
      old.night != night ||
      old.sky != sky ||
      old.offset != offset ||
      old.waveAmp != waveAmp ||
      old.waveSpeed != waveSpeed ||
      old.topInset != topInset ||
      old.lite != lite;
}
