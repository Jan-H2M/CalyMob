import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:calymob/services/expense_receipt_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart' show XFile;

const _jpegPath = 'assets/images/logo-horizontal.jpg';

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xFF123456), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Uint8List jpeg;
  late Directory temp;
  setUp(() async {
    jpeg = await File(_jpegPath).readAsBytes();
    temp = await Directory.systemTemp.createTemp('expense_receipt_test_');
  });
  tearDown(() async => temp.delete(recursive: true));

  Uint8List paddedJpeg(int size) =>
      Uint8List(size)..setRange(0, jpeg.length, jpeg);

  test('preserves portrait aspect ratio and does not upscale small images',
      () async {
    final sizes = <(int, int)>[];
    final helper =
        ExpenseReceiptImage(compress: (bytes, width, height, quality) async {
      sizes.add((width, height));
      return null;
    });
    for (final (width, height) in [(1200, 2400), (2400, 1200), (320, 640)]) {
      await expectLater(
        helper.prepare(
            XFile.fromData(await _png(width, height), path: 'image.png')),
        throwsA(isA<ExpenseReceiptImageException>()),
      );
    }
    expect(sizes.toSet(), {(900, 1800), (1800, 900), (320, 640)});
  });

  test('targets 500 KiB, stops at quality 60, and writes unique JPEG paths',
      () async {
    final qualities = <int>[];
    final helper = ExpenseReceiptImage(
      compress: (bytes, width, height, quality) async {
        qualities.add(quality);
        return paddedJpeg((quality == 60 ? 490 : 560) * 1024);
      },
      temporaryDirectory: () async => temp,
    );
    final source = XFile.fromData(paddedJpeg(600 * 1024), path: 'source.jpg');
    final first = await helper.prepare(source);
    final second = await helper.prepare(source);
    expect(qualities, [80, 70, 60, 80, 70, 60]);
    expect(await first.length(), 490 * 1024);
    expect(await ExpenseReceiptImage.isUploadableJpeg(first), isTrue);
    expect(first.path, endsWith('.jpg'));
    expect(first.name, isNot(second.name));
  });

  test('uses originals only for valid JPEGs strictly below the storage limit',
      () async {
    final original = XFile.fromData(jpeg, path: 'original.dat');
    final larger = ExpenseReceiptImage(
      compress: (_, __, ___, ____) async => paddedJpeg(jpeg.length + 1),
    );
    expect(await larger.prepare(original), same(original));

    final broken = ExpenseReceiptImage(
      compress: (_, __, ___, ____) async =>
          throw StateError('compression failed'),
    );
    expect(await broken.prepare(original), same(original));

    final tooLarge = XFile.fromData(
      paddedJpeg(ExpenseReceiptImage.maxBytes),
      path: 'too-large.jpg',
    );
    final disguisedPng = XFile.fromData(await _png(32, 64), path: 'fake.jpg');
    for (final invalid in [tooLarge, disguisedPng]) {
      await expectLater(broken.prepare(invalid),
          throwsA(isA<ExpenseReceiptImageException>()));
      expect(await ExpenseReceiptImage.isUploadableJpeg(invalid), isFalse);
    }
  });
}
