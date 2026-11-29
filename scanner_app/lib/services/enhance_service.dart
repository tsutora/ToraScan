import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:image/image.dart' as img;

import '../models/crop_quad.dart';
import '../models/scan_preset.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import 'image_pipeline.dart';

/// Runs the enhancement off the UI thread and writes the result to disk.
///
/// Both the crop and the preset are applied to the *original* capture, so
/// switching presets or re-cropping a page never compounds compression or
/// sharpening artefacts.
///
/// The tonal work is done by the Rust core (`rust/scanner_core`). Dart keeps
/// the codec — decode, orientation, resize, quarter turn, JPEG encode — because
/// no two JPEG implementations produce identical bytes (ADR-004). If the crate
/// cannot be reached the Dart pipeline runs instead; `test/rust_bridge_test.dart`
/// and the recorded cases prove the two produce the same pixels.
class EnhanceService {
  const EnhanceService._();

  /// [maxEdge] caps the long side of the output. The scanner uses a small cap
  /// for the live thumbnails and the default for the pages that get saved.
  static Future<void> apply({
    required String sourcePath,
    required String outputPath,
    required ScanPreset preset,
    CropQuad? crop,
    int maxEdge = ImagePipeline.maxDimension,
    int quality = ImagePipeline.jpegQuality,
    @visibleForTesting String? rustLibraryPath,
  }) async {
    await applyAndReportEngine(
      sourcePath: sourcePath,
      outputPath: outputPath,
      preset: preset,
      crop: crop,
      maxEdge: maxEdge,
      quality: quality,
      rustLibraryPath: rustLibraryPath,
    );
  }

  /// [apply] that also names the engine that produced the file: `rust` when the
  /// crate answered, `dart` when it fell back. Tests use it so a fallback can
  /// never pass as a working bridge.
  @visibleForTesting
  static Future<String> applyAndReportEngine({
    required String sourcePath,
    required String outputPath,
    required ScanPreset preset,
    CropQuad? crop,
    int maxEdge = ImagePipeline.maxDimension,
    int quality = ImagePipeline.jpegQuality,
    String? rustLibraryPath,
  }) {
    final CropQuad quad = crop ?? CropQuad.full();
    return compute(_enhanceIsolate, <Object?>[
      sourcePath,
      outputPath,
      preset.name,
      quad.values,
      quad.quarterTurns,
      maxEdge,
      quality,
      rustLibraryPath,
    ]);
  }
}

Future<String> _enhanceIsolate(List<Object?> args) async {
  final String source = args[0]! as String;
  final String output = args[1]! as String;
  final ScanPreset preset = ScanPreset.fromName(args[2] as String?);
  final List<double> quadValues = (args[3]! as List<Object?>)
      .map((Object? e) => (e! as num).toDouble())
      .toList();
  final CropQuad crop = CropQuad.fromValues(
    quadValues,
    quarterTurns: args[4]! as int,
  );
  final int maxEdge = (args[5]! as int);
  final int quality = args.length > 6
      ? (args[6]! as int)
      : ImagePipeline.jpegQuality;
  final String? libraryPath = args.length > 7 ? args[7] as String? : null;

  final Uint8List bytes = await File(source).readAsBytes();
  final Stopwatch watch = Stopwatch()..start();

  Uint8List processed;
  String engine = 'rust';
  try {
    processed = await _withRustCore(
      bytes,
      preset: preset,
      crop: crop,
      maxEdge: maxEdge,
      quality: quality,
      libraryPath: libraryPath,
    );
  } catch (error) {
    // The Dart pipeline is the reference implementation: the recorded cases
    // were made from it, so falling back cannot change what a page looks like.
    engine = 'dart';
    if (kDebugMode || kProfileMode) {
      debugPrint('TORA  rust core fallback (${preset.name}): $error');
    }
    processed = ImagePipeline.processPreset(
      bytes,
      preset,
      crop: crop,
      maxEdge: maxEdge,
      quality: quality,
    );
  }
  watch.stop();
  if (kDebugMode || kProfileMode) {
    debugPrint(
      'TORA  enhance ${preset.name} ${watch.elapsedMilliseconds} ms '
      '(${maxEdge}px)',
    );
  }

  final File file = File(output);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(processed, flush: true);
  return engine;
}

/// Decode and prepare in Dart, rectify and enhance in Rust, encode in Dart.
Future<Uint8List> _withRustCore(
  Uint8List bytes, {
  required ScanPreset preset,
  required CropQuad crop,
  required int maxEdge,
  required int quality,
  required String? libraryPath,
}) async {
  // Every isolate that calls the crate has to initialise it itself. On Android
  // the default loader finds libscanner_core.so inside the APK; a host test
  // passes the built library's path, because it is not next to the executable.
  await RustLib.init(
    externalLibrary: libraryPath == null
        ? null
        : ExternalLibrary.open(libraryPath),
  );

  final img.Image prepared = ImagePipeline.asRgb8(
    ImagePipeline.prepareForPreset(bytes, crop: crop, maxEdge: maxEdge),
  );
  if (prepared.rowStride != prepared.width * 3) {
    throw StateError('rowStride ${prepared.rowStride} is not packed');
  }

  final rust.Rgb out = await rust.processPage(
    image: rust.Rgb(
      width: prepared.width,
      height: prepared.height,
      data: prepared.toUint8List(),
    ),
    name: preset.name,
    corners: crop.values,
  );

  final img.Image page = img.Image.fromBytes(
    width: out.width,
    height: out.height,
    bytes: out.data.buffer,
    bytesOffset: out.data.offsetInBytes,
    numChannels: 3,
  );
  return ImagePipeline.encodePage(page, quality);
}
