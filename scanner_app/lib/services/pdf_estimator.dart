import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/crop_quad.dart';
import '../models/save_quality.dart';
import '../models/scan_document.dart';
import '../models/scan_preset.dart';
import 'image_pipeline.dart';

/// Guesses what a scan's PDF will weigh at each save quality.
///
/// A formula over pixel count and JPEG quality is wrong by a factor of two
/// between a page of text on white and a page of photographs, so this renders
/// the document's first page for real at every level — the same pipeline the
/// compression itself uses — and scales by the page count. Four renders run in
/// parallel; on the Rust core that is a fraction of a second, and the numbers
/// are ones the user can act on.
class PdfEstimator {
  const PdfEstimator._();

  /// Bytes each level would produce for the whole document, keyed by level.
  ///
  /// An empty map when there is nothing to measure.
  static Future<Map<SaveQuality, int>> estimate(ScanDocument doc) async {
    if (doc.pagePaths.isEmpty) {
      return const <SaveQuality, int>{};
    }

    final String source = doc.originalPaths.isNotEmpty
        ? doc.originalPaths.first
        : doc.pagePaths.first;
    final CropQuad crop = doc.pageCrops.isNotEmpty
        ? doc.pageCrops.first
        : CropQuad.full();
    final String preset = doc.pagePresets.isNotEmpty
        ? doc.pagePresets.first.name
        : ScanPreset.none.name;

    final List<Future<int>> jobs = <Future<int>>[
      for (final SaveQuality level in SaveQuality.values)
        compute(_pageBytes, <Object?>[
          source,
          preset,
          crop.values,
          crop.quarterTurns,
          level.maxEdge,
          level.jpegQuality,
        ]),
    ];

    final List<int> sizes = await Future.wait(jobs);
    final int pages = doc.pageCount;
    return <SaveQuality, int>{
      for (int i = 0; i < SaveQuality.values.length; i++)
        SaveQuality.values[i]: sizes[i] * pages,
    };
  }
}

/// Runs in its own isolate: one page, encoded at one level, measured.
int _pageBytes(List<Object?> args) {
  final String source = args[0]! as String;
  final ScanPreset preset = ScanPreset.fromName(args[1] as String?);
  final CropQuad crop = CropQuad.fromValues(
    (args[2]! as List<Object?>)
        .map((Object? value) => (value! as num).toDouble())
        .toList(),
    quarterTurns: args[3]! as int,
  );
  final int maxEdge = args[4]! as int;
  final int quality = args[5]! as int;

  final File file = File(source);
  if (!file.existsSync()) {
    return 0;
  }
  return ImagePipeline.processPreset(
    file.readAsBytesSync(),
    preset,
    crop: crop,
    maxEdge: maxEdge,
    quality: quality,
  ).length;
}
