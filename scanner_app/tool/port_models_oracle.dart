// Records the document/folder/draft models as JSON cases for the Rust port.
//
//   dart run tool/port_models_oracle.dart
//
// These three files are the library's data contract: `.library/index.json` and
// `folders.json` are written from them, so the port has to reproduce the JSON
// byte for byte, key order included. The store's filesystem work stays Dart
// (ADR-011); only the models move.
import 'dart:convert';
import 'dart:io';

import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/models/document_draft.dart';
import 'package:scanner_app/models/save_quality.dart';
import 'package:scanner_app/models/scan_document.dart';
import 'package:scanner_app/models/scan_folder.dart';
import 'package:scanner_app/models/scan_preset.dart';

class Cases {
  final Map<String, List<Map<String, Object?>>> _byUnit =
      <String, List<Map<String, Object?>>>{};

  void add(String unit, String fn, Map<String, Object?> args, Object? out) {
    (_byUnit[unit] ??= <Map<String, Object?>>[]).add(<String, Object?>{
      'unit': unit,
      'fn': fn,
      'args': args,
      'out': out,
    });
  }

  void attempt(
    String unit,
    String fn,
    Map<String, Object?> args,
    Object? Function() body,
  ) {
    try {
      add(unit, fn, args, body());
    } catch (_) {
      add(unit, fn, args, <String, Object?>{'error': true});
    }
  }

  int get total => _byUnit.values
      .fold(0, (int n, List<Map<String, Object?>> l) => n + l.length);

  void write(Directory dir) {
    dir.createSync(recursive: true);
    for (final MapEntry<String, List<Map<String, Object?>>> e
        in _byUnit.entries) {
      final File file = File('${dir.path}${Platform.pathSeparator}${e.key}.jsonl');
      final StringBuffer buf = StringBuffer();
      for (final Map<String, Object?> c in e.value) {
        buf.writeln(jsonEncode(c));
      }
      file.writeAsStringSync(buf.toString());
      stdout.writeln('${e.key}.jsonl  ${e.value.length} cases');
    }
  }
}

/// Exactly the arguments the Dart constructor takes, so the Rust port can build
/// the same document and compare `to_json` against it.
Map<String, Object?> ctor(ScanDocument d) => <String, Object?>{
  'id': d.id,
  'title': d.title,
  'pagePaths': d.pagePaths,
  'originalPaths': d.originalPaths,
  'pagePresets': d.pagePresets.map((ScanPreset p) => p.name).toList(),
  'pageCrops': d.pageCrops.map((CropQuad q) => q.toJson()).toList(),
  'folderId': d.folderId,
  'quality': d.quality.name,
  'pdfPath': d.pdfPath,
  'createdAt': d.createdAt.toIso8601String(),
  'updatedAt': d.updatedAt.toIso8601String(),
};

/// The part of a document that a reorder or a removal changes, without the
/// timestamps: `touch()` reads the clock, so it cannot be recorded.
Map<String, Object?> summary(ScanDocument doc) => <String, Object?>{
  'pagePaths': doc.pagePaths,
  'originalPaths': doc.originalPaths,
  'pagePresets': doc.pagePresets.map((ScanPreset p) => p.name).toList(),
  'pageCrops': doc.pageCrops.map((CropQuad q) => q.toJson()).toList(),
  'pageCount': doc.pageCount,
};

Map<String, Object?> draftState(DocumentDraft draft) => <String, Object?>{
  'dirty': draft.dirty,
  'length': draft.length,
  'pages': <Object?>[
    for (final DraftPage p in draft.pages)
      <String, Object?>{
        'pagePath': p.pagePath,
        'originalPath': p.originalPath,
        'preset': p.preset.name,
        'sourcePreset': p.sourcePreset.name,
        'crop': p.crop.toJson(),
        'renderPath': p.renderPath,
        'isNew': p.isNew,
        'tempOriginalPath': p.tempOriginalPath,
        'displayPath': p.displayPath,
        'changed': p.changed,
      },
  ],
};

ScanDocument doc({
  required String id,
  required String title,
  int pages = 2,
  String? folderId,
  SaveQuality quality = SaveQuality.original,
  bool shortOriginals = false,
  bool shortPresets = false,
  bool shortCrops = false,
}) {
  final List<String> pagePaths = <String>[
    for (int i = 0; i < pages; i++) '.library/$id/pages/page_0${i + 1}.jpg',
  ];
  final List<String> originals = <String>[
    for (int i = 0; i < (shortOriginals && pages > 0 ? pages - 1 : pages); i++)
      '.library/$id/orig/page_0${i + 1}.jpg',
  ];
  final List<ScanPreset> presets = <ScanPreset>[
    for (int i = 0; i < (shortPresets && pages > 0 ? pages - 1 : pages); i++)
      ScanPreset.values[(i + 1) % ScanPreset.values.length],
  ];
  final List<CropQuad> crops = <CropQuad>[
    for (int i = 0; i < (shortCrops && pages > 0 ? pages - 1 : pages); i++)
      i.isEven
          ? CropQuad.full()
          : CropQuad.fromValues(
              <double>[0.1, 0.2, 0.9, 0.15, 0.95, 0.85, 0.05, 0.9],
              quarterTurns: 1,
            ),
  ];
  return ScanDocument(
    id: id,
    title: title,
    pagePaths: pagePaths,
    originalPaths: originals,
    pagePresets: presets,
    pageCrops: crops,
    folderId: folderId,
    quality: quality,
    pdfPath: 'ToraScan/Unsorted/$title.pdf',
    createdAt: DateTime.utc(2026, 10, 28, 15, 4, 5, 123, 456),
    updatedAt: DateTime.utc(2026, 10, 29, 8, 1, 2, 7, 0),
  );
}

void main() {
  final Cases cases = Cases();

  // ------------------------------------------------------------ documents
  final List<ScanDocument> docs = <ScanDocument>[
    doc(id: 'd1', title: 'Ajakak'),
    doc(id: 'd2', title: 'Kwitansi Sewa', pages: 5, folderId: 'f1'),
    doc(id: 'd3', title: 'Single', pages: 1, quality: SaveQuality.small),
    doc(id: 'd4', title: 'Empty', pages: 0),
    doc(id: 'd5', title: 'Short originals', pages: 3, shortOriginals: true),
    doc(id: 'd6', title: 'Short presets', pages: 3, shortPresets: true),
    doc(id: 'd7', title: 'Short crops', pages: 3, shortCrops: true),
    doc(id: 'd8', title: 'Named with / illegal : chars', pages: 2, folderId: 'f2'),
    doc(id: 'd9', title: 'Ünïcödé 📄', pages: 2, quality: SaveQuality.balanced),
  ];

  // A document built without crops: the constructor fills them to page count.
  final ScanDocument noCrops = ScanDocument(
    id: 'd10',
    title: 'No crops given',
    pagePaths: <String>['a.jpg', 'b.jpg', 'c.jpg'],
    originalPaths: <String>['oa.jpg', 'ob.jpg', 'oc.jpg'],
    pagePresets: <ScanPreset>[ScanPreset.auto, ScanPreset.colour, ScanPreset.none],
    pdfPath: 'ToraScan/Unsorted/No crops given.pdf',
    createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5, 6, 7),
  );
  docs.add(noCrops);

  for (final ScanDocument d in docs) {
    final Map<String, Object?> json = d.toJson();
    cases.add('scan_document', 'to_json', ctor(d), jsonEncode(json));
    // Round trip: the stored form has to come back unchanged.
    cases.attempt('scan_document', 'from_json', <String, Object?>{'json': json},
        () => jsonEncode(ScanDocument.fromJson(json).toJson()));
  }

  // from_json edge cases: missing keys, wrong types, mismatched lengths.
  final Map<String, Object?> base = docs.first.toJson();
  final List<Map<String, Object?>> payloads = <Map<String, Object?>>[
    base,
    <String, Object?>{...base}..remove('originalPaths'),
    <String, Object?>{...base}..remove('pagePresets'),
    <String, Object?>{...base}..remove('pageCrops'),
    <String, Object?>{...base}..remove('quality'),
    <String, Object?>{...base}..remove('updatedAt'),
    <String, Object?>{...base, 'folderId': null},
    <String, Object?>{...base, 'folderId': 'f9'},
    <String, Object?>{...base, 'quality': 'nonsense'},
    <String, Object?>{...base, 'quality': null},
    <String, Object?>{...base, 'pagePresets': <String>['auto', 'bogus']},
    <String, Object?>{...base, 'pagePresets': <String>['auto']},
    <String, Object?>{
      ...base,
      'pageCrops': <Object?>[
        <String, Object?>{
          'v': <double>[0.1, 0.2, 0.9, 0.15, 0.95, 0.85, 0.05, 0.9],
          'r': 2,
        },
        null,
      ],
    },
    <String, Object?>{...base, 'originalPaths': <String>['only-one']},
    <String, Object?>{...base}..remove('id'),
    <String, Object?>{...base}..remove('title'),
    <String, Object?>{...base}..remove('pagePaths'),
    <String, Object?>{...base}..remove('pdfPath'),
    <String, Object?>{...base}..remove('createdAt'),
    <String, Object?>{...base, 'pagePaths': <Object?>[]},
  ];
  for (final Map<String, Object?> payload in payloads) {
    cases.attempt('scan_document', 'from_json', <String, Object?>{'json': payload},
        () => jsonEncode(ScanDocument.fromJson(payload).toJson()));
  }

  // Page operations. The reorder also touches updatedAt, which reads the clock,
  // so only the page lists are recorded.
  for (final ScanDocument d in docs) {
    final int n = d.pageCount;
    for (final List<int> move in <List<int>>[
      <int>[0, 0],
      <int>[0, 1],
      <int>[1, 0],
      <int>[0, 2],
      <int>[2, 0],
      <int>[n - 1, 0],
      <int>[0, n - 1],
    ]) {
      if (move[0] >= n || move[1] > n) {
        continue;
      }
      cases.attempt('scan_document', 'reorder_pages', <String, Object?>{
        'doc': d.toJson(),
        'old': move[0],
        'new': move[1],
      }, () {
        final ScanDocument copy = ScanDocument.fromJson(d.toJson());
        copy.reorderPages(move[0], move[1]);
        return summary(copy);
      });
    }
    for (int index = -1; index <= n; index++) {
      cases.attempt('scan_document', 'remove_page', <String, Object?>{
        'doc': d.toJson(),
        'index': index,
      }, () {
        final ScanDocument copy = ScanDocument.fromJson(d.toJson());
        copy.removePage(index);
        return summary(copy);
      });
    }
    for (final List<int> order in <List<int>>[
      <int>[for (int i = 0; i < n; i++) i],
      <int>[for (int i = n - 1; i >= 0; i--) i],
      <int>[for (int i = 0; i < n; i++) i],
    ]) {
      cases.attempt('scan_document', 'apply_page_order', <String, Object?>{
        'doc': d.toJson(),
        'order': order,
      }, () {
        final ScanDocument copy = ScanDocument.fromJson(d.toJson());
        copy.applyPageOrder(order);
        return summary(copy);
      });
    }
    cases.attempt('scan_document', 'apply_page_order', <String, Object?>{
      'doc': d.toJson(),
      'order': <int>[0, 99],
    }, () {
      final ScanDocument copy = ScanDocument.fromJson(d.toJson());
      copy.applyPageOrder(<int>[0, 99]);
      return summary(copy);
    });
  }

  // -------------------------------------------------------------- folders
  final List<ScanFolder> folders = <ScanFolder>[
    ScanFolder(
      id: 'f1',
      name: 'Uji mutu',
      createdAt: DateTime.utc(2026, 9, 1, 10, 30, 0, 0, 0),
      colorIndex: 2,
    ),
    ScanFolder(
      id: 'f2',
      name: 'Invoices / 2026',
      createdAt: DateTime.utc(2026, 10, 28, 15, 4, 5, 123, 456),
    ),
    ScanFolder(
      id: 'f3',
      name: 'Ünïcödé 📁',
      createdAt: DateTime.utc(2025, 12, 31, 23, 59, 59, 999, 999),
      colorIndex: 9,
    ),
  ];
  for (final ScanFolder f in folders) {
    final Map<String, Object?> json = f.toJson();
    cases.add('scan_folder', 'to_json', <String, Object?>{
      'id': f.id,
      'name': f.name,
      'createdAt': f.createdAt.toIso8601String(),
      'colorIndex': f.colorIndex,
    }, jsonEncode(json));
    cases.attempt('scan_folder', 'from_json', <String, Object?>{'json': json},
        () => jsonEncode(ScanFolder.fromJson(json).toJson()));
  }
  final Map<String, Object?> folderBase = folders.first.toJson();
  for (final Map<String, Object?> payload in <Map<String, Object?>>[
    <String, Object?>{...folderBase}..remove('colorIndex'),
    <String, Object?>{...folderBase, 'colorIndex': null},
    <String, Object?>{...folderBase, 'colorIndex': 7.0},
    <String, Object?>{...folderBase}..remove('id'),
    <String, Object?>{...folderBase}..remove('createdAt'),
  ]) {
    cases.attempt('scan_folder', 'from_json', <String, Object?>{'json': payload},
        () => jsonEncode(ScanFolder.fromJson(payload).toJson()));
  }

  // --------------------------------------------------------------- drafts
  for (final ScanDocument d in docs) {
    cases.attempt('document_draft', 'from_document',
        <String, Object?>{'doc': d.toJson()}, () {
      return draftState(DocumentDraft.from(ScanDocument.fromJson(d.toJson())));
    });

    final int n = d.pageCount;
    if (n == 0) {
      continue;
    }
    final List<List<int>> orders = <List<int>>[
      <int>[for (int i = 0; i < n; i++) i],
      <int>[for (int i = n - 1; i >= 0; i--) i],
      <int>[for (int i = 0; i < n; i++) (i + 1) % n],
    ];
    for (final List<int> order in orders) {
      cases.attempt('document_draft', 'apply_order', <String, Object?>{
        'doc': d.toJson(),
        'order': order,
      }, () {
        final DocumentDraft draft = DocumentDraft.from(ScanDocument.fromJson(d.toJson()));
        draft.applyOrder(order);
        return draftState(draft);
      });
    }
    cases.attempt('document_draft', 'apply_order', <String, Object?>{
      'doc': d.toJson(),
      'order': <int>[0, 99],
    }, () {
      final DocumentDraft draft = DocumentDraft.from(ScanDocument.fromJson(d.toJson()));
      draft.applyOrder(<int>[0, 99]);
      return draftState(draft);
    });

    for (int index = -1; index <= n; index++) {
      cases.attempt('document_draft', 'set_render', <String, Object?>{
        'doc': d.toJson(),
        'index': index,
        'preset': 'colour',
        'renderPath': '/tmp/render_$index.jpg',
      }, () {
        final DocumentDraft draft = DocumentDraft.from(ScanDocument.fromJson(d.toJson()));
        draft.setRender(index,
            preset: ScanPreset.colour, renderPath: '/tmp/render_$index.jpg');
        return draftState(draft);
      });
      cases.attempt('document_draft', 'set_render_null', <String, Object?>{
        'doc': d.toJson(),
        'index': index,
        'preset': 'none',
        'renderPath': null,
      }, () {
        final DocumentDraft draft = DocumentDraft.from(ScanDocument.fromJson(d.toJson()));
        draft.setRender(index, preset: ScanPreset.none, renderPath: null);
        return draftState(draft);
      });
    }

    cases.attempt('document_draft', 'add_all', <String, Object?>{
      'doc': d.toJson(),
      'pages': <Object?>[
        <String, Object?>{
          'pagePath': '/tmp/merged_1.jpg',
          'originalPath': '/tmp/merged_1_orig.jpg',
          'preset': 'auto',
          'crop': CropQuad.full().toJson(),
          'isNew': true,
          'tempOriginalPath': '/tmp/merged_1_src.jpg',
        },
        <String, Object?>{
          'pagePath': '/tmp/merged_2.jpg',
          'originalPath': '/tmp/merged_2_orig.jpg',
          'preset': 'grayscale',
          'crop': CropQuad.full().toJson(),
          'isNew': false,
        },
      ],
    }, () {
      final DocumentDraft draft = DocumentDraft.from(ScanDocument.fromJson(d.toJson()));
      draft.addAll(<DraftPage>[
        DraftPage(
          pagePath: '/tmp/merged_1.jpg',
          originalPath: '/tmp/merged_1_orig.jpg',
          preset: ScanPreset.auto,
          sourcePreset: ScanPreset.auto,
          crop: CropQuad.full(),
          isNew: true,
          tempOriginalPath: '/tmp/merged_1_src.jpg',
        ),
        DraftPage(
          pagePath: '/tmp/merged_2.jpg',
          originalPath: '/tmp/merged_2_orig.jpg',
          preset: ScanPreset.grayscale,
          sourcePreset: ScanPreset.grayscale,
          crop: CropQuad.full(),
        ),
      ]);
      return draftState(draft);
    });

    cases.attempt('document_draft', 'mark_dirty', <String, Object?>{
      'doc': d.toJson(),
    }, () {
      final DocumentDraft draft = DocumentDraft.from(ScanDocument.fromJson(d.toJson()));
      draft.markDirty();
      return draftState(draft);
    });
  }

  final Directory out = Directory(
    '${Directory.current.path}${Platform.pathSeparator}rust'
    '${Platform.pathSeparator}app-cases',
  );
  cases.write(out);
  stdout.writeln('total ${cases.total} cases -> ${out.path}');
}
