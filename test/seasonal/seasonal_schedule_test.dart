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
