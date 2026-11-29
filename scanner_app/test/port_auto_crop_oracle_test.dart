// Records auto-crop detections for the Rust port.
//
//   flutter test test/port_auto_crop_oracle_test.dart
//
// It has to run under `flutter test` rather than `dart run`: auto_crop.dart
// imports package:flutter/foundation.dart for `compute`, which needs dart:ui.
//
// The analysis resize stays in Dart (ADR-004), so the fixture is the already
// reduced RGB image `AutoCrop.detectImage` actually analyses, and the Rust port
// is given exactly that buffer.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner_app/services/auto_crop.dart';

/// A page on a desk. `page` is the quad in normalized coordinates, `paper` the
/// page colour and `desk` the surface it lies on.
img.Image scene(
  int width,
  int height,
  List<double> page,
  List<int> paper,
  List<int> desk, {
  bool woodGrain = true,
}) {
  final img.Image image = img.Image(width: width, height: height);
  // Desk, with a grain so the background is not a flat value.
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int grain = woodGrain ? (x * 3 + y * 5) % 11 - 5 : 0;
      image.setPixelRgb(
        x,
        y,
        (desk[0] + grain).clamp(0, 255),
        (desk[1] + grain).clamp(0, 255),
        (desk[2] + grain).clamp(0, 255),
      );
    }
  }
  final double x0 = page[0] * width, y0 = page[1] * height;
  final double x1 = page[2] * width, y1 = page[3] * height;
  final double x2 = page[4] * width, y2 = page[5] * height;
  final double x3 = page[6] * width, y3 = page[7] * height;
  final int minX = <double>[x0, x1, x2, x3].reduce(math.min).floor();
  final int maxX = <double>[x0, x1, x2, x3].reduce(math.max).ceil();
  final int minY = <double>[y0, y1, y2, y3].reduce(math.min).floor();
  final int maxY = <double>[y0, y1, y2, y3].reduce(math.max).ceil();

  double cross(
    double ax,
    double ay,
    double bx,
    double by,
    double px,
    double py,
  ) => (bx - ax) * (py - ay) - (by - ay) * (px - ax);

  final List<double> cx = <double>[x0, x1, x2, x3];
  final List<double> cy = <double>[y0, y1, y2, y3];
  for (int y = minY; y <= maxY; y++) {
    for (int x = minX; x <= maxX; x++) {
      if (x < 0 || y < 0 || x >= width || y >= height) {
        continue;
      }
      bool inside = true;
      for (int i = 0; i < 4; i++) {
        final int j = (i + 1) % 4;
        if (cross(cx[i], cy[i], cx[j], cy[j], x + 0.5, y + 0.5) < 0) {
          inside = false;
          break;
        }
      }
      if (!inside) {
        continue;
      }
      image.setPixelRgb(x, y, paper[0], paper[1], paper[2]);
    }
  }
  // A few text bars, so the page has holes the blur must close.
  for (int line = 0; line < 8; line++) {
    final int yy = minY + (maxY - minY) ~/ 10 + line * ((maxY - minY) ~/ 12);
    for (
      int y = yy;
      y < math.min(yy + math.max<int>(2, height ~/ 60), height);
      y++
    ) {
      for (
        int x = minX + (maxX - minX) ~/ 10;
        x < maxX - (maxX - minX) ~/ 10;
        x++
      ) {
        if (x < 0 || x >= width || y < 0 || y >= height) {
          continue;
        }
        image.setPixelRgb(x, y, 60, 60, 60);
      }
    }
  }
  return image;
}

void main() {
  test('records auto-crop cases for the Rust port', () {
    final Directory dir = Directory(
      '${Directory.current.path}${Platform.pathSeparator}rust'
      '${Platform.pathSeparator}app-cases'
      '${Platform.pathSeparator}img',
    )..createSync(recursive: true);
    final StringBuffer cases = StringBuffer();
    int count = 0;

    void record(String name, img.Image source) {
      // The same reduction detectImage does, so the fixture is what it analyses.
      img.Image image = source;
      final int longest = image.width > image.height
          ? image.width
          : image.height;
      if (longest > AutoCrop.analysisEdge) {
        image = image.width >= image.height
            ? img.copyResize(
                image,
                width: AutoCrop.analysisEdge,
                interpolation: img.Interpolation.average,
              )
            : img.copyResize(
                image,
                height: AutoCrop.analysisEdge,
                interpolation: img.Interpolation.average,
              );
      }
      final Uint8List bytes = image.toUint8List();
      if (image.rowStride != image.width * 3) {
        throw StateError('$name: rowStride ${image.rowStride} is not packed');
      }
      File('${dir.path}${Platform.pathSeparator}${name}_in.rgb')
          .writeAsBytesSync(bytes);
      final quad = AutoCrop.detectImage(image);
      cases.writeln(
        jsonEncode(<String, Object?>{
          'unit': 'auto_crop',
          'fn': 'detect',
          'args': <String, Object?>{},
          'in': 'img${Platform.pathSeparator}${name}_in.rgb',
          'in_w': image.width,
          'in_h': image.height,
          'out': quad.toJson(),
        }),
      );
      count++;
    }

    record(
      'ac_desk',
      scene(
        400,
        300,
        <double>[0.12, 0.10, 0.88, 0.10, 0.88, 0.90, 0.12, 0.90],
        <int>[236, 234, 230],
        <int>[120, 86, 54],
      ),
    );
    record(
      'ac_skew',
      scene(
        400,
        300,
        <double>[0.16, 0.08, 0.90, 0.14, 0.84, 0.92, 0.10, 0.86],
        <int>[232, 230, 226],
        <int>[110, 80, 50],
      ),
    );
    record(
      'ac_pink',
      scene(
        400,
        300,
        <double>[0.14, 0.12, 0.86, 0.12, 0.86, 0.88, 0.14, 0.88],
        <int>[236, 196, 200],
        <int>[90, 88, 86],
      ),
    );
    record(
      'ac_gold',
      scene(
        400,
        300,
        <double>[0.20, 0.16, 0.80, 0.16, 0.80, 0.84, 0.20, 0.84],
        <int>[240, 238, 234],
        <int>[196, 156, 70],
      ),
    );
    record(
      'ac_dark',
      scene(
        400,
        300,
        <double>[0.14, 0.12, 0.86, 0.12, 0.86, 0.88, 0.14, 0.88],
        <int>[70, 68, 66],
        <int>[30, 28, 26],
      ),
    );
    record(
      'ac_edge',
      scene(
        400,
        300,
        <double>[0.0, 0.02, 0.99, 0.02, 0.99, 0.98, 0.0, 0.98],
        <int>[238, 236, 232],
        <int>[120, 86, 54],
      ),
    );
    record(
      'ac_uniform',
      scene(
        400,
        300,
        <double>[0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0],
        <int>[200, 198, 196],
        <int>[200, 198, 196],
        woodGrain: false,
      ),
    );
    record(
      'ac_small',
      scene(
        40,
        30,
        <double>[0.12, 0.10, 0.88, 0.10, 0.88, 0.90, 0.12, 0.90],
        <int>[236, 234, 230],
        <int>[120, 86, 54],
      ),
    );
    record(
      'ac_tall',
      scene(
        240,
        400,
        <double>[0.14, 0.10, 0.86, 0.10, 0.86, 0.90, 0.14, 0.90],
        <int>[234, 232, 228],
        <int>[116, 84, 52],
      ),
    );

    File('${dir.parent.path}${Platform.pathSeparator}auto_crop.jsonl')
        .writeAsStringSync(cases.toString());
    // ignore: avoid_print
    print('$count auto-crop cases -> ${dir.parent.path}');
    expect(count, 9);
  });
}
