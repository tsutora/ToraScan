import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/crop_quad.dart';
import '../models/scan_preset.dart';

/// Pure image processing for scanned pages.
///
/// No Flutter imports, so this runs in an isolate, in a plain Dart VM (see
/// `tool/preview.dart`) and in unit tests without a widget binding.
///
/// The pipeline mirrors what a flatbed scanner does, in this order:
///
///  1. estimate the scene lighting and divide it out (shadow removal)
///  2. neutralise the colour of the light source (white balance)
///  3. anchor paper at white and pull ink down to black (contrast)
///  4. restore a little acutance (unsharp mask)
///
/// Every tonal operation is a single scalar gain on a pixel, or a curve driven
/// by its luminance. Scaling R, G and B by the same number keeps the ratio
/// between the channels — and therefore the hue — intact, so a pink form stays
/// pink and black ink stays black. Chroma is only touched where the *local
/// background* is a plausible light cast (roughly neutral, and warm or cool
/// rather than magenta or green), it is corrected less than brightness, and the
/// correction fades out where the background is too dark to measure. Detail for
/// the unsharp pass is taken from luminance alone, so sharpening cannot create
/// a colour edge.
///
/// All heavy passes address the image as a byte buffer. The `image` package's
/// `Pixel` objects are convenient but allocate one object per pixel, which is
/// what made a filter take ten seconds on a mid-range phone.
class ImagePipeline {
  const ImagePipeline._();

  /// Documents do not need 12 MP. Capping keeps processing around a second
  /// per page while still printing cleanly at A4.
  static const int maxDimension = 2400;
  static const int jpegQuality = 88;

  static Uint8List processPreset(
    Uint8List bytes,
    ScanPreset preset, {
    CropQuad? crop,
    int maxEdge = maxDimension,
    int quality = jpegQuality,
  }) {
    img.Image image = prepareForPreset(bytes, crop: crop, maxEdge: maxEdge);

    // Rectify first: the crop defines which part of the page exists, and the
    // enhancement then works on exactly that region. A quarter-turn is baked
    // in here too, because the crop was drawn on the turned page.
    if (crop != null && !crop.isFull) {
      image = cropPerspective(image, crop);
    }

    return encodePage(applyToImage(image, preset), quality);
  }

  /// Everything [processPreset] does before the tonal pass: decode, bake the
  /// orientation, cap the long side, and bake in a quarter turn. Split out so
  /// the Rust core can take over the crop and the preset without this file
  /// re-implementing the codec steps (ADR-004).
  static img.Image prepareForPreset(
    Uint8List bytes, {
    CropQuad? crop,
    int maxEdge = maxDimension,
  }) {
    final img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw const FormatException('Unsupported image data');
    }

    img.Image image = img.bakeOrientation(decoded);

    final int longest = image.width > image.height ? image.width : image.height;
    if (longest > maxEdge) {
      image = image.width >= image.height
          ? img.copyResize(
              image,
              width: maxEdge,
              interpolation: img.Interpolation.average,
            )
          : img.copyResize(
              image,
              height: maxEdge,
              interpolation: img.Interpolation.average,
            );
    }

    if (crop != null && crop.quarterTurns != 0) {
      image = img.copyRotate(image, angle: crop.quarterTurns * 90);
    }
    return image;
  }

  /// The preset on its own, for a page that is already prepared.
  static img.Image applyToImage(img.Image image, ScanPreset preset) {
    return switch (preset) {
      ScanPreset.none => image,
      ScanPreset.auto => auto(image),
      ScanPreset.colour => colour(image),
      ScanPreset.lighten => lighten(image),
      ScanPreset.grayscale => gray(image),
      ScanPreset.blackWhite => blackWhite(image),
    };
  }

  static Uint8List encodePage(img.Image image, int quality) =>
      img.encodeJpg(image, quality: quality);

  /// RGB8, tightly packed, which is the only shape the Rust core takes.
  static img.Image asRgb8(img.Image src) => _toRgb8(src);

  // ---------------------------------------------------------------- presets

  /// The "magic" preset: even lighting, neutral paper, deep ink, colours kept.
  ///
  /// Chroma is expanded by 1.5x, which is what CamScanner's own colour pass
  /// does: for each pixel it computes `Y` with BT.601 weights and maps every
  /// channel to `clamp(Y + 1.5 * (C - Y))`. Scaling all three channels around
  /// the same luminance leaves the hue untouched (pink stays pink, only more
  /// so) while making printed colour blocks look as saturated as they did on
  /// paper. The expansion backs off per pixel when a channel would clip, so it
  /// cannot wash a bright block out to white.
  static img.Image auto(img.Image src) {
    img.Image out = flattenIllumination(src);
    out = toneMap(out, whitePoint: 236, saturation: 1.5);
    return sharpen(out, asymmetric: true);
  }

  /// Shadow removal that then makes the page's colour the point of the scan.
  ///
  /// [auto] is a document filter: it pushes the paper to white and expands
  /// colour, which is right for a receipt but wrong for a coloured cover, a
  /// stamp, a form printed in spot colour, or a photograph of a page with a
  /// tinted stock. This one still lifts the shadow (the paper is paper, and
  /// the light on it is not), but it scales chroma by the same factor as
  /// luminance instead of holding it back, so the colour that is there comes
  /// back at full strength, and then it amplifies it -- see [vibrance].
  static img.Image colour(img.Image src) {
    img.Image out = flattenIllumination(src, keepChroma: true);
    out = vibrance(out, strength: 2.0);
    return sharpen(out, amount: 0.35, asymmetric: true);
  }

  /// Amplifies colour without turning noise into colour.
  ///
  /// The whole page is measured at a quarter of its size first. A tint that is
  /// really on the paper survives that averaging -- a printed block, a stamp, a
  /// cream stock, the dye in a book cover -- while per-pixel chroma from the
  /// sensor does not: it averages away to nothing, so the gain it earns is
  /// nothing too. That is what lets the boost start almost at zero, where a
  /// pale pink that a document filter would erase is still only a few levels
  /// of chroma, and grow to the full [strength] for anything actually coloured.
  ///
  /// A flat multiplier would fix the pale tint's ratio but not make it visible;
  /// because the boost is applied around each pixel's own luminance, the page's
  /// whites stay white, its blacks stay black, and only the colour moves.
  static img.Image vibrance(img.Image src, {double strength = 2.1}) {
    final img.Image source = _toRgb8(src);
    final int w = source.width;
    final int h = source.height;
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;

    // Quarter-resolution chroma, two channels: how far red and blue sit from
    // the pixel's luminance. Green is implied, so it does not need storing.
    final int gw = (w + 3) >> 2;
    final int gh = (h + 3) >> 2;
    final Int32List chromaR = Int32List(gw * gh);
    final Int32List chromaB = Int32List(gw * gh);
    final Int32List votes = Int32List(gw * gh);
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int gridRow = (y >> 2) * gw;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];
        final int luma = (r * 299 + g * 587 + b * 114) ~/ 1000;
        final int cell = gridRow + (x >> 2);
        chromaR[cell] += r - luma;
        chromaB[cell] += b - luma;
        votes[cell]++;
      }
    }
    final int cells = gw * gh;
    for (int i = 0; i < cells; i++) {
      final int n = votes[i];
      if (n > 0) {
        chromaR[i] = (chromaR[i] / n).round();
        chromaB[i] = (chromaB[i] / n).round();
      }
    }
    // Two passes: enough to bridge a stamp's dot screen and a cover's paper
    // grain, short enough that a real edge keeps its place.
    final Int32List fieldR = _boxBlurInt(
      _boxBlurInt(chromaR, gw, gh, 1),
      gw,
      gh,
      1,
    );
    final Int32List fieldB = _boxBlurInt(
      _boxBlurInt(chromaB, gw, gh, 1),
      gw,
      gh,
      1,
    );

    final Uint8List out = Uint8List(w * h * 3);
    double gain = 1;
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int outRow = y * w * 3;
      final int gridRow = (y >> 2) * gw;
      for (int x = 0; x < w; x++) {
        // The grid is coarse and already smooth, so the nearest cell is the
        // whole field: interpolating it would only cost time.
        if ((x & 3) == 0) {
          final int cell = gridRow + (x >> 2);
          final int cr = fieldR[cell];
          final int cb = fieldB[cell];
          final int magnitude = math.max(cr.abs(), cb.abs());
          // One level is rounding, two is noise; by four the tint is what the
          // page is made of, and it gets the whole boost.
          final double presence = ((magnitude - 1) / 3).clamp(0.0, 1.0);
          // Headroom keeps the boost from turning a strong colour into a
          // clipped neon one: a pale tint gets nearly the whole [strength],
          // while colour that is already rich gets about a third of it.
          final double headroom = (1 - magnitude / 90).clamp(0.35, 1.0);
          gain = 1 + (strength - 1) * presence * headroom;
        }

        final int i = row + x * 3;
        final int dest = outRow + x * 3;
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];

        double factor = gain;
        if (factor > 1) {
          final int luma = (r * 299 + g * 587 + b * 114) ~/ 1000;
          final int peak = math.max(r - luma, math.max(g - luma, b - luma));
          final int trough = math.min(r - luma, math.min(g - luma, b - luma));
          // Never scale past the point where a channel clips, or a strong
          // colour would shift its hue as it saturates.
          if (peak > 0) {
            final double room = (255 - luma) / peak;
            if (room < factor) {
              factor = room;
            }
          }
          if (trough < 0) {
            final double room = luma / -trough;
            if (room < factor) {
              factor = room;
            }
          }
          if (factor > 1) {
            out[dest] = (luma + (r - luma) * factor).round().clamp(0, 255);
            out[dest + 1] = (luma + (g - luma) * factor).round().clamp(0, 255);
            out[dest + 2] = (luma + (b - luma) * factor).round().clamp(0, 255);
            continue;
          }
        }
        out[dest] = r;
        out[dest + 1] = g;
        out[dest + 2] = b;
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  /// For dark captures and grey paper: like [auto], biased brighter.
  static img.Image lighten(img.Image src) {
    img.Image out = flattenIllumination(src);
    out = toneMap(out, whitePoint: 246, inkPercentile: 3, brightness: 1.04);
    return sharpen(out, amount: 0.3);
  }

  static img.Image gray(img.Image src) {
    img.Image out = flattenIllumination(src);
    out = toneMap(out, whitePoint: 236);
    return _toGray(out);
  }

  /// Local adaptive threshold (Sauvola-style), which keeps text legible on
  /// unevenly lit pages where a global threshold turns whole regions black.
  static img.Image blackWhite(img.Image src) {
    final img.Image flattened = flattenIllumination(src);
    final img.Image source = _toRgb8(flattened);
    final int w = source.width;
    final int h = source.height;
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;

    // Luma plane, used for both the integral image and the decision.
    final Uint8List luma = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int outRow = y * w;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        luma[outRow + x] =
            (bytes[i] * 299 + bytes[i + 1] * 587 + bytes[i + 2] * 114) ~/ 1000;
      }
    }

    const int window = 31;
    const double k = 0.18;
    final int integralStride = w + 1;

    // Summed-area table for O(1) window means.
    final Uint32List integral = Uint32List(integralStride * (h + 1));
    for (int y = 0; y < h; y++) {
      int rowSum = 0;
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        rowSum += luma[row + x];
        integral[(y + 1) * integralStride + (x + 1)] =
            integral[y * integralStride + (x + 1)] + rowSum;
      }
    }

    final Uint8List out = Uint8List(w * h * 3);
    final int radius = window ~/ 2;

    for (int y = 0; y < h; y++) {
      final int y1 = y - radius < 0 ? 0 : y - radius;
      final int y2 = y + radius >= h ? h - 1 : y + radius;
      final int outRow = y * w;
      for (int x = 0; x < w; x++) {
        final int x1 = x - radius < 0 ? 0 : x - radius;
        final int x2 = x + radius >= w ? w - 1 : x + radius;

        final int area = (x2 - x1 + 1) * (y2 - y1 + 1);
        final int sum =
            integral[(y2 + 1) * integralStride + (x2 + 1)] -
            integral[y1 * integralStride + (x2 + 1)] -
            integral[(y2 + 1) * integralStride + x1] +
            integral[y1 * integralStride + x1];
        final double mean = sum / area;

        final int value = luma[outRow + x] > mean * (1 - k) ? 255 : 0;
        final int dest = (outRow + x) * 3;
        out[dest] = value;
        out[dest + 1] = value;
        out[dest + 2] = value;
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  // ------------------------------------------------------------------ crop

  /// Rectifies [quad] out of [src] into an upright rectangle.
  ///
  /// This is a real perspective transform (a homography), not a bounding-box
  /// crop, so a page whose corners were dragged out of square still comes back
  /// with parallel edges and right angles. The output size follows the quad's
  /// average edge lengths, which preserves the page's aspect ratio.
  ///
  /// Both buffers are addressed as raw bytes rather than through `getPixel`,
  /// because a 4 MP warp is ~17 M pixel reads and object allocation would make
  /// that visibly slow.
  static img.Image cropPerspective(img.Image src, CropQuad quad) {
    if (quad.isFull) {
      return src;
    }

    final double sw = src.width.toDouble();
    final double sh = src.height.toDouble();

    // Quad corners in source pixel coordinates.
    final double x0 = quad.tlX * sw;
    final double y0 = quad.tlY * sh;
    final double x1 = quad.trX * sw;
    final double y1 = quad.trY * sh;
    final double x2 = quad.brX * sw;
    final double y2 = quad.brY * sh;
    final double x3 = quad.blX * sw;
    final double y3 = quad.blY * sh;

    final double top = _length(x0, y0, x1, y1);
    final double bottom = _length(x3, y3, x2, y2);
    final double left = _length(x0, y0, x3, y3);
    final double right = _length(x1, y1, x2, y2);

    final int outW = ((top + bottom) / 2).round().clamp(1, maxDimension);
    final int outH = ((left + right) / 2).round().clamp(1, maxDimension);

    // Homography mapping the unit square onto the quad (Heckbert's method).
    final double dx1 = x1 - x2;
    final double dx2 = x3 - x2;
    final double dx3 = x0 - x1 + x2 - x3;
    final double dy1 = y1 - y2;
    final double dy2 = y3 - y2;
    final double dy3 = y0 - y1 + y2 - y3;

    final double den = dx1 * dy2 - dx2 * dy1;
    final bool affine = dx3.abs() < 1e-9 && dy3.abs() < 1e-9;

    double a = x1 - x0;
    double b = x3 - x0;
    double c = x0;
    double d = y1 - y0;
    double e = y3 - y0;
    double f = y0;
    double g = 0;
    double h = 0;

    if (!affine && den.abs() > 1e-12) {
      g = (dx3 * dy2 - dx2 * dy3) / den;
      h = (dx1 * dy3 - dx3 * dy1) / den;
      a = x1 - x0 + g * x1;
      b = x3 - x0 + h * x3;
      d = y1 - y0 + g * y1;
      e = y3 - y0 + h * y3;
    }

    final img.Image source = _toRgb8(src);

    final Uint8List sourceBytes = source.toUint8List();
    final int sourceStride = source.rowStride;
    final int sourceW = source.width;
    final int sourceH = source.height;

    final Uint8List out = Uint8List(outW * outH * 3);

    for (int py = 0; py < outH; py++) {
      final double v = (py + 0.5) / outH;
      for (int px = 0; px < outW; px++) {
        final double u = (px + 0.5) / outW;

        final double w = g * u + h * v + 1;
        final double fx = (a * u + b * v + c) / w - 0.5;
        final double fy = (d * u + e * v + f) / w - 0.5;

        final double cx = fx.clamp(0.0, (sourceW - 1).toDouble());
        final double cy = fy.clamp(0.0, (sourceH - 1).toDouble());

        final int x0i = cx.floor();
        final int y0i = cy.floor();
        final int x1i = x0i + 1 >= sourceW ? sourceW - 1 : x0i + 1;
        final int y1i = y0i + 1 >= sourceH ? sourceH - 1 : y0i + 1;
        final double tx = cx - x0i;
        final double ty = cy - y0i;

        final int rowTop = y0i * sourceStride;
        final int rowBottom = y1i * sourceStride;
        final int colLeft = x0i * 3;
        final int colRight = x1i * 3;

        final int i00 = rowTop + colLeft;
        final int i10 = rowTop + colRight;
        final int i01 = rowBottom + colLeft;
        final int i11 = rowBottom + colRight;

        final int dest = (py * outW + px) * 3;
        for (int ch = 0; ch < 3; ch++) {
          final double topValue =
              sourceBytes[i00 + ch] +
              (sourceBytes[i10 + ch] - sourceBytes[i00 + ch]) * tx;
          final double bottomValue =
              sourceBytes[i01 + ch] +
              (sourceBytes[i11 + ch] - sourceBytes[i01 + ch]) * tx;
          final double value = topValue + (bottomValue - topValue) * ty;
          out[dest + ch] = value.round().clamp(0, 255);
        }
      }
    }

    return img.Image.fromBytes(
      width: outW,
      height: outH,
      bytes: out.buffer,
      bytesOffset: out.offsetInBytes,
      numChannels: 3,
    );
  }

  static double _length(double x0, double y0, double x1, double y1) {
    final double dx = x1 - x0;
    final double dy = y1 - y0;
    return math.sqrt(dx * dx + dy * dy);
  }

  // ------------------------------------------------------------- primitives

  /// Removes the low-frequency brightness *and colour* of the scene (a shadow,
  /// a lamp on one side of the page) while keeping edges: each pixel is divided
  /// by a heavily downsampled estimate of its local paper colour.
  ///
  /// The brightness estimate uses the most representative bright pixels of
  /// each cell, dilated across neighbours, so dense ink never drags the
  /// background down — that is what leaves white halos around text blocks in a
  /// naive implementation. The grid is coarse on purpose.
  ///
  /// "Most representative" is the brightest *substantial* cluster of the cell,
  /// not its brightest pixel, because paper sparkles: a phone camera records
  /// the specular reflections of the paper's fibres, and a handful of near-white
  /// pixels per cell is enough to pin a maximum-based estimate at white. A page
  /// shaded across the text column then keeps its shadow in exactly the shape
  /// of the text block -- white margins, grey behind the letters -- while the
  /// cluster estimate still sees the paper underneath and lifts it.
  ///
  /// The estimate is built from the mean *colour* of those bright pixels, not
  /// from three independent per-channel maxima. Taking the maximum of each
  /// channel separately describes a colour no pixel in the cell actually has,
  /// and the error grows with sensor noise; multiplying that error by the up to
  /// 2.8x shadow lift is what painted random green and magenta patches over
  /// slightly shadowed paper.
  ///
  /// Colour is then corrected far more cautiously than brightness:
  ///
  ///  * the cast is smoothed over a much wider area than the brightness, since
  ///    the colour of the light changes across a page far more slowly;
  ///  * cells that are not paper-coloured (pigment, a gold envelope) barely
  ///    vote, which is what keeps a pink form pink instead of "correcting" it
  ///    to grey;
  ///  * the correction is gated by how bright the local paper is, because in a
  ///    deep shadow the estimate cannot be told apart from noise. Whatever is
  ///    left over is handled by the global white balance in [toneMap].
  /// Saturation, in the same 0-100 scale as the pixel loop, from which a
  /// colour is pigment rather than sensor noise. Grey paper measures 2-6; a
  /// printed logo measures 30 and up, so 22 separates them with room to spare.
  static const int pigmentFloor = 22;

  static img.Image flattenIllumination(
    img.Image src, {
    int scale = 16,
    int spread = 2,
    int smooth = 2,
    bool keepChroma = false,
  }) {
    final int w = src.width;
    final int h = src.height;
    if (w < scale * 2 || h < scale * 2) {
      return src;
    }

    final img.Image source = _toRgb8(src);
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;

    final int sw = (w + scale - 1) ~/ scale;
    final int sh = (h + scale - 1) ~/ scale;
    final int cells = sw * sh;

    // Pass 1: the *value* in each cell that represents its paper, taken from
    // the cell's brightest channel. Alongside that, the cell keeps a coarse
    // histogram of the same value.
    //
    // The brightest channel, not the darkest. Paper is neutral, so for paper
    // the two are the same; but on pigment they are not. A printed red of
    // (196, 44, 60) has a darkest channel of 44, so reading it that way says
    // "this cell is very dark paper", and the lift then multiplies the whole
    // triple by 4: red clips, the other two channels triple, and the block
    // comes out a washed pink. A colour that is on the page is not a shadow,
    // and the only way to tell them apart is to measure brightness on the
    // channel that actually carries it.
    //
    // The brightness estimate below uses a high percentile of the histogram
    // instead of the maximum: photographed paper always carries a sprinkling
    // of specular fibre highlights, and even one per cell is enough to pin the
    // cell's paper at 255. A cell whose paper is estimated at 255 is never
    // lifted out of the shadow it is sitting in, which is exactly what leaves
    // a flat grey block behind the text on a page shaded across the text
    // column -- white margins, grey text block. Trimming the brightest few
    // percent of a cell drops the speculars and keeps the paper.
    const int cellBins = 32;
    final Int32List cellLevel = Int32List(cells);
    final Int32List cellTally = Int32List(cells * cellBins);
    int lumaSum = 0;
    int lumaCount = 0;
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int cellRow = (y ~/ scale) * sw;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];
        lumaSum += (r * 299 + g * 587 + b * 114) ~/ 1000;
        lumaCount++;
        final int level = math.max(r, math.max(g, b));
        final int index = cellRow + (x ~/ scale);
        if (level > cellLevel[index]) {
          cellLevel[index] = level;
        }
        cellTally[index * cellBins + (level >> 3)]++;
      }
    }
    final int grey = lumaCount == 0 ? 200 : (lumaSum / lumaCount).round();

    final Int32List paperPeak = Int32List(cells);
    final Int32List paperBin = Int32List(cells);
    for (int index = 0; index < cells; index++) {
      final int peak = cellLevel[index];
      if (peak == 0) {
        continue;
      }
      final int base = index * cellBins;
      int total = 0;
      for (int bin = 0; bin < cellBins; bin++) {
        total += cellTally[base + bin];
      }
      // The brightest *substantial* cluster in the cell, not the most common
      // one and not the brightest pixel. Paper wins over ink whatever the ink
      // coverage is, because paper is the brighter of the two; but a handful
      // of specular fibre highlights is not a cluster and is passed over.
      //
      // This is the difference between a clean page and a white glow around
      // the text. A percentile that lands on ink reads the cell as dark paper
      // and multiplies its background by three: the gaps between letters blow
      // out to white while the margin beside them stays grey, which is exactly
      // what "a white shadow around the text" looks like.
      final int minShare = math.max(1, total * 10 ~/ 100);
      int paperBinIndex = -1;
      for (int bin = cellBins - 1; bin >= 0; bin--) {
        if (cellTally[base + bin] >= minShare) {
          paperBinIndex = bin;
          break;
        }
      }
      if (paperBinIndex < 0) {
        // No cluster at all -- a smooth gradient across the cell, or flat
        // paper whose noise has spread it over every bin. A low percentile
        // from the top sees the paper there and the speculars are one or two
        // pixels, so they cannot pin it.
        final int cut = total * 65 ~/ 100;
        int above = 0;
        paperBinIndex = 0;
        for (int bin = cellBins - 1; bin >= 0; bin--) {
          above += cellTally[base + bin];
          if (above > cut) {
            paperBinIndex = bin;
            break;
          }
        }
      }
      paperBin[index] = paperBinIndex;
    }

    // Pass 2: mean RGB of the pixels within [paperSlice] levels of the cell's
    // brightest one. Averaging whole triples keeps the estimate a colour the
    // paper really has, and drops the noise by sqrt(n). The same pass averages
    // the brightness of the pixels in the modal bin and its neighbours, so the
    // level is a real value from the paper rather than the centre of an
    // eight-level bin.
    const int paperSlice = 10;
    final Int32List sumR = Int32List(cells);
    final Int32List sumG = Int32List(cells);
    final Int32List sumB = Int32List(cells);
    final Int32List votes = Int32List(cells);
    final Int32List peakSum = Int32List(cells);
    final Int32List peakVotes = Int32List(cells);
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int cellRow = (y ~/ scale) * sw;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int index = cellRow + (x ~/ scale);
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];
        final int level = math.max(r, math.max(g, b));
        final int offset = (level >> 3) - paperBin[index];
        if (offset >= -1 && offset <= 1) {
          peakSum[index] += level;
          peakVotes[index]++;
        }
        if (level < cellLevel[index] - paperSlice) {
          continue;
        }
        sumR[index] += r;
        sumG[index] += g;
        sumB[index] += b;
        votes[index]++;
      }
    }

    for (int i = 0; i < cells; i++) {
      // Every cell has pixels in its modal bin by construction, but a cell that
      // fell entirely into one bin and lost it to the neighbours must still get
      // a level.
      paperPeak[i] = peakVotes[i] == 0
          ? math.min(cellLevel[i], (paperBin[i] << 3) + 3)
          : peakSum[i] ~/ peakVotes[i];
    }

    final Int32List paperR = Int32List(cells);
    final Int32List paperG = Int32List(cells);
    final Int32List paperB = Int32List(cells);
    final Int32List paperLuma = Int32List(cells);
    for (int i = 0; i < cells; i++) {
      final int n = votes[i];
      paperR[i] = n == 0 ? grey : sumR[i] ~/ n;
      paperG[i] = n == 0 ? grey : sumG[i] ~/ n;
      paperB[i] = n == 0 ? grey : sumB[i] ~/ n;
      paperLuma[i] =
          (paperR[i] * 299 + paperG[i] * 587 + paperB[i] * 114) ~/ 1000;
    }

    // Brightness. A dilated estimate is monotone across ink, which is what
    // keeps a solid black block from being lifted into a grey halo, but taken
    // everywhere it also drags a *brighter* neighbour into a shadow: a phone
    // shadow lying along the page edge, with a lit sliver of paper beyond it,
    // comes back as a grey band because the estimate inside the band is taken
    // from the sliver 32 px away. So the dilation is only trusted where the
    // cell is genuinely darker than its surroundings -- ink and pigment.
    //
    // "Darker than its surroundings" is measured against the brightest paper
    // within a much wider reach than the fill radius: a shadow is wide and an
    // ink stroke is narrow, so a wide reference tells the two apart. Open paper
    // keeps its own level, shadow and all, and the following blur then only
    // has to round off the cell grid.
    final Int32List wide = _dilateInt(paperPeak, sw, sh, 4);
    final Int32List filled = _dilateInt(paperPeak, sw, sh, spread);
    final Int32List local = Int32List(cells);
    for (int i = 0; i < cells; i++) {
      final bool dark = wide[i] > 0 && paperPeak[i] * 100 < wide[i] * 55;
      local[i] = dark ? filled[i] : paperPeak[i];
    }
    final Int32List background = _boxBlurInt(local, sw, sh, smooth);

    // Colour: no dilation (that would pull one channel from a neighbour's
    // pigment and invent a colour), a wider blur, and a vote weighted by how
    // much each cell looks like paper.
    final Int32List castWeight = Int32List(cells);
    for (int i = 0; i < cells; i++) {
      final int r = paperR[i];
      final int g = paperG[i];
      final int b = paperB[i];
      final int hi = math.max(r, math.max(g, b));
      final int lo = math.min(r, math.min(g, b));
      final int saturation = hi <= 1 ? 0 : (hi - lo) * 100 ~/ hi;
      double weight = ((60 - saturation) / 22).clamp(0.0, 1.0);
      // Magenta / pink / green backgrounds are content, not a cast.
      weight *= _pigmentConfidence(r, g, b);
      weight *= ((paperLuma[i] - 30) / 40).clamp(0.0, 1.0);
      castWeight[i] = (weight * 256).round();
    }

    final Int32List castR = _weightedBlur(
      paperR,
      paperLuma,
      castWeight,
      sw,
      sh,
      3,
    );
    final Int32List castG = _weightedBlur(
      paperG,
      paperLuma,
      castWeight,
      sw,
      sh,
      3,
    );
    final Int32List castB = _weightedBlur(
      paperB,
      paperLuma,
      castWeight,
      sw,
      sh,
      3,
    );

    // One cast for the whole page, used by [keepChroma]. The per-cell estimate
    // above is right for a document: it takes the light out of each shadow.
    // It is wrong for a colour page, because it cannot tell a pale tint that
    // belongs to the paper from a cast laid over it, and correcting cell by
    // cell erases the tint the page is made of.
    //
    // The light in the room is one colour, so it can be measured once -- but
    // not by averaging the page. A cover that is mostly green has nothing but
    // green to average, and neutralising its average turns the white label
    // pink. What identifies the light is the *least* coloured part of the
    // page: the label, the margin, the blank corner. Those cells define white,
    // and everything else keeps its own relation to it.
    double pageCastR = 1;
    double pageCastG = 1;
    double pageCastB = 1;
    if (keepChroma) {
      final List<int> saturationHistogram = List<int>.filled(101, 0);
      int saturationCount = 0;
      for (int i = 0; i < cells; i++) {
        final int weight = castWeight[i];
        if (weight <= 0) {
          continue;
        }
        final int r = paperR[i];
        final int g = paperG[i];
        final int b = paperB[i];
        final int hi = math.max(r, math.max(g, b));
        if (hi <= 0) {
          continue;
        }
        final int saturation = (hi - math.min(r, math.min(g, b))) * 100 ~/ hi;
        saturationHistogram[saturation] += weight;
        saturationCount += weight;
      }
      if (saturationCount > 0) {
        final int pale = _percentile(saturationHistogram, saturationCount, 10);
        // Among those pale cells, the brightest are the paper itself: a label
        // reflects more light than the printed grid around it, and it is the
        // label that has to come out white.
        final List<int> paleLumaHistogram = List<int>.filled(256, 0);
        int paleCount = 0;
        for (int i = 0; i < cells; i++) {
          final int weight = castWeight[i];
          if (weight <= 0) {
            continue;
          }
          final int r = paperR[i];
          final int g = paperG[i];
          final int b = paperB[i];
          final int hi = math.max(r, math.max(g, b));
          if (hi <= 0) {
            continue;
          }
          final int saturation = (hi - math.min(r, math.min(g, b))) * 100 ~/ hi;
          if (saturation > pale + 2) {
            continue;
          }
          paleLumaHistogram[paperLuma[i].clamp(0, 255)]++;
          paleCount++;
        }
        final int bright = paleCount == 0
            ? 255
            : _percentile(paleLumaHistogram, paleCount, 70);

        double sumR = 0;
        double sumG = 0;
        double sumB = 0;
        double sumW = 0;
        for (int i = 0; i < cells; i++) {
          final int weight = castWeight[i];
          if (weight <= 0) {
            continue;
          }
          final int r = paperR[i];
          final int g = paperG[i];
          final int b = paperB[i];
          final int hi = math.max(r, math.max(g, b));
          if (hi <= 0) {
            continue;
          }
          final int saturation = (hi - math.min(r, math.min(g, b))) * 100 ~/ hi;
          if (saturation > pale + 2 || paperLuma[i] < bright - 10) {
            continue;
          }
          sumR += r * weight;
          sumG += g * weight;
          sumB += b * weight;
          sumW += weight;
        }
        if (sumW > 0) {
          final double r = sumR / sumW;
          final double g = sumG / sumW;
          final double b = sumB / sumW;
          final double luma = (r * 299 + g * 587 + b * 114) / 1000;
          if (luma > 20) {
            // Partial, like the per-cell correction: a page that really is
            // printed on cream stock should come out warm, not blue.
            pageCastR = (1 + (luma / r - 1) * 0.8).clamp(0.88, 1.14);
            pageCastG = (1 + (luma / g - 1) * 0.8).clamp(0.88, 1.14);
            pageCastB = (1 + (luma / b - 1) * 0.8).clamp(0.88, 1.14);
          }
        }
      }
    }

    int total = 0;
    int counted = 0;
    final List<int> backgroundHistogram = List<int>.filled(256, 0);
    for (int i = 0; i < cells; i++) {
      final int luma = background[i];
      if (luma > 1) {
        total += luma;
        counted++;
        backgroundHistogram[luma.clamp(0, 255)]++;
      }
    }
    final int meanBackground = counted == 0 ? 200 : total ~/ counted;

    // The level paper sits at on this page is the bright end of the
    // distribution, not its mean. A page with a shadow across a third of it has
    // a mean far below white, and lifting the shadow only up to that mean
    // leaves a third of the page grey by construction -- the bigger the shadow,
    // the more of it survives. The bright cells are the ones that are lit, so
    // they are the ones that define what "white" is here. The 97th percentile
    // rather than the 90th: a shadow across a fifth of the page must not drag
    // the definition of white down with it.
    final int paperLevel = _percentile(backgroundHistogram, counted, 97);

    // Unless the bright cells are themselves coloured: then the page is a
    // coloured subject, and there is no white to lift to. A navy cover must not
    // be driven towards white just because its brightest channel is only 120.
    int topR = 0;
    int topG = 0;
    int topB = 0;
    int topCount = 0;
    for (int i = 0; i < cells; i++) {
      if (background[i] >= paperLevel && paperPeak[i] > 0) {
        topR += paperR[i];
        topG += paperG[i];
        topB += paperB[i];
        topCount++;
      }
    }
    double topSaturation = 0;
    if (topCount > 0) {
      topR ~/= topCount;
      topG ~/= topCount;
      topB ~/= topCount;
      final int hi = math.max(topR, math.max(topG, topB));
      topSaturation = hi <= 0
          ? 0
          : (hi - math.min(topR, math.min(topG, topB))) / hi;
    }
    final bool colouredSubject = topSaturation > 0.25;

    // Paper should land near the page's own white, and a page that is simply
    // underexposed should still be brought up rather than left dark.
    final int target = colouredSubject
        ? paperLevel
        : math.max(paperLevel, meanBackground < 215 ? 226 : meanBackground);

    // Per-cell gains, interpolated per pixel below. Applying a whole cell's
    // gain to every pixel inside it is what keeps three divisions and a square
    // root out of the 4 M pixel loop.
    final Int32List lift = Int32List(cells);
    final Int32List chromaLift = Int32List(cells);
    final Int32List gainR = Int32List(cells);
    final Int32List gainG = Int32List(cells);
    final Int32List gainB = Int32List(cells);
    for (int i = 0; i < cells; i++) {
      final int backgroundLuma = background[i].clamp(1, 255);
      // The lift is exact when it is not clamped: `target / background` puts a
      // shadowed cell on the same white as the lit ones, which is the whole
      // point of flattening. The clamp only limits how far sensor noise can be
      // amplified. 2.8 left the deepest corner of a page at ~175 instead of
      // white, so the limit is raised; colour is held back separately below.
      final double factor = (target / backgroundLuma).clamp(0.55, 4.0);
      lift[i] = (factor * 256).round();

      final int red = (background[i] + castR[i]).clamp(24, 255);
      final int green = (background[i] + castG[i]).clamp(24, 255);
      final int blue = (background[i] + castB[i]).clamp(24, 255);
      final int bgLuma = (red * 299 + green * 587 + blue * 114) ~/ 1000;

      // How much of the local colour is light rather than pigment.
      final int hi = math.max(red, math.max(green, blue));
      final int lo = math.min(red, math.min(green, blue));
      final int saturation = hi <= 1 ? 0 : (hi - lo) * 100 ~/ hi;

      // Chroma is lifted *less* than luminance, and only when lifting: in a
      // shadow the exposure can be raised 4x, and sensor colour noise would be
      // raised with it. Keeping the hue and losing a little saturation in
      // shadow is what a real capture pipeline does, and it is invisible next
      // to coloured blotches on what should be grey paper. The extra 0.6 power
      // plus a hard 1.9 cap means the deepest shadow still gains brightness
      // without gaining enough colour gain to make noise visible.
      //
      // A pixel that is actually coloured is not noise, though: a printed logo
      // in a shadow is pigment, and holding its chroma back is what turned
      // colour into mud on a logo that was never grey. Past [pigmentFloor] the
      // chroma is lifted exactly as far as the paper around it.
      //
      // [keepChroma] is for a page whose colour is the subject: then the
      // pigment in a shadow has to brighten with the paper, or lifting the
      // shadow leaves every colour in it darker and duller than the same
      // colour in the lit part of the page.
      final bool pigmented = saturation >= pigmentFloor;
      final double chromaFactor = factor <= 1 || keepChroma || pigmented
          ? factor
          : math.min(math.pow(factor, 0.6).toDouble(), 1.9);
      chromaLift[i] = (chromaFactor * 256).round();

      double confidence = ((60 - saturation) / 22).clamp(0.0, 1.0);
      confidence *= _pigmentConfidence(red, green, blue);
      // A dark background cannot be measured reliably enough to correct its
      // colour, so the correction still fades out downwards -- but the estimate
      // is a mean over the paper-like pixels of a cell rather than a per-channel
      // maximum, so it stays usable much deeper into a shadow than it used to.
      // Fading from 30 rather than 45 is what takes the warm cast out of a
      // corner shadow that the 4x lift has already brought up to near white.
      confidence *= ((bgLuma - 30) / 45).clamp(0.0, 1.0);
      if (keepChroma) {
        // A colour page's own tint *is* the subject. Correcting a 2 % pink
        // because it might be the light would erase it, and that is precisely
        // what a colour filter must not do; only a cast strong enough to be a
        // lamp is pulled back to neutral.
        confidence *= ((saturation - 10) / 12).clamp(0.0, 1.0);
      }

      final double gR = (1 + (bgLuma / red - 1) * confidence).clamp(0.84, 1.24);
      final double gG = (1 + (bgLuma / green - 1) * confidence).clamp(
        0.84,
        1.24,
      );
      final double gB = (1 + (bgLuma / blue - 1) * confidence).clamp(
        0.84,
        1.24,
      );
      // The page-wide cast replaces the per-cell one for a colour page, so the
      // tints that make up the page survive it.
      gainR[i] = ((keepChroma ? pageCastR : gR) * 256).round();
      gainG[i] = ((keepChroma ? pageCastG : gG) * 256).round();
      gainB[i] = ((keepChroma ? pageCastB : gB) * 256).round();
    }

    final Uint8List out = Uint8List(w * h * 3);

    // The gain grid is [scale] times coarser than the page, so a whole block of
    // pixels shares the same four cells. Resolving the column indices once
    // keeps the per-pixel loop down to the interpolation itself.
    final Int32List colLeft = Int32List(w);
    final Int32List colRight = Int32List(w);
    final Int32List colWeight = Int32List(w);
    for (int x = 0; x < w; x++) {
      final double cx = (x / scale - 0.5).clamp(0.0, sw - 1.0);
      final int x0 = cx.floor();
      colLeft[x] = x0;
      colRight[x] = (x0 + 1).clamp(0, sw - 1);
      colWeight[x] = ((cx - x0) * 256).round();
    }

    for (int y = 0; y < h; y++) {
      final double cy = (y / scale - 0.5).clamp(0.0, sh - 1.0);
      final int y0 = cy.floor();
      final int y1 = (y0 + 1).clamp(0, sh - 1);
      final int wy = ((cy - y0) * 256).round();
      final int rowTop = y0 * sw;
      final int rowBottom = y1 * sw;
      final int row = y * stride;
      final int outRow = y * w * 3;
      final int invY = 256 - wy;

      for (int x = 0; x < w; x++) {
        final int x0 = colLeft[x];
        final int x1 = colRight[x];
        final int wx = colWeight[x];
        final int invX = 256 - wx;

        int mix(Int32List grid) =>
            ((grid[rowTop + x0] * invX + grid[rowTop + x1] * wx) * invY +
                (grid[rowBottom + x0] * invX + grid[rowBottom + x1] * wx) *
                    wy) >>
            16;

        final int lf = mix(lift);
        final int cf = mix(chromaLift);

        final int i = row + x * 3;
        final int dest = outRow + x * 3;

        // White balance first: it is luma-preserving on the *background*, so
        // the shadow lift below cannot turn a small cast correction into a
        // saturation change.
        final int red = (bytes[i] * mix(gainR)) >> 8;
        final int green = (bytes[i + 1] * mix(gainG)) >> 8;
        final int blue = (bytes[i + 2] * mix(gainB)) >> 8;
        final int luma = (red * 299 + green * 587 + blue * 114) ~/ 1000;

        out[dest] = ((luma * lf + (red - luma) * cf + 128) >> 8).clamp(0, 255);
        out[dest + 1] = ((luma * lf + (green - luma) * cf + 128) >> 8).clamp(
          0,
          255,
        );
        out[dest + 2] = ((luma * lf + (blue - luma) * cf + 128) >> 8).clamp(
          0,
          255,
        );
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  /// Grey-world white balance and the ink anchor, composed into one pass.
  ///
  /// White balance is deliberately conservative: it only averages pixels that
  /// look like light or paper (warm/cool, low saturation), and gains are
  /// clamped. A page that is *mostly* pink has its white margins to anchor
  /// against; the pink itself is not allowed to vote, so it survives.
  ///
  /// The tonal stretch is applied as one multiplier per pixel rather than one
  /// per channel. The multiplier is also capped so the brightest channel never
  /// leaves 255 — a pink that is already near the top of the range brightens
  /// only until it would clip, instead of washing out to white.
  static img.Image toneMap(
    img.Image src, {
    double whitePoint = 236,
    double inkPercentile = 1,
    double strength = 0.4,
    double brightness = 1,
    double saturation = 1,
  }) {
    final int pixels = src.width * src.height;
    if (pixels == 0) {
      return src;
    }

    final img.Image source = _toRgb8(src);
    final int w = source.width;
    final int h = source.height;
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;

    // Sampling every fourth pixel is plenty for a grey-world average, and it
    // keeps this statistics pass at a quarter of the cost.
    double sumR = 0;
    double sumG = 0;
    double sumB = 0;
    int neutralCount = 0;
    final int sampleStep = 4;
    for (int y = 0; y < h; y += sampleStep) {
      final int row = y * stride;
      for (int x = 0; x < w; x += sampleStep) {
        final int i = row + x * 3;
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];
        final int hi = math.max(r, math.max(g, b));
        final int lo = math.min(r, math.min(g, b));
        final int saturation = hi <= 0 ? 0 : (hi - lo) * 100 ~/ hi;
        if (saturation > 24 || _isPigment(r, g, b)) {
          continue;
        }
        sumR += r;
        sumG += g;
        sumB += b;
        neutralCount++;
      }
    }

    double gainR = 1;
    double gainG = 1;
    double gainB = 1;
    final int sampled =
        ((w + sampleStep - 1) ~/ sampleStep) *
        ((h + sampleStep - 1) ~/ sampleStep);
    if (neutralCount * 8 >= sampled && neutralCount > 0) {
      final double meanR = sumR / neutralCount;
      final double meanG = sumG / neutralCount;
      final double meanB = sumB / neutralCount;
      final double target = (meanR + meanG + meanB) / 3;
      gainR = _balance(target, meanR, strength);
      gainG = _balance(target, meanG, strength);
      gainB = _balance(target, meanB, strength);
    }

    final Int32List gainTableR = Int32List(256);
    final Int32List gainTableG = Int32List(256);
    final Int32List gainTableB = Int32List(256);
    for (int i = 0; i < 256; i++) {
      gainTableR[i] = (i * gainR).round().clamp(0, 255);
      gainTableG[i] = (i * gainG).round().clamp(0, 255);
      gainTableB[i] = (i * gainB).round().clamp(0, 255);
    }

    // Histogram of the white-balanced page, and a second one restricted to
    // paper-like pixels: a pink page must take its white point from its white
    // margins, not from the pink.
    final Int32List histogram = Int32List(256);
    final Int32List paperHistogram = Int32List(256);
    int paperCount = 0;
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];
        final int br = gainTableR[r];
        final int bg = gainTableG[g];
        final int bb = gainTableB[b];
        final int luma = (br * 299 + bg * 587 + bb * 114) ~/ 1000;
        histogram[luma]++;

        final int hi = math.max(r, math.max(g, b));
        final int lo = math.min(r, math.min(g, b));
        final int saturation = hi <= 0 ? 0 : (hi - lo) * 100 ~/ hi;
        if (saturation <= 28 && !_isPigment(r, g, b)) {
          paperHistogram[luma]++;
          paperCount++;
        }
      }
    }

    final int black = _percentile(histogram, pixels, inkPercentile);
    int paper = _percentile(
      paperCount * 6 >= pixels ? paperHistogram : histogram,
      paperCount * 6 >= pixels ? paperCount : pixels,
      55,
    );

    // A blank page has no ink to anchor to; brightening it would only blow out
    // the paper, so it keeps the white balance alone.
    final double white = paper >= 120 && paper <= 252
        ? paper.toDouble()
        : whitePoint;
    final bool anchor = black <= white * 0.62;
    final double scale = anchor
        ? (255 / (white - black) * brightness).clamp(0.85, 2.6)
        : 1.0;

    final Uint8List out = Uint8List(w * h * 3);
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int outRow = y * w * 3;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int dest = outRow + x * 3;
        final int r = gainTableR[bytes[i]];
        final int g = gainTableG[bytes[i + 1]];
        final int b = gainTableB[bytes[i + 2]];

        final int luma = (r * 299 + g * 587 + b * 114) ~/ 1000;
        final int mapped = ((luma - black) * scale).round().clamp(0, 255);
        // Without ink there is no interval to stretch: `mapped` would be zero
        // for the whole page and turn blank paper black. Leave those pixels at
        // their white-balanced value instead.
        double multiplier = !anchor || luma <= 0 ? 1.0 : mapped / luma;

        // Keep the hue: never scale past the point where the brightest channel
        // clips. Bright pigment then simply keeps its colour.
        final int maxChannel = math.max(r, math.max(g, b));
        if (maxChannel > 0) {
          final double cap = 255 / maxChannel;
          if (multiplier > cap) {
            multiplier = cap;
          }
        }

        int red = (r * multiplier).round().clamp(0, 255);
        int green = (g * multiplier).round().clamp(0, 255);
        int blue = (b * multiplier).round().clamp(0, 255);

        if (saturation != 1) {
          // Expand chroma around the pixel's own luminance. The factor is the
          // requested one unless a channel would leave [0, 255]; in that case
          // it is reduced for this pixel so the hue cannot shift. Reducing
          // rather than clipping is what keeps a bright red block red instead
          // of turning its highlights white.
          final double luma = (red * 299 + green * 587 + blue * 114) / 1000;
          int up = 0;
          int down = 0;
          final int dr = red - luma.round();
          final int dg = green - luma.round();
          final int db = blue - luma.round();
          final int peak = math.max(dr, math.max(dg, db));
          final int trough = math.min(dr, math.min(dg, db));
          if (peak > up) {
            up = peak;
          }
          if (-trough > down) {
            down = -trough;
          }

          // Grey pixels have no chroma to expand, only noise. Ramping the
          // expansion in with existing chroma is what keeps a slightly
          // shadowed area from turning into coloured blotches: a real colour
          // block or a pink form is far past this threshold and still gets the
          // full 1.5x.
          //
          // The ramp starts well above zero because paper is never neutral: a
          // capture of white paper carries several levels of chroma from the
          // light, the sensor and its own texture, and starting the expansion
          // at 6 turned those few levels into the coloured clouds that made a
          // plain cover look stained. Ink and pigment sit far beyond 40, so
          // they still get the whole 1.5x.
          final int peakChroma = math.max(up, down);
          final double presence = ((peakChroma - 16) / 24).clamp(0.0, 1.0);
          double factor = 1 + (saturation - 1) * presence;
          final int lumaRound = luma.round();
          if (up > 0) {
            final double room = (255 - lumaRound) / up;
            if (room < factor) {
              factor = room;
            }
          }
          if (down > 0) {
            final double room = lumaRound / down;
            if (room < factor) {
              factor = room;
            }
          }
          if (factor < 1) {
            factor = 1;
          }
          if (factor > 1) {
            red = (lumaRound + (red - lumaRound) * factor).round().clamp(
              0,
              255,
            );
            green = (lumaRound + (green - lumaRound) * factor).round().clamp(
              0,
              255,
            );
            blue = (lumaRound + (blue - lumaRound) * factor).round().clamp(
              0,
              255,
            );
          }
        }

        out[dest] = red;
        out[dest + 1] = green;
        out[dest + 2] = blue;
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  /// Grey-world assumption: pull the average colour towards neutral. Strength
  /// is deliberately partial so a deliberately coloured document survives.
  static img.Image whiteBalance(img.Image src, {double strength = 0.4}) {
    final img.Image source = _toRgb8(src);
    final int w = source.width;
    final int h = source.height;
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;

    double sumR = 0;
    double sumG = 0;
    double sumB = 0;
    int samples = 0;

    for (int y = 0; y < h; y += 2) {
      final int row = y * stride;
      for (int x = 0; x < w; x += 2) {
        final int i = row + x * 3;
        final int r = bytes[i];
        final int g = bytes[i + 1];
        final int b = bytes[i + 2];
        final int hi = math.max(r, math.max(g, b));
        final int lo = math.min(r, math.min(g, b));
        final int saturation = hi <= 0 ? 0 : (hi - lo) * 100 ~/ hi;
        if (saturation > 24 || _isPigment(r, g, b)) {
          continue;
        }
        sumR += r;
        sumG += g;
        sumB += b;
        samples++;
      }
    }
    if (samples == 0) {
      return source;
    }

    final double meanR = sumR / samples;
    final double meanG = sumG / samples;
    final double meanB = sumB / samples;
    final double target = (meanR + meanG + meanB) / 3;

    final double gainR = _balance(target, meanR, strength);
    final double gainG = _balance(target, meanG, strength);
    final double gainB = _balance(target, meanB, strength);

    if (gainR == 1 && gainG == 1 && gainB == 1) {
      return source;
    }

    return _applyGains(source, gainR, gainG, gainB);
  }

  /// Anchors paper at white and maps real ink to black.
  ///
  /// Unlike a percentile stretch of the whole histogram, a blank page has no
  /// ink to find, and is left untouched instead of being crushed.
  static img.Image stretchInk(
    img.Image src, {
    double whitePoint = 236,
    double inkPercentile = 1,
  }) {
    return toneMap(
      src,
      whitePoint: whitePoint,
      inkPercentile: inkPercentile,
      strength: 0,
    );
  }

  /// Unsharp mask: adds back a fraction of the local detail removed by a
  /// small blur. Far less halo-prone than a fixed convolution kernel.
  ///
  /// A five-point blur is used instead of a separable Gaussian: it is one pass,
  /// integer-only, and visually indistinguishable at this radius.
  ///
  /// The detail is measured on luminance and added, unchanged, to all three
  /// channels. Sharpening R, G and B independently sharpens colour edges too,
  /// which is what used to leave cyan and magenta rims around black text and
  /// exaggerate colour noise in shadow; one luminance delta cannot shift hue.
  ///
  /// With [asymmetric] the detail is shaped the way CamScanner's own sharpener
  /// shapes it: a pixel *darker* than its neighbourhood by more than 20 levels
  /// keeps twice its detail, a difference between 10 and 20 levels is kept as
  /// is, and anything lighter than that is halved. Ink strokes therefore get
  /// darker without the white rim that a symmetric unsharp leaves on paper.
  static img.Image sharpen(
    img.Image src, {
    double amount = 0.45,
    bool asymmetric = false,
  }) {
    if (amount <= 0) {
      return src;
    }

    final img.Image source = _toRgb8(src);
    final int w = source.width;
    final int h = source.height;
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;
    final int amount256 = (amount * 256).round();

    final Uint8List luma = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int lumaRow = y * w;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        luma[lumaRow + x] =
            (bytes[i] * 299 + bytes[i + 1] * 587 + bytes[i + 2] * 114) ~/ 1000;
      }
    }

    final Uint8List out = Uint8List(w * h * 3);
    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int outRow = y * w * 3;
      final int lumaRow = y * w;
      final int lumaUp = (y > 0 ? y - 1 : y) * w;
      final int lumaDown = (y < h - 1 ? y + 1 : y) * w;

      for (int x = 0; x < w; x++) {
        final int centre = luma[lumaRow + x];
        final int soft =
            (luma[lumaRow + (x > 0 ? x - 1 : x)] +
                luma[lumaRow + (x < w - 1 ? x + 1 : x)] +
                luma[lumaUp + x] +
                luma[lumaDown + x] +
                centre * 2) ~/
            6;
        int detail = centre - soft;
        if (asymmetric) {
          if (detail < -20) {
            detail *= 2;
          } else if (detail >= -10) {
            detail ~/= 2;
          }
        }
        int delta = detail * amount256 ~/ 256;
        if (delta > 0 && centre > 200) {
          // Never brighten paper towards white. The light side of an ink stroke
          // always has positive detail, and adding even half of it is what
          // leaves a one-pixel white rim around every letter -- a glow around
          // the text, seen against paper that is not quite that white.
          delta = delta * (255 - centre) ~/ 55;
        }
        final int i = row + x * 3;
        final int dest = outRow + x * 3;
        out[dest] = (bytes[i] + delta).clamp(0, 255);
        out[dest + 1] = (bytes[i + 1] + delta).clamp(0, 255);
        out[dest + 2] = (bytes[i + 2] + delta).clamp(0, 255);
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  // ------------------------------------------------------------------ utils

  static img.Image _toRgb8(img.Image src) {
    if (src.format == img.Format.uint8 && src.numChannels == 3) {
      return src;
    }
    return src.convert(format: img.Format.uint8, numChannels: 3);
  }

  static img.Image _toGray(img.Image src) {
    final img.Image source = _toRgb8(src);
    final int w = source.width;
    final int h = source.height;
    final Uint8List bytes = source.toUint8List();
    final int stride = source.rowStride;
    final Uint8List out = Uint8List(w * h * 3);

    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int outRow = y * w * 3;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int value =
            (bytes[i] * 299 + bytes[i + 1] * 587 + bytes[i + 2] * 114) ~/ 1000;
        final int dest = outRow + x * 3;
        out[dest] = value;
        out[dest + 1] = value;
        out[dest + 2] = value;
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  static img.Image _applyGains(
    img.Image src,
    double gainR,
    double gainG,
    double gainB,
  ) {
    final int w = src.width;
    final int h = src.height;
    final Uint8List bytes = src.toUint8List();
    final int stride = src.rowStride;
    final Uint8List out = Uint8List(w * h * 3);

    final Int32List tableR = Int32List(256);
    final Int32List tableG = Int32List(256);
    final Int32List tableB = Int32List(256);
    for (int i = 0; i < 256; i++) {
      tableR[i] = (i * gainR).round().clamp(0, 255);
      tableG[i] = (i * gainG).round().clamp(0, 255);
      tableB[i] = (i * gainB).round().clamp(0, 255);
    }

    for (int y = 0; y < h; y++) {
      final int row = y * stride;
      final int outRow = y * w * 3;
      for (int x = 0; x < w; x++) {
        final int i = row + x * 3;
        final int dest = outRow + x * 3;
        out[dest] = tableR[bytes[i]];
        out[dest + 1] = tableG[bytes[i + 1]];
        out[dest + 2] = tableB[bytes[i + 2]];
      }
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  /// Returns the histogram value at [percent] of the sample population.
  ///
  /// The histogram has 256 bins and [total] must match the number of samples
  /// used to build it. Percentiles are clamped to at least one sample so the
  /// first occupied bin is returned even for very small images.
  static int _percentile(List<int> histogram, int total, double percent) {
    if (total <= 0 || histogram.isEmpty) {
      return 0;
    }

    final int wanted = (total * percent / 100).round().clamp(1, total);
    int accumulated = 0;
    for (int i = 0; i < histogram.length; i++) {
      accumulated += histogram[i];
      if (accumulated >= wanted) {
        return i;
      }
    }
    return histogram.length - 1;
  }

  /// True when the middle channel sits clearly above or below both of the
  /// others: a green or magenta cast of pigment rather than a plausible light
  /// source. A one-level rounding difference must not qualify, or a perfectly
  /// neutral page can drop out of its own white-point estimate.
  static bool _isPigment(int r, int g, int b) {
    return math.min(r - g, b - g) > 2 || math.min(g - r, g - b) > 2;
  }

  /// How much a background colour may be trusted as light rather than pigment.
  ///
  /// This used to measure only how far red and blue sat *above green*, which
  /// is the shape of a magenta pigment -- but it is also the shape of a page
  /// under a pink or tungsten light, and a cyan cast was never penalised at
  /// all. A pink-lit page therefore kept its cast forever while a cyan-lit one
  /// was corrected, which is why a white cover could come back with pink
  /// clouds on one side. Saturation is symmetric and still separates the two:
  /// light, paper and cream sit under 10 %, while printed pink, gold or a
  /// coloured form are far past 16 %.
  static double _pigmentConfidence(int r, int g, int b) {
    final int hi = math.max(r, math.max(g, b));
    final int lo = math.min(r, math.min(g, b));
    if (hi <= 1) {
      return 1;
    }
    final double saturation = (hi - lo) / hi;
    return 1 - ((saturation - 0.08) / 0.12).clamp(0.0, 1.0);
  }

  static double _balance(double target, double mean, double strength) {
    if (mean < 1) {
      return 1;
    }
    final double blended = 1 + (target / mean - 1) * strength;
    return blended.clamp(0.9, 1.12);
  }

  /// Box blur of `value - reference`, averaged only over cells that carry a
  /// weight. Cells with a zero weight are ignored rather than pulling the
  /// result towards zero, and a window with no weighted cell at all comes out
  /// neutral.
  ///
  /// This is how the colour of the light is estimated: the brightness of a page
  /// changes quickly (that is the shadow being removed), its colour changes
  /// slowly, so the cast can be smoothed over a much wider area than the
  /// brightness without losing the shadow's shape.
  static Int32List _weightedBlur(
    Int32List value,
    Int32List reference,
    Int32List weight,
    int width,
    int height,
    int radius,
  ) {
    final int n = width * height;
    final Int32List difference = Int32List(n);
    for (int i = 0; i < n; i++) {
      difference[i] = value[i] - reference[i];
    }

    final Int32List horizontal = Int32List(n);
    final Int32List horizontalWeight = Int32List(n);
    for (int y = 0; y < height; y++) {
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        int sum = 0;
        int total = 0;
        for (int dx = -radius; dx <= radius; dx++) {
          final int px = x + dx;
          if (px < 0 || px >= width) {
            continue;
          }
          final int w = weight[row + px];
          if (w == 0) {
            continue;
          }
          sum += difference[row + px] * w;
          total += w;
        }
        horizontal[row + x] = sum;
        horizontalWeight[row + x] = total;
      }
    }

    final Int32List out = Int32List(n);
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        int sum = 0;
        int total = 0;
        for (int dy = -radius; dy <= radius; dy++) {
          final int py = y + dy;
          if (py < 0 || py >= height) {
            continue;
          }
          sum += horizontal[py * width + x];
          total += horizontalWeight[py * width + x];
        }
        out[y * width + x] = total == 0 ? 0 : sum ~/ total;
      }
    }
    return out;
  }

  static Int32List _dilateInt(
    Int32List source,
    int width,
    int height,
    int radius,
  ) {
    final Int32List out = Int32List(width * height);
    for (int y = 0; y < height; y++) {
      final int y0 = y - radius < 0 ? 0 : y - radius;
      final int y1 = y + radius >= height ? height - 1 : y + radius;
      for (int x = 0; x < width; x++) {
        final int x0 = x - radius < 0 ? 0 : x - radius;
        final int x1 = x + radius >= width ? width - 1 : x + radius;
        int best = 0;
        for (int py = y0; py <= y1; py++) {
          final int row = py * width;
          for (int px = x0; px <= x1; px++) {
            final int value = source[row + px];
            if (value > best) {
              best = value;
            }
          }
        }
        out[y * width + x] = best;
      }
    }
    return out;
  }

  static Int32List _boxBlurInt(
    Int32List source,
    int width,
    int height,
    int radius,
  ) {
    final Int32List horizontal = Int32List(width * height);
    for (int y = 0; y < height; y++) {
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        int acc = 0;
        int n = 0;
        for (int dx = -radius; dx <= radius; dx++) {
          final int px = x + dx;
          if (px < 0 || px >= width) {
            continue;
          }
          acc += source[row + px];
          n++;
        }
        horizontal[row + x] = acc ~/ n;
      }
    }

    final Int32List vertical = Int32List(width * height);
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        int acc = 0;
        int n = 0;
        for (int dy = -radius; dy <= radius; dy++) {
          final int py = y + dy;
          if (py < 0 || py >= height) {
            continue;
          }
          acc += horizontal[py * width + x];
          n++;
        }
        vertical[y * width + x] = acc ~/ n;
      }
    }
    return vertical;
  }
}
