import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/main.dart';
import 'package:scanner_app/screens/home_screen.dart';

/// The build mark: the masthead says the app carries the Rust core. Plain text
/// — a label, not a control.
Future<void> _pumpApp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(const ToraScanApp());
  await tester.pump();
}

Directory _useTempDocuments() {
  final Directory temp = Directory.systemTemp.createTempSync('torascan_badge_');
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

void main() {
  testWidgets('the masthead carries the build mark', (
    WidgetTester tester,
  ) async {
    _useTempDocuments();

    await tester.runAsync(() async {
      await _pumpApp(tester);
      await tester.tap(find.text('Use private storage instead'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    await tester.pump();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text('RUST'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
