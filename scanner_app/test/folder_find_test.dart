import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/models/scan_document.dart';
import 'package:scanner_app/models/scan_folder.dart';
import 'package:scanner_app/models/scan_preset.dart';
import 'package:scanner_app/screens/folder_screen.dart';
import 'package:scanner_app/screens/home_screen.dart';
import 'package:scanner_app/services/scan_store.dart';
import 'package:scanner_app/services/storage_service.dart';
import 'package:scanner_app/theme/app_theme.dart';
import 'package:scanner_app/widgets/folder_list_sheet.dart';

/// A folder is a place in the library, so it has to be reachable two ways: from
/// the full folder list behind ALL, and from a search by its name.
Directory _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  final Directory temp = Directory.systemTemp.createTempSync(
    'torascan_folder_',
  );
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

ScanDocument _doc(String title, int day, {String? folderId}) => ScanDocument(
  id: 'doc-$day',
  title: title,
  // The thumbnail does not need to exist; the tile draws its placeholder.
  pagePaths: <String>['$title.jpg'],
  originalPaths: <String>['$title.jpg'],
  pagePresets: <ScanPreset>[ScanPreset.auto],
  pdfPath: '$title.pdf',
  createdAt: DateTime(2026, 11, day),
  folderId: folderId,
);

/// A library with one filed folder, one scan inside it, and one unfiled scan.
Future<void> _openHome(WidgetTester tester) async {
  _phone(tester);

  await tester.runAsync(() async {
    final ScanStore store = ScanStore();
    final ScanFolder folder = ScanFolder(
      id: 'folder-bbm',
      name: 'BBM Nov',
      createdAt: DateTime(2026, 11, 1),
    );
    await store.addFolder(folder);
    await store.add(_doc('Nota BBM November', 4, folderId: folder.id));
    await store.add(_doc('Kwitansi Sewa', 3));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const HomeScreen(storageMode: StorageMode.private),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });
  await tester.pump();
}

/// Taps something that closes an overlay and pushes a route, then gives the
/// store time to answer before the screen is inspected. `pumpAndSettle` is no
/// use here: the folder screen shows a spinner while it reads the library.
Future<void> _openThrough(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
  });
  await tester.pump();
}

void main() {
  testWidgets('a folder opens straight from the ALL list', (
    WidgetTester tester,
  ) async {
    await _openHome(tester);

    await tester.tap(find.text('ALL'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(FolderListSheet), findsOneWidget);

    // A row is a way in, so tapping the name leaves the sheet for the folder.
    await _openThrough(
      tester,
      find.descendant(
        of: find.byType(FolderListSheet),
        matching: find.text('BBM Nov'),
      ),
    );

    expect(find.byType(FolderScreen), findsOneWidget);
    expect(find.byType(FolderListSheet), findsNothing);
  });

  testWidgets('a search by folder name finds the folder and opens it', (
    WidgetTester tester,
  ) async {
    await _openHome(tester);

    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'bbm');
    await tester.pump();

    // The folder section sits above the scans, and the filed scan still shows.
    expect(find.text('FOLDERS'), findsOneWidget);
    expect(find.text('BBM Nov'), findsOneWidget);
    expect(find.text('Nota BBM November'), findsOneWidget);

    await _openThrough(tester, find.text('BBM Nov'));

    expect(find.byType(FolderScreen), findsOneWidget);
  });

  testWidgets('the folder section leaves a scan-only search alone', (
    WidgetTester tester,
  ) async {
    await _openHome(tester);

    await tester.tap(find.byIcon(Icons.search));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'kwitansi');
    await tester.pump();

    expect(find.text('BBM Nov'), findsNothing);
    expect(find.text('Kwitansi Sewa'), findsOneWidget);
  });
}
