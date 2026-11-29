// Times the enhancement stages on a full-size page, so the Rust port can be
// held to the same workload.
//
//   dart run tool/bench_port.dart [repeats]
//
// Writes rust/app-cases/img/bench1200.rgb (the exact RGB8 the stages see) and
// prints the Dart times; `cargo run --release --example bench` in
// rust/scanner_core reads the same file and prints the Rust times.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:scanner_app/services/image_pipeline.dart';

/// The same synthetic "photo of a page" the oracle uses, at full size.
img.Image pagePhoto(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final double shade =
          1.0 - 0.42 * ((x / width) * 0.65 + (y / height) * 0.35);
      final int base = (236 * shade).round().clamp(0, 255);
      final int noise = (x * 7 + y * 13) % 7 - 3;
      image.setPixelRgb(
        x,
        y,
        (base * 1.03 + noise).round().clamp(0, 255),
        (base * 0.99 + noise).round().clamp(0, 255),
        (base * 0.88 + noise).round().clamp(0, 255),
      );
    }
  }
  for (int line = 0; line < 24; line++) {
    final int y0 = height ~/ 10 + line * (height ~/ 26);
    for (int y = y0; y < math.min(y0 + math.max<int>(3, height ~/ 40), height); y++) {
      for (int x = width ~/ 10; x < width * 8 ~/ 10; x++) {
        final int v = line.isEven ? 44 : 58;
        image.setPixelRgb(x, y, v, v, v);
      }
    }
  }
  for (int y = height * 3 ~/ 4; y < math.min(height * 3 ~/ 4 + height ~/ 8, height); y++) {
    for (int x = width * 7 ~/ 10; x < math.min(width * 7 ~/ 10 + width ~/ 5, width); x++) {
      image.setPixelRgb(x, y, 196, 44, 60);
    }
  }
  return image;
}

void main(List<String> args) {
  final int repeats = args.isEmpty ? 3 : int.parse(args.first);
  final img.Image image = pagePhoto(1200, 1600);
  final Uint8List bytes = image.toUint8List();
  if (image.rowStride != image.width * 3) {
    throw StateError('rowStride ${image.rowStride} is not packed');
  }

  final Directory dir = Directory(
    '${Directory.current.path}${Platform.pathSeparator}rust'
    '${Platform.pathSeparator}app-cases'
    '${Platform.pathSeparator}img',
  )..createSync(recursive: true);
  File('${dir.path}${Platform.pathSeparator}bench1200.rgb').writeAsBytesSync(bytes);
  stdout.writeln('${image.width}x${image.height}  repeats $repeats');

  void time(String label, void Function() body) {
    final List<int> runs = <int>[];
    for (int i = 0; i < repeats; i++) {
      final Stopwatch watch = Stopwatch()..start();
      body();
      watch.stop();
      runs.add(watch.elapsedMilliseconds);
    }
    stdout.writeln('  ${label.padRight(10)} ${runs.join(' / ')} ms');
  }

  // Warm-up, so the JIT is not counted.
  ImagePipeline.auto(image);

  img.Image flat = image;
  img.Image tone = image;
  time('flatten', () => flat = ImagePipeline.flattenIllumination(image));
  time('tone', () => tone = ImagePipeline.toneMap(flat, whitePoint: 236));
  time('tone+sat', () {
    tone = ImagePipeline.toneMap(flat, whitePoint: 236, saturation: 1.5);
  });
  time('sharpen', () => ImagePipeline.sharpen(tone, asymmetric: true));
  time('auto', () => ImagePipeline.auto(image));
  time('blackWhite', () => ImagePipeline.blackWhite(image));
}
