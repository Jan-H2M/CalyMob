import 'package:calymob/services/app_update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppUpdateService.pickLowestVersion', () {
    test('returns Android version when iOS is ahead', () {
      expect(
        AppUpdateService.pickLowestVersion('1.30.9', '1.30.8'),
        equals('1.30.8'),
      );
    });

    test('returns iOS version when Android is ahead', () {
      expect(
        AppUpdateService.pickLowestVersion('1.30.7', '1.30.9'),
        equals('1.30.7'),
      );
    });

    test('returns the shared version when both stores are equal', () {
      expect(
        AppUpdateService.pickLowestVersion('1.30.9', '1.30.9'),
        equals('1.30.9'),
      );
    });

    test('returns null when iOS version is missing (store unreachable)', () {
      expect(
        AppUpdateService.pickLowestVersion(null, '1.30.9'),
        isNull,
      );
    });

    test('returns null when Android version is missing (store unreachable)', () {
      expect(
        AppUpdateService.pickLowestVersion('1.30.9', null),
        isNull,
      );
    });

    test('returns null when both versions are missing', () {
      expect(
        AppUpdateService.pickLowestVersion(null, null),
        isNull,
      );
    });

    test('handles major version difference correctly', () {
      expect(
        AppUpdateService.pickLowestVersion('2.0.0', '1.30.9'),
        equals('1.30.9'),
      );
    });

    test('handles minor version difference correctly', () {
      expect(
        AppUpdateService.pickLowestVersion('1.31.0', '1.30.9'),
        equals('1.30.9'),
      );
    });

    test('handles patch version difference — picks lower patch', () {
      expect(
        AppUpdateService.pickLowestVersion('1.30.10', '1.30.9'),
        equals('1.30.9'),
      );
    });
  });

  group('StoreLiveVersions', () {
    test('canSync is true when both versions are present', () {
      const v = StoreLiveVersions(iosVersion: '1.30.9', androidVersion: '1.30.9');
      expect(v.canSync, isTrue);
      expect(v.bothFailed, isFalse);
    });

    test('canSync is false when iOS is missing', () {
      const v = StoreLiveVersions(iosVersion: null, androidVersion: '1.30.9');
      expect(v.canSync, isFalse);
      expect(v.iosFailed, isTrue);
      expect(v.androidFailed, isFalse);
      expect(v.bothFailed, isFalse);
    });

    test('canSync is false when Android is missing', () {
      const v = StoreLiveVersions(iosVersion: '1.30.9', androidVersion: null);
      expect(v.canSync, isFalse);
      expect(v.iosFailed, isFalse);
      expect(v.androidFailed, isTrue);
      expect(v.bothFailed, isFalse);
    });

    test('bothFailed is true when both stores are unreachable', () {
      const v = StoreLiveVersions(iosVersion: null, androidVersion: null);
      expect(v.canSync, isFalse);
      expect(v.bothFailed, isTrue);
    });
  });
}
