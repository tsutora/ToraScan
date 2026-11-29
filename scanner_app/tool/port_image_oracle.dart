// Records the image pipeline's pixel passes for the Rust port.
//
//   dart run tool/port_image_oracle.dart
//
// Writes rust/app-cases/img/<name>.rgb (the exact RGB8 input the Dart pass
// received) and <name>__<fn>.rgb (the exact RGB8 buffer it returned), plus one
// line per case in rust/app-cases/image_pipeline.jsonl.
//
// The comparison is byte-for-byte: no codec is involved, so a difference is a
// difference in the pass itself (ADR-004).
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/services/image_pipeline.dart';

/// Deterministic xorshift32, so a rerun produces the same fixtures.
class Rng {
  Rng(this._s);
  int _s;
  int next() {
    _s ^= (_s << 13) & 0xFFFFFFFF;
    _s ^= _s >>> 17;
    _s ^= (_s << 5) & 0xFFFFFFFF;
    _s &= 0xFFFFFFFF;
    return _s;
  }

  double unit() => next() / 0x100000000;
  int range(int n) => next() % n;
}

/// A page photographed badly: warm cast, a shadow falling across it, text-like
/// bars, a colour block, and sensor noise. Mirrors tool/preview.dart.
img.Image pagePhoto(int width, int height, Rng rng) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final double shade =
          1.0 - 0.42 * ((x / width) * 0.65 + (y / height) * 0.35);
      final int base = (236 * shade).round().clamp(0, 255);
      final int noise = rng.range(7) - 3;
      image.setPixelRgb(
        x,
        y,
        (base * 1.03 + noise).round().clamp(0, 255),
        (base * 0.99 + noise).round().clamp(0, 255),
        (base * 0.88 + noise).round().clamp(0, 255),
      );
    }
  }
  // Title and body text: dark bars with soft edges.
  void bar(int x0, int y0, int w, int h, int value) {
    for (int y = y0; y < math.min(y0 + h, height); y++) {
      for (int x = x0; x < math.min(x0 + w, width); x++) {
        final int v = value.clamp(0, 255);
        image.setPixelRgb(x, y, v, v, v);
      }
    }
  }

  final int title = math.max<int>(3, height ~/ 22);
  final int line1 = math.max<int>(2, height ~/ 40);
  final int line2 = math.max<int>(2, height ~/ 44);
  bar(width ~/ 10, height ~/ 10, width * 3 ~/ 5, title, 32);
  for (int line = 0; line < 6; line++) {
    final int y = height ~/ 4 + line * (height ~/ 12);
    bar(width ~/ 10, y, width * 4 ~/ 5, line1, 48);
    bar(width ~/ 10, y + line1 + 2, width * 3 ~/ 5, line2, 60);
  }
  // A red stamp, and a blue block, so chroma handling is exercised.
  bar(width * 7 ~/ 10, height * 3 ~/ 4, width ~/ 5, height ~/ 8, 0);
  for (int y = height * 3 ~/ 4; y < math.min(height * 3 ~/ 4 + height ~/ 8, height); y++) {
    for (int x = width * 7 ~/ 10; x < math.min(width * 7 ~/ 10 + width ~/ 5, width); x++) {
      image.setPixelRgb(x, y, 196, 44, 60);
    }
  }
  for (int y = height ~/ 20; y < math.min(height ~/ 20 + height ~/ 10, height); y++) {
    for (int x = width * 3 ~/ 4; x < math.min(width * 3 ~/ 4 + width ~/ 5, width); x++) {
      image.setPixelRgb(x, y, 40, 70, 150);
    }
  }
  return image;
}

img.Image flatGrey(int width, int height, Rng rng) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int v = (212 + rng.range(9) - 4).clamp(0, 255);
      image.setPixelRgb(x, y, v, v, v);
    }
  }
  return image;
}

img.Image colourBlocks(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  const List<List<int>> palette = <List<int>>[
    <int>[232, 226, 214],
    <int>[196, 44, 60],
    <int>[40, 70, 150],
    <int>[70, 130, 70],
    <int>[240, 200, 60],
    <int>[120, 90, 160],
  ];
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int cell = ((x * 6) ~/ width + (y * 6) ~/ height) % palette.length;
      final List<int> c = palette[cell];
      image.setPixelRgb(x, y, c[0], c[1], c[2]);
    }
  }
  return image;
}

img.Image gradient(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int v = (255 * x ~/ math.max(1, width - 1));
      image.setPixelRgb(x, y, v, (v * 0.94).round(), (v * 0.82).round());
    }
  }
  return image;
}

img.Image noiseOnly(int width, int height, Rng rng) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      image.setPixelRgb(x, y, rng.range(256), rng.range(256), rng.range(256));
    }
  }
  return image;
}

class Recorder {
  Recorder(this.dir);

  final Directory dir;
  final StringBuffer _cases = StringBuffer();
  int count = 0;

  String _write(String name, img.Image image) {
    final Uint8List bytes = image.toUint8List();
    if (image.rowStride != image.width * 3) {
      throw StateError('$name: rowStride ${image.rowStride} is not packed');
    }
    final String file = 'img${Platform.pathSeparator}$name.rgb';
    File('${dir.path}${Platform.pathSeparator}$name.rgb').writeAsBytesSync(bytes);
    return file;
  }

  void record(
    String name,
    img.Image source,
    String fn,
    Map<String, Object?> args,
    img.Image Function(img.Image) body,
  ) {
    final String input = _write('${name}_in', source);
    final img.Image out = body(source);
    final String output = _write('${name}__$fn', out);
    _cases.writeln(jsonEncode(<String, Object?>{
      'unit': 'image_pipeline',
      'fn': fn,
      'args': args,
      'in': input,
      'in_w': source.width,
      'in_h': source.height,
      'out': output,
      'out_w': out.width,
      'out_h': out.height,
    }));
    count++;
  }

  void flush() {
    File('${dir.parent.path}${Platform.pathSeparator}image_pipeline.jsonl')
        .writeAsStringSync(_cases.toString());
  }
}

void main() {
  final Rng rng = Rng(0x1A4A6E);
  final Directory dir = Directory(
    '${Directory.current.path}${Platform.pathSeparator}rust'
    '${Platform.pathSeparator}app-cases'
    '${Platform.pathSeparator}img',
  )..createSync(recursive: true);
  final Recorder rec = Recorder(dir);

  final Map<String, img.Image> images = <String, img.Image>{
    'page240': pagePhoto(240, 320, rng),
    'page128': pagePhoto(128, 96, rng),
    'flat96': flatGrey(96, 64, rng),
    'colour120': colourBlocks(120, 90),
    'grad200': gradient(200, 50),
    'noise64': noiseOnly(64, 64, rng),
    'tiny40': pagePhoto(40, 30, rng),
  };

  final List<CropQuad> quads = <CropQuad>[
    CropQuad.full(),
    CropQuad.fromValues(<double>[0.05, 0.06, 0.94, 0.04, 0.96, 0.93, 0.03, 0.95]),
    CropQuad.fromValues(<double>[0.10, 0.20, 0.80, 0.10, 0.90, 0.70, 0.20, 0.85]),
    CropQuad.fromValues(<double>[0.02, 0.02, 0.98, 0.10, 0.92, 0.96, 0.06, 0.88]),
  ];

  for (final MapEntry<String, img.Image> e in images.entries) {
    final String name = e.key;
    final img.Image src = e.value;

    rec.record(name, src, 'sharpen_default', <String, Object?>{'amount': 0.45, 'asymmetric': false},
        (img.Image i) => ImagePipeline.sharpen(i));
    rec.record(name, src, 'sharpen_asymmetric', <String, Object?>{'amount': 0.45, 'asymmetric': true},
        (img.Image i) => ImagePipeline.sharpen(i, asymmetric: true));
    rec.record(name, src, 'sharpen_light', <String, Object?>{'amount': 0.3, 'asymmetric': false},
        (img.Image i) => ImagePipeline.sharpen(i, amount: 0.3));
    rec.record(name, src, 'sharpen_zero', <String, Object?>{'amount': 0.0, 'asymmetric': false},
        (img.Image i) => ImagePipeline.sharpen(i, amount: 0));

    rec.record(name, src, 'vibrance_21', <String, Object?>{'strength': 2.1},
        (img.Image i) => ImagePipeline.vibrance(i));
    rec.record(name, src, 'vibrance_20', <String, Object?>{'strength': 2.0},
        (img.Image i) => ImagePipeline.vibrance(i, strength: 2.0));

    rec.record(name, src, 'tone_map_default', <String, Object?>{
      'whitePoint': 236.0,
      'inkPercentile': 1.0,
      'strength': 0.4,
      'brightness': 1.0,
      'saturation': 1.0,
    }, (img.Image i) => ImagePipeline.toneMap(i));
    rec.record(name, src, 'tone_map_lighten', <String, Object?>{
      'whitePoint': 246.0,
      'inkPercentile': 3.0,
      'strength': 0.4,
      'brightness': 1.04,
      'saturation': 1.0,
    }, (img.Image i) => ImagePipeline.toneMap(i, whitePoint: 246, inkPercentile: 3, brightness: 1.04));
    rec.record(name, src, 'tone_map_auto', <String, Object?>{
      'whitePoint': 236.0,
      'inkPercentile': 1.0,
      'strength': 0.4,
      'brightness': 1.0,
      'saturation': 1.5,
    }, (img.Image i) => ImagePipeline.toneMap(i, saturation: 1.5));

    rec.record(name, src, 'flatten', <String, Object?>{
      'scale': 16,
      'spread': 2,
      'smooth': 2,
      'keepChroma': false,
    }, (img.Image i) => ImagePipeline.flattenIllumination(i));
    rec.record(name, src, 'flatten_keep_chroma', <String, Object?>{
      'scale': 16,
      'spread': 2,
      'smooth': 2,
      'keepChroma': true,
    }, (img.Image i) => ImagePipeline.flattenIllumination(i, keepChroma: true));
    rec.record(name, src, 'flatten_wide', <String, Object?>{
      'scale': 8,
      'spread': 3,
      'smooth': 1,
      'keepChroma': false,
    }, (img.Image i) => ImagePipeline.flattenIllumination(i, scale: 8, spread: 3, smooth: 1));

    rec.record(name, src, 'black_white', <String, Object?>{}, (img.Image i) => ImagePipeline.blackWhite(i));
    rec.record(name, src, 'gray', <String, Object?>{}, (img.Image i) => ImagePipeline.gray(i));
    rec.record(name, src, 'lighten', <String, Object?>{}, (img.Image i) => ImagePipeline.lighten(i));
    rec.record(name, src, 'auto', <String, Object?>{}, (img.Image i) => ImagePipeline.auto(i));
    rec.record(name, src, 'colour', <String, Object?>{}, (img.Image i) => ImagePipeline.colour(i));
    rec.record(name, src, 'white_balance', <String, Object?>{'strength': 0.4},
        (img.Image i) => ImagePipeline.whiteBalance(i));
    rec.record(name, src, 'stretch_ink', <String, Object?>{
      'whitePoint': 236.0,
      'inkPercentile': 1.0,
    }, (img.Image i) => ImagePipeline.stretchInk(i));

    for (int q = 0; q < quads.length; q++) {
      rec.record(name, src, 'crop_$q', <String, Object?>{'v': quads[q].values, 'r': quads[q].quarterTurns},
          (img.Image i) => ImagePipeline.cropPerspective(i, quads[q]));
    }
  }

  rec.flush();
  stdout.writeln('${rec.count} image cases -> ${dir.parent.path}');
}
