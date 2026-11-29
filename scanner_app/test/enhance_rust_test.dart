import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/models/scan_preset.dart';
import 'package:scanner_app/services/enhance_service.dart';
import 'package:scanner_app/services/image_pipeline.dart';

/// Proves the app path — not just the crate — goes through Rust: the isolate
/// loads the library, the pixel stage runs in Rust, and the file that lands on
/// disk is byte-identical to the Dart pipeline's.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late String library;
  late Uint8List capture;

  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('tora_enhance_');
    library = <String>[
      Directory.current.path,
      'rust',
      'target',
      'release',
      Platform.isWindows ? 'scanner_core.dll' : 'libscanner_core.so',
    ].join(Platform.pathSeparator);
    capture = _page(1200, 1600);
  });

  tearDownAll(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test('the crate is found from inside the compute isolate', () async {
    expect(File(library).existsSync(), isTrue, reason: 'build the crate first');

    final String source = '${tmp.path}/probe.jpg';
    await File(source).writeAsBytes(capture);

    final String engine = await EnhanceService.applyAndReportEngine(
      sourcePath: source,
      outputPath: '${tmp.path}/probe-out.jpg',
      preset: ScanPreset.auto,
      crop: CropQuad.full(),
      rustLibraryPath: library,
    );

    expect(engine, 'rust');
  });

  for (final ScanPreset preset in <ScanPreset>[
    ScanPreset.none,
    ScanPreset.auto,
    ScanPreset.colour,
    ScanPreset.lighten,
    ScanPreset.grayscale,
    ScanPreset.blackWhite,
  ]) {
    test('a saved page keeps the pixels of ${preset.name}', () async {
      final String source = '${tmp.path}/${preset.name}.jpg';
      await File(source).writeAsBytes(capture);
      final String out = '${tmp.path}/${preset.name}-out.jpg';

      await EnhanceService.apply(
        sourcePath: source,
        outputPath: out,
        preset: preset,
        crop: CropQuad.full(),
        rustLibraryPath: library,
      );

      final Uint8List written = await File(out).readAsBytes();
      final Uint8List reference = ImagePipeline.processPreset(
        capture,
        preset,
        crop: CropQuad.full(),
      );
      expect(written, reference, reason: 'preset ${preset.name}');
    });
  }

  test('a crop and a quarter turn survive the round trip', () async {
    final CropQuad crop = CropQuad.fromValues(<double>[
      0.08,
      0.06,
      0.93,
      0.04,
      0.95,
      0.94,
      0.06,
      0.96,
    ], quarterTurns: 1);
    final String source = '${tmp.path}/crop.jpg';
    await File(source).writeAsBytes(capture);
    final String out = '${tmp.path}/crop-out.jpg';

    final String engine = await EnhanceService.applyAndReportEngine(
      sourcePath: source,
      outputPath: out,
      preset: ScanPreset.auto,
      crop: crop,
      rustLibraryPath: library,
    );
    expect(engine, 'rust');

    final Uint8List written = await File(out).readAsBytes();
    final Uint8List reference = ImagePipeline.processPreset(
      capture,
      ScanPreset.auto,
      crop: crop,
    );
    expect(written, reference);
  });

  test('the thumbnail cap is honoured', () async {
    final String source = '${tmp.path}/thumb.jpg';
    await File(source).writeAsBytes(capture);
    final String out = '${tmp.path}/thumb-out.jpg';

    await EnhanceService.apply(
      sourcePath: source,
      outputPath: out,
      preset: ScanPreset.auto,
      crop: CropQuad.full(),
      maxEdge: 320,
      rustLibraryPath: library,
    );

    final img.Image thumb = img.decodeJpg(await File(out).readAsBytes())!;
    expect(thumb.height, 320);
  });
}

/// A synthetic page: paper white, a shaded top edge, and blocks of ink so the
/// tonal passes have something to bite on.
Uint8List _page(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    final int shade = 246 - ((y * 18) ~/ height);
    for (int x = 0; x < width; x++) {
      image.setPixelRgb(x, y, shade, shade, shade - 2);
    }
  }
  final int margin = width ~/ 10;
  for (int line = 0; line < 24; line++) {
    final int top = margin + line * ((height - margin * 2) ~/ 26);
    final int right = margin + ((line % 5) + 4) * ((width - margin * 2) ~/ 10);
    for (int y = top; y < top + 18 && y < height; y++) {
      for (int x = margin; x < right && x < width; x++) {
        image.setPixelRgb(x, y, 32, 30, 34);
      }
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 92));
}
