import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/models/save_quality.dart';
import 'package:scanner_app/models/scan_document.dart';
import 'package:scanner_app/models/scan_preset.dart';
import 'package:scanner_app/services/pdf_builder.dart';
import 'package:scanner_app/services/pdf_estimator.dart';
import 'package:scanner_app/services/scan_store.dart';
import 'package:scanner_app/theme/app_theme.dart';
import 'package:scanner_app/widgets/document_details.dart';
import 'package:scanner_app/widgets/document_tile.dart';

/// A throwaway library directory, with `path_provider` pointed at it so the
/// store writes real files exactly as it does on the device.
Directory _mockLibrary() {
  final Directory temp = Directory.systemTemp.createTempSync('torascan_pdf_');
  addTearDown(() {
    try {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    } catch (_) {
      // A pending write on Windows can hold the directory briefly.
    }
  });
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => temp.path,
      );
  return temp;
}

/// A phone-sized surface, for the widget test only.
void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// A page with enough noise that the file size is worth measuring: a flat white
/// sheet would compress to nothing at any quality and prove nothing.
Uint8List _noisyPage(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  int seed = 0x2F6E2B1;
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      final int grain = 190 + (seed >> 16) % 55;
      final int line = (y % 37) < 7 ? grain - 120 : grain;
      image.setPixelRgb(x, y, line, line, line - 4);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 92));
}

/// One scan with a real page file, a real PDF, and a size worth measuring.
Future<ScanDocument> _oneScan(Directory dir) async {
  final String original = '${dir.path}${Platform.pathSeparator}orig_01.jpg';
  final String page = '${dir.path}${Platform.pathSeparator}page_01.jpg';
  final String pdf = '${dir.path}${Platform.pathSeparator}scan.pdf';
  final Uint8List big = _noisyPage(1600, 2200);
  await File(original).writeAsBytes(big, flush: true);
  await File(page).writeAsBytes(big, flush: true);
  await PdfBuilder.build(pagePaths: <String>[page], outputPath: pdf);

  return ScanDocument(
    id: 'doc-1',
    title: 'Kwitansi',
    pagePaths: <String>[page],
    originalPaths: <String>[original],
    pagePresets: <ScanPreset>[ScanPreset.none],
    pageCrops: <CropQuad>[CropQuad.full()],
    pdfPath: pdf,
    createdAt: DateTime(2026, 11, 1),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('compressing rebuilds the pages and the PDF smaller', () async {
    final Directory dir = _mockLibrary();

    final ScanStore store = ScanStore();
    final String original = '${dir.path}${Platform.pathSeparator}orig_01.jpg';
    final String page = '${dir.path}${Platform.pathSeparator}page_01.jpg';
    final String pdf = '${dir.path}${Platform.pathSeparator}scan.pdf';
    final Uint8List big = _noisyPage(1600, 2200);
    await File(original).writeAsBytes(big, flush: true);
    await File(page).writeAsBytes(big, flush: true);
    await PdfBuilder.build(pagePaths: <String>[page], outputPath: pdf);

    final ScanDocument doc = ScanDocument(
      id: 'doc-1',
      title: 'Kwitansi',
      pagePaths: <String>[page],
      originalPaths: <String>[original],
      pagePresets: <ScanPreset>[ScanPreset.none],
      pageCrops: <CropQuad>[CropQuad.full()],
      pdfPath: pdf,
      createdAt: DateTime(2026, 11, 1),
    );
    await store.add(doc);

    final int before = await File(pdf).length();
    final PdfCompression result = await store.compressPdf(
      doc,
      SaveQuality.small,
    );
    final int after = await File(pdf).length();

    expect(result.before, before);
    expect(result.after, after);
    expect(after, lessThan(before), reason: 'the PDF should get smaller');
    expect(result.shrank, isTrue);
    expect(doc.quality, SaveQuality.small);

    // The page itself is now the smaller size the level asks for.
    final img.Image written = img.decodeJpg(await File(page).readAsBytes())!;
    expect(written.height, SaveQuality.small.maxEdge);

    // Still a PDF, and the choice survived a reload of the index.
    final Uint8List bytes = await File(pdf).readAsBytes();
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    final List<ScanDocument> reloaded = await store.load();
    expect(reloaded.single.quality, SaveQuality.small);
  });

  testWidgets('the three-dot menu offers Compress PDF', (
    WidgetTester tester,
  ) async {
    _phone(tester);
    _mockLibrary();

    bool compressed = false;
    final ScanDocument doc = ScanDocument(
      id: 'doc-2',
      title: 'Uji Mutu',
      pagePaths: <String>['a.jpg'],
      originalPaths: <String>['a.jpg'],
      pagePresets: <ScanPreset>[ScanPreset.auto],
      pdfPath: 'a.pdf',
      createdAt: DateTime(2026, 11, 2),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DocumentTile(
            document: doc,
            subtitle: '1 page',
            onTap: () {},
            onShare: () {},
            onShareJpg: () {},
            onCompress: () => compressed = true,
            onDetails: () {},
            onRename: () {},
            onCopy: () {},
            onMove: () {},
            onDelete: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();

    expect(find.text('Compress PDF'), findsOneWidget);

    // Details is a look, not an action: it sits last, after Delete.
    final List<String> order = tester
        .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
        .map((PopupMenuItem<String> item) => item.value!)
        .toList();
    expect(order.last, 'details');

    await tester.tap(find.text('Compress PDF'));
    await tester.pumpAndSettle();

    expect(compressed, isTrue);
  });

  test(
    'the estimate is measured, and the smaller levels read smaller',
    () async {
      final Directory dir = _mockLibrary();
      final ScanDocument doc = await _oneScan(dir);

      final Map<SaveQuality, int> estimate = await PdfEstimator.estimate(doc);

      expect(estimate.length, SaveQuality.values.length);
      expect(estimate[SaveQuality.original]!, greaterThan(0));
      expect(
        estimate[SaveQuality.small]!,
        lessThan(estimate[SaveQuality.original]!),
        reason: 'a smaller page has to estimate smaller',
      );
      expect(
        estimate[SaveQuality.high]!,
        greaterThanOrEqualTo(estimate[SaveQuality.balanced]!),
      );
    },
  );

  testWidgets('details report the page count and the file size', (
    WidgetTester tester,
  ) async {
    _phone(tester);
    final Directory dir = _mockLibrary();
    late ScanDocument doc;
    late ScanStore store;

    await tester.runAsync(() async {
      store = ScanStore();
      doc = await _oneScan(dir);
      await store.add(doc);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => DocumentDetails.show(
                    context,
                    doc,
                    store: store,
                    folderName: 'BBM Nov',
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();

    await tester.runAsync(() async {
      await tester.tap(find.text('open'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    await tester.pump();

    expect(find.text('DETAILS'), findsOneWidget);
    expect(find.text('Kwitansi'), findsOneWidget);
    expect(find.text('BBM Nov'), findsOneWidget);
    expect(find.text('PAGES'), findsOneWidget);
    expect(find.text('1 · page'), findsOneWidget);
    // The PDF is on disk, so the size is a real number, not "Missing".
    expect(find.text('Missing'), findsNothing);
  });
}
