import 'package:calymob/seasonal/seasonal_quality.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<int> frames(int count, int micros) => List.filled(count, micros);

  test('a smooth phone stays on the full version', () {
    expect(SeasonalQuality.tooSlow(frames(180, 9000)), isFalse);
    expect(SeasonalQuality.tooSlow(frames(180, 16600)), isFalse);
  });

  test('a few hiccups do not downgrade', () {
    final window = [...frames(160, 12000), ...frames(20, 60000)];
    expect(SeasonalQuality.tooSlow(window), isFalse);
  });

  test('a phone that cannot keep up switches to the light version', () {
    expect(SeasonalQuality.tooSlow(frames(180, 30000)), isTrue);
    final often = [...frames(110, 14000), ...frames(70, 28000)];
    expect(SeasonalQuality.tooSlow(often), isTrue);
  });

  test('an empty window decides nothing', () {
    expect(SeasonalQuality.tooSlow(const []), isFalse);
  });
}
