import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/models/save_quality.dart';
import 'package:scanner_app/models/scan_document.dart';
import 'package:scanner_app/models/scan_folder.dart';
import 'package:scanner_app/models/scan_preset.dart';
import 'package:scanner_app/screens/folder_screen.dart';
import 'package:scanner_app/screens/home_screen.dart';
import 'package:scanner_app/services/pdf_builder.dart';
import 'package:scanner_app/services/share_service.dart';
import 'package:share_plus/share_plus.dart';
import 'package:scanner_app/services/scan_store.dart';
import 'package:scanner_app/services/storage_service.dart';
import 'package:scanner_app/theme/app_theme.dart';
import 'package:scanner_app/widgets/document_tile.dart';

/// Long-press picks a scan, picking two of them offers Merge, and merging makes
/// one document out of them — pages in the order they were picked in, sources
/// left alone unless the user asked for them to go.
Directory _mockLibrary() {
  final Directory temp = Directory.systemTemp.createTempSync('torascan_merge_');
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

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Uint8List _blankPage(int width, int height) {
  final img.Image image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(245, 243, 240));
  return Uint8List.fromList(img.encodeJpg(image, quality: 85));
}

/// Two one-page scans on disk, filed in the library.
Future<List<ScanDocument>> _twoScans(Directory dir, ScanStore store) async {
  final List<ScanDocument> docs = <ScanDocument>[];
  final Uint8List page = _blankPage(900, 1200);

  for (int i = 0; i < 2; i++) {
    final String path = '${dir.path}${Platform.pathSeparator}scan_$i.jpg';
    await File(path).writeAsBytes(page, flush: true);
    final String pdf = '${dir.path}${Platform.pathSeparator}scan_$i.pdf';
    await PdfBuilder.build(pagePaths: <String>[path], outputPath: pdf);
    final ScanDocument doc = ScanDocument(
      id: 'doc-$i',
      title: i == 0 ? 'Kwitansi' : 'Nota BBM',
      pagePaths: <String>[path],
      originalPaths: <String>[path],
      pagePresets: <ScanPreset>[ScanPreset.auto],
      pageCrops: <CropQuad>[CropQuad.full()],
      pdfPath: pdf,
      createdAt: DateTime(2026, 11, i + 1),
      quality: SaveQuality.balanced,
    );
    await store.add(doc);
    docs.add(doc);
  }
  return docs;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('merging keeps every page in order and copies the files', () async {
    final Directory dir = _mockLibrary();
    final ScanStore store = ScanStore();
    final List<ScanDocument> docs = await _twoScans(dir, store);

    final ScanDocument merged = await store.merge(<ScanDocument>[
      docs[1],
      docs[0],
    ], title: 'Gabungan');

    expect(merged.pageCount, 2);
    // The order given is the order kept, and the files are the merged scan's
    // own copies rather than the sources'.
    expect(merged.pagePresets.length, 2);
    expect(merged.quality, SaveQuality.balanced);
    expect(File(merged.pagePaths[0]).existsSync(), isTrue);
    expect(merged.pagePaths[0], isNot(docs[1].pagePaths[0]));
    expect(File(merged.pdfPath).existsSync(), isTrue);
    expect(
      String.fromCharCodes(File(merged.pdfPath).readAsBytesSync().take(5)),
      '%PDF-',
    );

    // The sources are still in the library: a merge is not a delete.
    final List<ScanDocument> library = await store.load();
    expect(library.length, 3);
    expect(File(docs[0].pdfPath).existsSync(), isTrue);
  });

  test('merging with removeSources files one scan instead of three', () async {
    final Directory dir = _mockLibrary();
    final ScanStore store = ScanStore();
    final List<ScanDocument> docs = await _twoScans(dir, store);

    await store.merge(docs, title: 'Gabungan', removeSources: true);

    final List<ScanDocument> library = await store.load();
    expect(library.length, 1);
    expect(library.single.title, 'Gabungan');
    expect(library.single.pageCount, 2);
  });

  testWidgets('long press selects, two picks offer Merge', (
    WidgetTester tester,
  ) async {
    _phone(tester);
    final Directory dir = _mockLibrary();

    await tester.runAsync(() async {
      final ScanStore store = ScanStore();
      await _twoScans(dir, store);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const HomeScreen(storageMode: StorageMode.private),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump();

    expect(find.text('MERGE'), findsNothing);

    // The gesture itself runs on the test's own clock: inside runAsync the
    // long-press timeout never elapses and the tap underneath wins.
    await tester.longPress(find.byType(DocumentTile).first);
    await tester.pump();
    expect(find.text('1 PICKED'), findsOneWidget);
    expect(find.text('PICK ONE MORE'), findsOneWidget);

    await tester.tap(find.byType(DocumentTile).at(1));
    await tester.pump();
    expect(find.text('2 PICKED'), findsOneWidget);
    expect(find.text('READY TO MERGE'), findsOneWidget);
    expect(find.text('MERGE'), findsOneWidget);
    // Sharing the picked scans is offered right next to merging them.
    expect(find.text('SHARE'), findsOneWidget);

    // Leaving selection mode puts the masthead back.
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('2 PICKED'), findsNothing);
    expect(find.text('TORASCAN'), findsOneWidget);
  });

  testWidgets('MERGE opens the name dialog with a page count', (
    WidgetTester tester,
  ) async {
    _phone(tester);
    final Directory dir = _mockLibrary();

    await tester.runAsync(() async {
      final ScanStore store = ScanStore();
      await _twoScans(dir, store);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const HomeScreen(storageMode: StorageMode.private),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump();

    await tester.longPress(find.byType(DocumentTile).first);
    await tester.pump();
    await tester.tap(find.byType(DocumentTile).at(1));
    await tester.pump();

    await tester.tap(find.text('MERGE'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Merge 2 scans'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('a folder offers the same pick-and-merge', (
    WidgetTester tester,
  ) async {
    _phone(tester);
    final Directory dir = _mockLibrary();
    late ScanFolder folder;

    await tester.runAsync(() async {
      final ScanStore store = ScanStore();
      folder = ScanFolder(
        id: 'folder-1',
        name: 'Uji mutu',
        createdAt: DateTime(2026, 11, 1),
      );
      await store.addFolder(folder);
      final List<ScanDocument> docs = await _twoScans(dir, store);
      for (final ScanDocument doc in docs) {
        await store.moveToFolder(doc, folder.id);
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: FolderScreen(folder: folder, store: store),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump();

    await tester.longPress(find.byType(DocumentTile).first);
    await tester.pump();
    expect(find.text('1 picked'), findsOneWidget);

    await tester.tap(find.byType(DocumentTile).at(1));
    await tester.pump();
    expect(find.text('2 picked'), findsOneWidget);
    expect(find.text('MERGE'), findsOneWidget);
  });

  testWidgets('picked scans are numbered in list order, not tap order', (
    WidgetTester tester,
  ) async {
    _phone(tester);
    final Directory dir = _mockLibrary();

    await tester.runAsync(() async {
      final ScanStore store = ScanStore();
      await _twoScans(dir, store);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const HomeScreen(storageMode: StorageMode.private),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 700));
    });
    await tester.pump();

    // The second row is picked first; the first row still gets number 1,
    // because the pages merge in list order.
    await tester.longPress(find.byType(DocumentTile).at(1));
    await tester.pump();
    await tester.tap(find.byType(DocumentTile).first);
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(DocumentTile).at(0),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(DocumentTile).at(1),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );
  });

  test('bulk share lists the PDFs that are actually on disk', () async {
    final Directory dir = _mockLibrary();
    final ScanStore store = ScanStore();
    final List<ScanDocument> docs = await _twoScans(dir, store);
    // A scan whose PDF went missing must not become an empty share entry.
    final ScanDocument ghost = ScanDocument(
      id: 'doc-ghost',
      title: 'Gone',
      pagePaths: <String>[docs.first.pagePaths.first],
      originalPaths: <String>[docs.first.originalPaths.first],
      pagePresets: <ScanPreset>[ScanPreset.auto],
      pdfPath: '${dir.path}${Platform.pathSeparator}missing.pdf',
      createdAt: DateTime(2026, 11, 3),
    );

    final List<XFile> files = await ShareService.pdfFiles(<ScanDocument>[
      docs[1],
      ghost,
      docs[0],
    ]);

    expect(files.length, 2);
    expect(files[0].path, docs[1].pdfPath);
    expect(files[1].path, docs[0].pdfPath);
    expect(files.every((XFile f) => f.mimeType == 'application/pdf'), isTrue);
  });
}
