// Proves the app talks to the Rust crate, and that it gets the same pixels back.
//
//   flutter test test/rust_bridge_test.dart
//
// This is the bridge's own check: it loads the crate through the generated
// bindings (on the host, `rust/scanner_core/target/release/scanner_core.dll`)
// and compares every preset against the Dart pipeline on the same buffer. The
// recorded cases already prove the algorithm; this proves the wiring.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/models/scan_preset.dart';
import 'package:scanner_app/services/auto_crop.dart';
import 'package:scanner_app/services/image_pipeline.dart';
import 'package:scanner_app/src/rust/api.dart' as rust;
import 'package:scanner_app/src/rust/frb_generated.dart';

/// A page-like image: shadow gradient, text bars, a red block, some noise.
img.Image pagePhoto(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final double shade = 1.0 - 0.4 * ((x / width) * 0.6 + (y / height) * 0.4);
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
  for (int line = 0; line < 5; line++) {
    final int y0 = height ~/ 6 + line * (height ~/ 9);
    for (
      int y = y0;
      y < math.min(y0 + math.max<int>(2, height ~/ 40), height);
      y++
    ) {
      for (int x = width ~/ 8; x < width * 7 ~/ 8; x++) {
        image.setPixelRgb(x, y, 48, 48, 48);
      }
    }
  }
  for (int y = height * 3 ~/ 4; y < height; y++) {
    for (int x = width * 3 ~/ 4; x < width; x++) {
      image.setPixelRgb(x, y, 196, 44, 60);
    }
  }
  return image;
}

rust.Rgb toRust(img.Image image) {
  final Uint8List bytes = image.toUint8List();
  if (image.rowStride != image.width * 3) {
    throw StateError('rowStride ${image.rowStride} is not packed');
  }
  return rust.Rgb(width: image.width, height: image.height, data: bytes);
}

Uint8List dartPreset(img.Image image, ScanPreset preset) {
  return switch (preset) {
    ScanPreset.none => image.toUint8List(),
    ScanPreset.auto => ImagePipeline.auto(image).toUint8List(),
    ScanPreset.colour => ImagePipeline.colour(image).toUint8List(),
    ScanPreset.lighten => ImagePipeline.lighten(image).toUint8List(),
    ScanPreset.grayscale => ImagePipeline.gray(image).toUint8List(),
    ScanPreset.blackWhite => ImagePipeline.blackWhite(image).toUint8List(),
  };
}

void main() {
  setUpAll(() async {
    // On a host test the crate is not next to the test executable, so the
    // library is opened by path. On Android the default loader finds
    // libscanner_core.so in the APK's lib/<abi>/ without any of this.
    // The crate is a workspace member, so the artefacts land in rust/target.
    final String library = <String>[
      Directory.current.path,
      'rust',
      'target',
      'release',
      Platform.isWindows ? 'scanner_core.dll' : 'libscanner_core.so',
    ].join(Platform.pathSeparator);
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
  });

  test('the crate answers', () async {
    expect(await rust.version(), isNotEmpty);
  });

  test('every preset returns the same pixels as the Dart pipeline', () async {
    final img.Image image = pagePhoto(120, 90);
    final rust.Rgb input = toRust(image);

    for (final ScanPreset preset in ScanPreset.values) {
      final rust.Rgb got = await rust.preset(image: input, name: preset.name);
      final Uint8List want = dartPreset(image, preset);
      expect(got.width, image.width, reason: '${preset.name}: width');
      expect(got.height, image.height, reason: '${preset.name}: height');
      expect(got.data.length, want.length, reason: '${preset.name}: length');
      expect(got.data, want, reason: '${preset.name}: pixels');
    }
  });

  test('the crop followed by a preset matches processPreset', () async {
    final img.Image image = pagePhoto(160, 120);
    final CropQuad quad = CropQuad.fromValues(<double>[
      0.08,
      0.06,
      0.94,
      0.10,
      0.90,
      0.92,
      0.04,
      0.88,
    ]);
    final rust.Rgb input = toRust(image);

    for (final ScanPreset preset in <ScanPreset>[
      ScanPreset.none,
      ScanPreset.auto,
      ScanPreset.blackWhite,
    ]) {
      final rust.Rgb got = await rust.processPage(
        image: input,
        name: preset.name,
        corners: quad.values,
      );
      final img.Image rectified = ImagePipeline.cropPerspective(image, quad);
      final Uint8List want = dartPreset(rectified, preset);
      expect(got.width, rectified.width, reason: '${preset.name}: width');
      expect(got.height, rectified.height, reason: '${preset.name}: height');
      expect(got.data, want, reason: '${preset.name}: pixels');
    }
  });

  test('detectCrop finds the same quad as the Dart detector', () async {
    final img.Image scene = pagePhoto(200, 150);
    final detected = await rust.detectCrop(image: toRust(scene));
    final CropQuad want = AutoCrop.detectImage(scene);
    expect(detected.length, 8);
    for (int i = 0; i < 8; i++) {
      expect(
        detected[i],
        closeTo(want.values[i], 1e-9),
        reason: 'corner value $i',
      );
    }
  });

  test('the string helpers answer the same', () async {
    expect(await rust.safeName(raw: 'a/b:c*', fallback: 'Untitled'), 'a_b_c_');
    expect(await rust.folderDirName(name: null), 'Unsorted');
    expect(
      await rust.nameMatches(
        title: 'Kwitansi Sewa Oktober',
        query: 'okt kwitansi',
      ),
      isTrue,
    );
    expect(
      await rust.searchByName(titles: <String>['A one', 'B two'], query: 'two'),
      <String>['B two'],
    );
  });
}
