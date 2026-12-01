import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path_provider/path_provider.dart';

class ExpenseReceiptImageException implements Exception {
  const ExpenseReceiptImageException();

  @override
  String toString() =>
      'Ce justificatif ne peut pas être ajouté. Choisissez une image qui peut '
      'être convertie en JPEG de moins de 10 Mo.';
}

typedef ExpenseJpegCompressor = Future<Uint8List?> Function(
  Uint8List bytes,
  int width,
  int height,
  int quality,
);

class ExpenseReceiptImage {
  const ExpenseReceiptImage({
    ExpenseJpegCompressor compress = _compressJpeg,
    Future<Directory> Function() temporaryDirectory = getTemporaryDirectory,
  })  : _compress = compress,
        _temporaryDirectory = temporaryDirectory;

  final ExpenseJpegCompressor _compress;
  final Future<Directory> Function() _temporaryDirectory;
  static const _maxSide = 1800;
  static const _targetBytes = 500 * 1024;
  // Match isValidDocumentSize in storage.rules (strictly less than 10 MiB).
  static const maxBytes = 10 * 1024 * 1024;

  Future<XFile> prepare(XFile file) async {
    if (kIsWeb) return file;

    try {
      final original = await file.readAsBytes();
      var size = await _dimensions(original);
      final originalAllowed = _hasJpegHeader(original) &&
          size != null &&
          original.length < maxBytes;
      try {
        if (size == null && !_hasJpegHeader(original)) {
          // Native photo codecs can decode formats that Flutter may not, such as HEIC.
          final probe = await _compress(original, _maxSide, _maxSide, 80);
          if (probe != null && _hasJpegHeader(probe)) {
            size = await _dimensions(probe);
          }
        }
        if (size == null) throw const ExpenseReceiptImageException();
        final scale = math.min(1.0, _maxSide / math.max(size.$1, size.$2));
        final width = math.max(1, (size.$1 * scale).floor());
        final height = math.max(1, (size.$2 * scale).floor());
        Uint8List? best;
        for (final quality in [80, 70, 60]) {
          final candidate = await _compress(original, width, height, quality);
          if (candidate == null ||
              !_hasJpegHeader(candidate) ||
              candidate.length >= maxBytes ||
              // HEIC is often smaller than its JPEG: only a JPEG can fall back.
              (_hasJpegHeader(original) &&
                  candidate.length > original.length)) {
            continue;
          }
          final output = await _dimensions(candidate);
          if (output == null || !_fits(output, width, height)) {
            continue;
          }
          if (best == null || candidate.length < best.length) best = candidate;
          if (candidate.length <= _targetBytes) break;
        }
        if (best != null) {
          final temp = await _temporaryDirectory();
          final directory = await temp.createTemp('expense_receipt_');
          final name = directory.path.split(Platform.pathSeparator).last;
          final target =
              await File('${directory.path}/$name.jpg').writeAsBytes(best);
          return XFile(target.path, mimeType: 'image/jpeg');
        }
      } catch (_) {
        // A validated JPEG original can still be sent if compression fails.
      }
      if (originalAllowed) return file;
    } catch (_) {
      // Present a single actionable error for unreadable source files.
    }
    throw const ExpenseReceiptImageException();
  }

  static Future<bool> isUploadableJpeg(XFile file) async {
    final length = await file.length();
    return length >= 3 &&
        length < maxBytes &&
        _hasJpegHeader(await file.openRead(0, 3).first);
  }

  static bool _fits((int, int) output, int width, int height) {
    final longSide = math.max(output.$1, output.$2);
    final shortSide = math.min(output.$1, output.$2);
    final targetLong = math.max(width, height);
    final targetShort = math.min(width, height);
    return longSide <= targetLong &&
        shortSide <= targetShort &&
        (shortSide - longSide * targetShort / targetLong).abs() <= 1;
  }

  static bool _hasJpegHeader(Uint8List bytes) =>
      bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff;

  static Future<(int, int)?> _dimensions(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        return (descriptor.width, descriptor.height);
      } finally {
        descriptor.dispose();
      }
    } catch (_) {
      return null;
    } finally {
      buffer.dispose();
    }
  }

  static Future<Uint8List> _compressJpeg(
    Uint8List bytes,
    int width,
    int height,
    int quality,
  ) =>
      FlutterImageCompress.compressWithList(
        bytes,
        minWidth: width,
        minHeight: height,
        quality: quality,
        format: CompressFormat.jpeg,
      );
}
