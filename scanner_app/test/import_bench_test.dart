import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:scanner_app/services/document_import.dart';
import 'package:scanner_app/services/scan_processor.dart';

/// Times the PDF import per page: the old shape (throwaway JPEG, then decode it
/// again in `ScanProcessor.prepare`) against the current one (one build per
/// page), and sequential against three pages in flight.
///
/// Not a pass/fail benchmark — it prints numbers and asserts the output is
/// still a correct page. Run with `flutter test test/import_bench_test.dart`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 200 dpi on A4, which is what the platform renderer hands over.
  const int width = 1654;
  const int height = 2339;

  late Uint8List rgba;
  late Directory tmp;

  setUpAll(() async {
    rgba = _pageRgba(width, height);
    tmp = await Directory.systemTemp.createTemp('tora_import_bench_');
  });

  tearDownAll(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  int median(List<int> values) {
    final List<int> sorted = <int>[...values]..sort();
    return sorted[sorted.length ~/ 2];
  }

  test('one page: old shape against the fused build', () async {
    // Warm up both paths so JIT and file caches are not part of the median.
    await _oldPath(rgba, width, height, '${tmp.path}/warm.jpg');
    await DocumentImport.buildPage(
      rawPath: '${tmp.path}/warm-raw.jpg',
      thumbPath: '${tmp.path}/warm-thumb.jpg',
      width: width,
      height: height,
      pixels: rgba,
    );

    final List<int> oldTimes = <int>[];
    final List<int> newTimes = <int>[];
    for (int run = 0; run < 3; run++) {
      final Stopwatch wall = Stopwatch()..start();
      await _oldPath(rgba, width, height, '${tmp.path}/old_$run.jpg');
      oldTimes.add(wall.elapsedMilliseconds);

      wall.reset();
      await DocumentImport.buildPage(
        rawPath: '${tmp.path}/new_raw_$run.jpg',
        thumbPath: '${tmp.path}/new_thumb_$run.jpg',
        width: width,
        height: height,
        pixels: rgba,
      );
      newTimes.add(wall.elapsedMilliseconds);
    }

    final int oldMs = median(oldTimes);
    final int newMs = median(newTimes);
    debugPrint(
      'BENCH one page  old $oldMs ms  new $newMs ms  '
      '(${oldTimes.join('/')} vs ${newTimes.join('/')})',
    );

    // The page has to still be right: same size, real JPEG, preview at 420.
    final img.Image raw = img.decodeJpg(
      await File('${tmp.path}/new_raw_0.jpg').readAsBytes(),
    )!;
    expect(raw.width, width);
    expect(raw.height, height);
    final img.Image thumb = img.decodeJpg(
      await File('${tmp.path}/new_thumb_0.jpg').readAsBytes(),
    )!;
    expect(thumb.height, ScanProcessor.thumbEdge);
  });

  test('six pages: sequential against three in flight', () async {
    Future<void> sequential() async {
      for (int i = 0; i < 6; i++) {
        await DocumentImport.buildPage(
          rawPath: '${tmp.path}/seq_raw_$i.jpg',
          thumbPath: '${tmp.path}/seq_thumb_$i.jpg',
          width: width,
          height: height,
          pixels: rgba,
        );
      }
    }

    Future<void> pooled() async {
      final List<Future<void>> inFlight = <Future<void>>[];
      for (int i = 0; i < 6; i++) {
        inFlight.add(
          DocumentImport.buildPage(
            rawPath: '${tmp.path}/pool_raw_$i.jpg',
            thumbPath: '${tmp.path}/pool_thumb_$i.jpg',
            width: width,
            height: height,
            pixels: rgba,
          ),
        );
        if (inFlight.length >= DocumentImport.parallelPages) {
          await inFlight.removeAt(0);
        }
      }
      await Future.wait(inFlight);
    }

    await sequential();
    await pooled();

    final Stopwatch wall = Stopwatch()..start();
    await sequential();
    final int seqMs = wall.elapsedMilliseconds;

    wall.reset();
    await pooled();
    final int poolMs = wall.elapsedMilliseconds;

    debugPrint(
      'BENCH six pages  sequential $seqMs ms  '
      '${DocumentImport.parallelPages} in flight $poolMs ms',
    );
    expect(poolMs, greaterThan(0));
  });
}

/// The old import shape, kept here as the thing being measured.
Future<void> _oldPath(
  Uint8List pixels,
  int width,
  int height,
  String scratch,
) async {
  final img.Image rgba = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: pixels.buffer,
    bytesOffset: pixels.offsetInBytes,
    format: img.Format.uint8,
    numChannels: 4,
  );
  final img.Image paper = img.Image(
    width: width,
    height: height,
    format: img.Format.uint8,
    numChannels: 3,
  );
  img.fill(paper, color: img.ColorRgb8(255, 255, 255));
  final img.Image page = img.compositeImage(paper, rgba);
  await File(scratch)
      .writeAsBytes(img.encodeJpg(page, quality: 92), flush: true);

  await ScanProcessor.prepare(
    sourcePath: scratch,
    rawPath: '$scratch.raw.jpg',
    thumbPath: '$scratch.thumb.jpg',
    detectCrop: false,
  );
}

/// A page of text on paper: white ground, shaded margin, ink lines, and a
/// transparent band so the alpha path is exercised.
Uint8List _pageRgba(int width, int height) {
  final Uint8List out = Uint8List(width * height * 4);
  int i = 0;
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final bool ink =
          (y % 46) < 9 && x > width ~/ 10 && x < width - width ~/ 10;
      final int shade = ink ? 30 : 250 - ((y * 12) ~/ height);
      out[i] = shade;
      out[i + 1] = shade;
      out[i + 2] = ink ? 34 : shade - 2;
      // A transparent strip down the middle exercises the blend on white.
      out[i + 3] = (x > width ~/ 2 - 40 && x < width ~/ 2 + 40) ? 0 : 255;
      i += 4;
    }
  }
  return out;
}
