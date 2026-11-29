import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:printing/printing.dart';

import '../models/crop_quad.dart';
import '../models/scan_capture.dart';
import 'image_pipeline.dart';
import 'scan_processor.dart';

/// Imports documents the user already has: images from the gallery and pages
/// from a PDF.
///
/// A PDF page is turned straight into the capture the rest of the app expects:
/// the RGBA the platform renderer hands over becomes an RGB JPEG at the size
/// the pipeline renders at, plus the small preview. That keeps one pipeline for
/// every page instead of a second, PDF-shaped one.
///
/// It used to write a throwaway JPEG first and then decode it again in
/// `ScanProcessor.prepare`, which meant two full JPEG encodes and one decode
/// per page, one page at a time. The page is now built once, and three pages
/// are in flight at a time while the platform renderer keeps producing them.
class DocumentImport {
  const DocumentImport._();

  /// Long side the platform PDF renderer aims for. 200 dpi on A4 is 2339 px,
  /// just under the size the image pipeline keeps, so a text page stays crisp
  /// without producing a 12 MP intermediate.
  static const double pdfDpi = 200;

  /// Pages encoded at once. Each page is a multi-megabyte buffer and a full
  /// JPEG encode, so this is memory-bandwidth bound: three workers keep the
  /// cores busy without asking a mid-range phone for more memory than it has.
  static const int parallelPages = 3;

  /// Asks for a PDF and returns its path, or null when the user backs out.
  ///
  /// The Android plugin copies the chosen file into the app's cache and hands
  /// back a real path, so the PDF is readable without any storage permission
  /// and stays readable after the picker closes.
  static Future<String?> pickPdf() async {
    final PlatformFile? file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: <String>['pdf'],
    );
    final String? path = file?.path;
    if (path == null || path.isEmpty) {
      return null;
    }
    return path;
  }

  /// Renders every page of [pdfPath] into [sessionDir] and returns the captures
  /// in page order.
  ///
  /// [onPage] is called with the 1-based page number each time one is finished.
  /// Pages finish out of order, so treat it as a count, not a page number.
  static Future<List<ScanCapture>> importPdf(
    String pdfPath,
    Directory sessionDir, {
    void Function(int done)? onPage,
    bool withThumbnail = true,
  }) async {
    final Uint8List bytes = await File(pdfPath).readAsBytes();
    final String sep = Platform.pathSeparator;
    await sessionDir.create(recursive: true);

    final List<ScanCapture> captures = <ScanCapture>[];
    final List<Future<void>> inFlight = <Future<void>>[];

    await for (final PdfRaster raster in Printing.raster(bytes, dpi: pdfDpi)) {
      final int index = captures.length;
      // Placeholder holds the slot so page order survives out-of-order work.
      captures.add(
        ScanCapture(rawPath: '', thumbPath: '', quad: CropQuad.full()),
      );
      final String stamp = (index + 1).toString().padLeft(2, '0');

      inFlight.add(
        buildPage(
          rawPath: '${sessionDir.path}${sep}raw_$stamp.jpg',
          thumbPath: '${sessionDir.path}${sep}thumb_$stamp.jpg',
          width: raster.width,
          height: raster.height,
          pixels: raster.pixels,
          withThumbnail: withThumbnail,
        ).then((ScanCapture built) {
          captures[index] = built;
          onPage?.call(index + 1);
        }),
      );

      // Bounded: never more than [parallelPages] encoders alive at once, so a
      // 200-page PDF cannot fill the heap with half-built pages.
      if (inFlight.length >= parallelPages) {
        await inFlight.removeAt(0);
      }
    }
    await Future.wait(inFlight);
    return captures;
  }

  /// Builds one page's capture from the platform renderer's RGBA buffer.
  @visibleForTesting
  static Future<ScanCapture> buildPage({
    required String rawPath,
    required String thumbPath,
    required int width,
    required int height,
    required Uint8List pixels,
    bool withThumbnail = true,
  }) {
    return compute(_pageIsolate, <Object?>[
      rawPath,
      thumbPath,
      width,
      height,
      pixels,
      withThumbnail,
    ]);
  }
}

/// Turns one rendered page into the normalised capture plus its preview.
Future<ScanCapture> _pageIsolate(List<Object?> args) async {
  final String rawPath = args[0]! as String;
  final String thumbPath = args[1]! as String;
  final int width = args[2]! as int;
  final int height = args[3]! as int;
  final Uint8List pixels = args[4]! as Uint8List;
  final bool withThumbnail = args.length > 5 ? args[5]! as bool : true;
  final Stopwatch watch = Stopwatch()..start();

  // The renderer leaves everything the PDF does not paint transparent, and
  // JPEG has no alpha, so the page is flattened onto white paper. One pass
  // writes RGB directly: the old code allocated a paper image, filled it and
  // then composited, which cost two extra full-frame passes per page.
  final Uint8List rgb = Uint8List(width * height * 3);
  int source = 0;
  int target = 0;
  for (int i = 0; i < width * height; i++) {
    final int alpha = pixels[source + 3];
    if (alpha == 255) {
      rgb[target] = pixels[source];
      rgb[target + 1] = pixels[source + 1];
      rgb[target + 2] = pixels[source + 2];
    } else if (alpha == 0) {
      rgb[target] = 255;
      rgb[target + 1] = 255;
      rgb[target + 2] = 255;
    } else {
      // Over white: c = (a*c + (255-a)*255) / 255, in integer maths.
      final int inverse = 255 - alpha;
      rgb[target] = (pixels[source] * alpha + 255 * inverse) ~/ 255;
      rgb[target + 1] = (pixels[source + 1] * alpha + 255 * inverse) ~/ 255;
      rgb[target + 2] = (pixels[source + 2] * alpha + 255 * inverse) ~/ 255;
    }
    source += 4;
    target += 3;
  }

  img.Image page = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgb.buffer,
    numChannels: 3,
  );

  final int longest = page.width > page.height ? page.width : page.height;
  if (longest > ImagePipeline.maxDimension) {
    page = page.width >= page.height
        ? img.copyResize(
            page,
            width: ImagePipeline.maxDimension,
            interpolation: img.Interpolation.average,
          )
        : img.copyResize(
            page,
            height: ImagePipeline.maxDimension,
            interpolation: img.Interpolation.average,
          );
  }

  // The source every later render is built from, at the quality a camera
  // capture gets: this is the one lossy generation the page ever sees.
  await File(rawPath).writeAsBytes(
    img.encodeJpg(page, quality: ScanProcessor.originalQuality),
    flush: true,
  );

  if (!withThumbnail) {
    return ScanCapture(rawPath: rawPath, thumbPath: '', quad: CropQuad.full());
  }

  final int smallLongest = page.width > page.height ? page.width : page.height;
  img.Image small = page;
  if (smallLongest > ScanProcessor.thumbEdge) {
    small = page.width >= page.height
        ? img.copyResize(
            page,
            width: ScanProcessor.thumbEdge,
            interpolation: img.Interpolation.average,
          )
        : img.copyResize(
            page,
            height: ScanProcessor.thumbEdge,
            interpolation: img.Interpolation.average,
          );
  }

  final File thumb = File(thumbPath);
  await thumb.parent.create(recursive: true);
  await thumb.writeAsBytes(
    img.encodeJpg(ImagePipeline.auto(small), quality: 84),
    flush: true,
  );

  if (kDebugMode || kProfileMode) {
    debugPrint(
      'TORA  pdf page ${page.width}x${page.height} '
      '${watch.elapsedMilliseconds} ms',
    );
  }

  return ScanCapture(
    rawPath: rawPath,
    thumbPath: thumbPath,
    quad: CropQuad.full(),
  );
}
