import 'package:calymob/seasonal/seasonal_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  SeasonalState on(int year, int month, int day, [int hour = 12]) =>
      SeasonalSchedule.at(DateTime(year, month, day, hour));

  test('is off outside 1 December – 6 January, in any year', () {
    for (final year in [2026, 2027, 2031]) {
      expect(on(year, 11, 30).active, isFalse);
      expect(on(year, 1, 7).active, isFalse);
      expect(on(year, 7, 14).active, isFalse);
      expect(on(year, 12, 1).active, isTrue);
      expect(on(year, 1, 6).active, isTrue);
    }
  });

  test('Advent lights one more bulb per day and snow only grows', () {
    var previous = 0.0;
    for (var day = 1; day <= 23; day++) {
      final state = on(2026, 12, day);
      expect(state.phase, SeasonalPhase.advent);
      expect(state.litBulbs, day);
      expect(state.snow, greaterThan(previous));
      previous = state.snow;
    }
  });

  test('Christmas is the peak', () {
    expect(on(2026, 12, 25).snow, 1);
    expect(on(2026, 12, 25).greeting, 'Joyeux Noël');
    expect(on(2026, 12, 24).hat, isTrue);
    expect(on(2026, 12, 24).litBulbs, SeasonalSchedule.bulbCount);
  });

  test('New Year uses the new year and fireworks build up in the evening', () {
    expect(on(2027, 1, 1).greeting, 'Bonne année 2027');
    expect(on(2026, 12, 31, 12).fireworks,
        lessThan(on(2026, 12, 31, 23).fireworks));
    expect(on(2026, 12, 31, 23).fireworks, 1);
    expect(on(2027, 1, 1).hat, isFalse);
  });

  test('the seaweed tree grows a little every day of Advent', () {
    var previous = 0.0;
    for (var day = 1; day <= 24; day++) {
      final tree = on(2026, 12, day).tree;
      expect(tree, greaterThan(previous));
      previous = tree;
    }
    expect(on(2026, 12, 24).tree, 1);
    expect(on(2027, 1, 5).tree, lessThan(on(2027, 1, 2).tree));
    expect(on(2027, 1, 6).tree, 0);
  });

  test('Saint-Nicolas comes on the evening of the 5th and stays the 6th', () {
    expect(on(2026, 12, 5, 12).saintNicolas, isFalse);
    expect(on(2026, 12, 5, 18).saintNicolas, isTrue);
    expect(on(2026, 12, 6, 9).saintNicolas, isTrue);
    expect(on(2026, 12, 6, 9).greeting, 'Bonne Saint-Nicolas');
    expect(on(2026, 12, 7, 9).saintNicolas, isFalse);
  });

  test('the sleigh only flies on Christmas night', () {
    expect(on(2026, 12, 24, 12).sleigh, isFalse);
    expect(on(2026, 12, 24, 20).sleigh, isTrue);
    expect(on(2026, 12, 25, 3).sleigh, isTrue);
    expect(on(2026, 12, 25, 12).sleigh, isFalse);
  });

  test('the star peaks at Christmas and returns for Epiphany', () {
    expect(on(2026, 12, 14).star, 0);
    expect(on(2026, 12, 20).star, lessThan(on(2026, 12, 25).star));
    expect(on(2026, 12, 25).star, 1);
    expect(on(2027, 1, 6).star, 1);
  });

  test('states compare by value, so an unchanged minute rebuilds nothing', () {
    expect(on(2026, 7, 14, 9), on(2026, 7, 14, 10));
    expect(on(2026, 12, 20, 9), on(2026, 12, 20, 15));
    expect(on(2026, 12, 20), isNot(on(2026, 12, 21)));
    expect(on(2026, 12, 31, 19), isNot(on(2026, 12, 31, 20)));
  });

  test('hour boundaries', () {
    SeasonalState at(int m, int d, int h, int min) =>
        SeasonalSchedule.at(DateTime(m == 1 ? 2027 : 2026, m, d, h, min));
    expect(at(12, 5, 16, 59).saintNicolas, isFalse);
    expect(at(12, 5, 17, 0).saintNicolas, isTrue);
    expect(at(12, 24, 16, 59).sleigh, isFalse);
    expect(at(12, 24, 17, 0).sleigh, isTrue);
    expect(at(12, 25, 5, 59).sleigh, isTrue);
    expect(at(12, 25, 6, 0).sleigh, isFalse);
    expect(at(12, 31, 18, 0).fireworks, 0.25);
    expect(at(12, 31, 23, 0).fireworks, 1);
  });

  test('countdown wording and accessories', () {
    expect(on(2026, 12, 14).greeting, isNull);
    expect(on(2026, 12, 15).greeting, 'Noël dans 10 jours');
    expect(on(2026, 12, 23).greeting, 'Noël dans 2 jours');
    expect(on(2026, 12, 14).hat, isFalse);
    expect(on(2026, 12, 15).hat, isTrue);
    expect(on(2026, 12, 31).goldLights, isTrue);
    expect(on(2026, 12, 25).ice, 1);
    expect(on(2026, 12, 10).ice, 0);
  });

  test('every value stays in range on every day of the window', () {
    for (var i = 0; i < 37; i++) {
      final day = DateTime(2026, 12, 1).add(Duration(days: i));
      for (final hour in [0, 9, 17, 23]) {
        final s =
            SeasonalSchedule.at(DateTime(day.year, day.month, day.day, hour));
        for (final v in [
          s.snow,
          s.tree,
          s.star,
          s.settled,
          s.fireworks,
          s.ice
        ]) {
          expect(v, inInclusiveRange(0, 1), reason: '$day $hour h');
        }
        expect(s.litBulbs, inInclusiveRange(0, SeasonalSchedule.bulbCount));
      }
    }
  });

  test('everything fades out in early January', () {
    var previous = on(2027, 1, 1).snow;
    for (var day = 2; day <= 6; day++) {
      final state = on(2027, 1, day);
      expect(state.snow, lessThan(previous));
      expect(state.fireworks, 0);
      previous = state.snow;
    }
    expect(on(2027, 1, 6).crown, isTrue);
    expect(on(2027, 1, 7), same(SeasonalState.off));
  });
}
