import 'package:calymob/seasonal/seasonal_overlay.dart';
import 'package:calymob/seasonal/seasonal_schedule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpOverlay(
    WidgetTester tester,
    SeasonalState state, {
    Size size = const Size(390, 844),
    double night = 1,
    bool lite = false,
  }) async {
    final clock = ValueNotifier<double>(3.7);
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.fromSize(
            size: size,
            child: SeasonalOverlay(
              state: state,
              clock: clock,
              lite: lite,
              sky: () => (
                center: const Offset(0.3, 0.2),
                night: night,
                intensity: 0.3,
              ),
            ),
          ),
        ),
      ),
    );
    clock.value = 9.1;
    await tester.pump();
  }

  testWidgets('paints every day of the window, day and night, without error',
      (tester) async {
    for (var i = 0; i < 37; i++) {
      final day = DateTime(2026, 12, 1).add(Duration(days: i));
      for (final hour in [3, 12, 21]) {
        final state =
            SeasonalSchedule.at(DateTime(day.year, day.month, day.day, hour));
        for (final lite in [false, true]) {
          await pumpOverlay(tester, state,
              night: hour == 12 ? 0 : 1, lite: lite);
          expect(tester.takeException(), isNull,
              reason: '$day $hour h lite=$lite');
        }
      }
    }
  });

  testWidgets('paints nothing and adds no CustomPaint out of season',
      (tester) async {
    await pumpOverlay(tester, SeasonalSchedule.at(DateTime(2026, 7, 14)));
    expect(find.byType(CustomPaint), findsNothing);
  });

  testWidgets('an empty layout does not throw', (tester) async {
    await pumpOverlay(
      tester,
      SeasonalSchedule.at(DateTime(2026, 12, 25)),
      size: Size.zero,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('SnowTopped leaves the child untouched when there is no snow',
      (tester) async {
    const child = SizedBox(width: 90, height: 120);
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: SnowTopped(amount: 0, child: child)),
    ));
    expect(find.byType(SnowCap), findsNothing);
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: SnowTopped(amount: 0.8, child: child)),
    ));
    expect(find.byType(SnowCap), findsOneWidget);
    expect(tester.getSize(find.byType(SnowTopped)), const Size(90, 120));
  });
}
