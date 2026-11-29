// Records ToraScan's pure Dart logic as JSON cases for the Rust port.
//
//   dart run tool/port_oracle.dart
//
// Writes rust/app-cases/<unit>.jsonl, one case per line:
//   {"unit":"crop_quad","fn":"from_values","args":{...},"out":...}
//
// The Rust port in rust/scanner_core is held to these files by `cargo test`.
// They are generated from the real Dart functions, never edited by hand: a
// mismatch means the Rust port is wrong, not the case.
//
// Regenerate after any change to the Dart original.
import 'dart:convert';
import 'dart:io';

import 'package:scanner_app/models/crop_quad.dart';
import 'package:scanner_app/models/save_quality.dart';
import 'package:scanner_app/models/scan_preset.dart';
import 'package:scanner_app/services/library_paths.dart';
import 'package:scanner_app/services/library_search.dart';
import 'package:scanner_app/models/scan_document.dart';

/// Deterministic xorshift32, so the same seed always produces the same cases.
class Rng {
  Rng(this._s);
  int _s;

  int next() {
    _s ^= (_s << 13) & 0xFFFFFFFF;
    _s ^= _s >>> 17;
    _s ^= (_s << 5) & 0xFFFFFFFF;
    _s &= 0xFFFFFFFF;
    return _s;
  }

  double unit() => next() / 0x100000000;
  double between(double lo, double hi) => lo + unit() * (hi - lo);
  int range(int n) => next() % n;
  T pick<T>(List<T> items) => items[range(items.length)];
}

class Cases {
  final Map<String, List<Map<String, Object?>>> _byUnit =
      <String, List<Map<String, Object?>>>{};

  /// Round-trips a string through UTF-8, the encoding every result is written
  /// in. A cut through a surrogate pair leaves a lone surrogate in Dart, which
  /// cannot survive a file write (or a Rust `String`); both sides become U+FFFD.
  /// See rust/DECISIONS.md ADR-008.
  static Object? u8(Object? v) {
    if (v is String) return utf8.decode(utf8.encode(v), allowMalformed: true);
    if (v is List) return v.map(u8).toList();
    if (v is Map) {
      return v.map((Object? k, Object? val) => MapEntry<Object?, Object?>(u8(k), u8(val)));
    }
    return v;
  }

  void add(String unit, String fn, Map<String, Object?> args, Object? out) {
    (_byUnit[unit] ??= <Map<String, Object?>>[]).add(<String, Object?>{
      'unit': unit,
      'fn': fn,
      'args': u8(args),
      'out': u8(out),
    });
  }

  /// Runs [body], recording its value, or `{"error": true}` when it throws.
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

  int get total =>
      _byUnit.values.fold(0, (int n, List<Map<String, Object?>> l) => n + l.length);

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

Map<String, Object?> quadJson(CropQuad q) => <String, Object?>{
  'v': q.values,
  'r': q.quarterTurns,
};

List<double> randomQuadValues(Rng rng) => <double>[
  for (int i = 0; i < 8; i++) rng.unit(),
];

void recordCropQuad(Cases cases, Rng rng) {
  const String unit = 'crop_quad';

  // from_values: valid quads, the whole frame, and every length that is not 8.
  final List<List<double>> quads = <List<double>>[
    <double>[0, 0, 1, 0, 1, 1, 0, 1],
    <double>[0.1, 0.2, 0.9, 0.15, 0.95, 0.85, 0.05, 0.9],
    for (int i = 0; i < 60; i++) randomQuadValues(rng),
  ];
  for (final List<double> v in quads) {
    for (final int r in <int>[0, 1, 2, 3, 4, 7, -1, -3]) {
      cases.attempt(unit, 'from_values', <String, Object?>{'v': v, 'r': r}, () {
        return quadJson(CropQuad.fromValues(v, quarterTurns: r));
      });
    }
  }
  for (final int len in <int>[0, 1, 7, 9, 16]) {
    final List<double> v = <double>[for (int i = 0; i < len; i++) rng.unit()];
    cases.attempt(unit, 'from_values', <String, Object?>{'v': v, 'r': 0}, () {
      return quadJson(CropQuad.fromValues(v));
    });
  }

  // rotated_cw / rotated_ccw / is_full / to_json
  for (final List<double> v in quads) {
    final int r = rng.range(4);
    final CropQuad q = CropQuad.fromValues(v, quarterTurns: r);
    cases.add(unit, 'rotated_cw', quadJson(q), quadJson(q.rotatedCw()));
    cases.add(unit, 'rotated_ccw', quadJson(q), quadJson(q.rotatedCcw()));
    cases.add(unit, 'is_full', quadJson(q), q.isFull);
    cases.add(unit, 'to_json', quadJson(q), q.toJson());
    final int corner = rng.range(6);
    cases.add(unit, 'x_y', <String, Object?>{
      ...quadJson(q),
      'corner': corner,
    }, <String, Object?>{'x': q.x(corner), 'y': q.y(corner)});
  }

  // Corners just inside and just outside the is_full epsilon.
  for (final double d in <double>[0, 0.0004, 0.0005, 0.0006, 0.001]) {
    final CropQuad q = CropQuad(
      tlX: d,
      tlY: d,
      trX: 1 - d,
      trY: d,
      brX: 1 - d,
      brY: 1 - d,
      blX: d,
      blY: 1 - d,
    );
    cases.add(unit, 'is_full', quadJson(q), q.isFull);
  }

  // move_corners: single corners, edges, all four, empty, repeats.
  final List<List<int>> cornerSets = <List<int>>[
    <int>[],
    <int>[0],
    <int>[1],
    <int>[2],
    <int>[3],
    <int>[0, 1],
    <int>[1, 2],
    <int>[2, 3],
    <int>[3, 0],
    <int>[0, 1, 2, 3],
    <int>[0, 0],
    <int>[3, 1],
  ];
  for (final List<double> v in quads.take(20).toList()) {
    final CropQuad q = CropQuad.fromValues(v, quarterTurns: rng.range(4));
    for (final List<int> corners in cornerSets) {
      for (final List<double> d in <List<double>>[
        <double>[0, 0],
        <double>[0.05, -0.05],
        <double>[-0.5, 0.5],
        <double>[1.5, -1.5],
        <double>[rng.between(-0.4, 0.4), rng.between(-0.4, 0.4)],
      ]) {
        cases.attempt(unit, 'move_corners', <String, Object?>{
          ...quadJson(q),
          'corners': corners,
          'dx': d[0],
          'dy': d[1],
        }, () => quadJson(q.moveCorners(corners, d[0], d[1])));
      }
    }
  }

  // from_json: missing, empty, short, long, no rotation, int coordinates.
  final List<Object?> jsons = <Object?>[
    null,
    <String, Object?>{},
    <String, Object?>{'v': <double>[0, 0, 1, 0, 1, 1, 0, 1]},
    <String, Object?>{'v': <double>[0, 0, 1, 0, 1, 1, 0, 1], 'r': 2},
    <String, Object?>{'v': <int>[0, 0, 1, 0, 1, 1, 0, 1], 'r': 3},
    <String, Object?>{'v': <double>[0, 0, 1]},
    <String, Object?>{'v': null, 'r': 1},
    <String, Object?>{'r': 1},
    for (final List<double> v in quads.take(12))
      <String, Object?>{'v': v, 'r': rng.range(4)},
  ];
  for (final Object? j in jsons) {
    cases.attempt(unit, 'from_json', <String, Object?>{'json': j}, () {
      return quadJson(CropQuad.fromJson(j as Map<String, dynamic>?));
    });
  }
}

void recordLibraryPaths(Cases cases, Rng rng) {
  const String unit = 'library_paths';

  final List<String> names = <String>[
    '',
    '   ',
    'Untitled',
    'Scan 28 Oct 2026 15.04',
    'a/b\\c:d*e?f"g<h>i|j',
    'tab\tand\nnewline',
    'control\x00char\x1Fhere',
    '  leading and trailing  ',
    'many    spaces\t\tbetween',
    'trailing dots...',
    'trailing spaces   ',
    'mixed. . . ',
    '.hidden',
    'Unsorted',
    'unsorted',
    'UNSORTED',
    'Ünsorted',
    'Kwitansi Sewa Kendaraan Oktober 2026',
    'nama\u00A0dengan\u00A0nbsp',
    'nama\u2003dengan\u2003emspace',
    'nama\u3000ideographic',
    'nama\uFEFFbom',
    'nama\u0085nel',
    '\u0085leading nel',
    'trailing nel\u0085',
    'nel\u0085  . ',
    'nama\u2028linesep',
    'nama\u000Bverticaltab',
    'emoji \u{1F4C4} dokumen',
    'a' * 79,
    'a' * 80,
    'a' * 81,
    'a' * 200,
    '\u{1F4C4}' * 45, // 90 UTF-16 units: truncation lands inside a pair
    '${'x' * 78}\u{1F4C4}', // pair straddles the 80-unit cut
    '${'x' * 79}\u{1F4C4}',
    'x' * 80 + '   ',
    'dots' + '.' * 100,
  ];
  const String alphabet = 'abcXYZ 019._-/\\:*?"<>|\t\u00A0';
  for (int i = 0; i < 200; i++) {
    final int len = rng.range(120);
    final StringBuffer b = StringBuffer();
    for (int j = 0; j < len; j++) {
      b.write(alphabet[rng.range(alphabet.length)]);
    }
    names.add(b.toString());
  }
  for (final String name in names) {
    cases.add(unit, 'safe_name', <String, Object?>{'raw': name}, LibraryPaths.safeName(name));
    cases.add(unit, 'safe_name_fallback', <String, Object?>{
      'raw': name,
      'fallback': 'Scan',
    }, LibraryPaths.safeName(name, fallback: 'Scan'));
    cases.add(unit, 'folder_dir_name', <String, Object?>{'name': name},
        LibraryPaths.folderDirName(name));
  }
  cases.add(unit, 'folder_dir_name', <String, Object?>{'name': null},
      LibraryPaths.folderDirName(null));
  cases.add(unit, 'join', <String, Object?>{
    'a': '/storage/emulated/0/ToraScan',
    'b': 'Unsorted',
    'sep': Platform.pathSeparator,
  }, LibraryPaths.join('/storage/emulated/0/ToraScan', 'Unsorted'));

  // unique_path needs a real directory: the function asks the filesystem.
  final Directory tmp = Directory.systemTemp.createTempSync('torascan_oracle');
  try {
    final List<String> existing = <String>[
      'Scan.pdf',
      'Scan (2).pdf',
      'Scan (3).pdf',
      'Report.pdf',
      'a.b.c.pdf',
      '.hidden',
      'noext',
    ];
    for (final String f in existing) {
      File('${tmp.path}${Platform.pathSeparator}$f').writeAsStringSync('x');
    }
    final List<List<String?>> requests = <List<String?>>[
      <String?>['Scan.pdf', null],
      <String?>['Scan.pdf', '${tmp.path}${Platform.pathSeparator}Scan.pdf'],
      <String?>['Scan.pdf', '${tmp.path}${Platform.pathSeparator}Scan (2).pdf'],
      <String?>['Report.pdf', null],
      <String?>['Fresh.pdf', null],
      <String?>['a.b.c.pdf', null],
      <String?>['.hidden', null],
      <String?>['noext', null],
      <String?>['noext.pdf', null],
      <String?>['Scan', null],
    ];
    for (final List<String?> req in requests) {
      cases.add(unit, 'unique_path', <String, Object?>{
        'dir': tmp.path,
        'file_name': req[0],
        'ignore_path': req[1],
        'existing': existing,
        'sep': Platform.pathSeparator,
      }, LibraryPaths.uniquePath(tmp.path, req[0]!, ignorePath: req[1]));
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

void recordLibrarySearch(Cases cases, Rng rng) {
  const String unit = 'library_search';

  final List<String> titles = <String>[
    'Kwitansi Sewa Kendaraan Oktober 2026',
    'Scan 28 Oct 2026 15.04',
    'Berita   Acara   Serah   Terima',
    'SPJ Revitalisasi SDN 01',
    'dokumen\u00A0nbsp',
    'Ünïcödé Tïtlé',
    '',
    '   ',
    'UPPER lower MiXeD',
    'a',
  ];
  final List<String> queries = <String>[
    '',
    '   ',
    'kwitansi',
    'KWITANSI OKT',
    'kwitansi okt',
    'okt kwitansi',
    'berita acara',
    'berita   acara',
    '  spj  sdn  ',
    'zzz',
    'a',
    'ünïcödé',
    'Ünïcödé',
    'nbsp',
    '2026',
    'scan 28',
    'mixed',
  ];
  for (final String t in titles) {
    for (final String q in queries) {
      cases.add(unit, 'name_matches', <String, Object?>{'title': t, 'query': q},
          nameMatches(t, q));
    }
  }
  for (int i = 0; i < 40; i++) {
    final List<String> ts = <String>[
      for (int j = 0; j < rng.range(8); j++) rng.pick(titles),
    ];
    final String q = rng.pick(queries);
    final List<ScanDocument> docs = <ScanDocument>[
      for (int j = 0; j < ts.length; j++)
        ScanDocument(
          id: 'doc$j',
          title: ts[j],
          pagePaths: <String>['p$j.jpg'],
          originalPaths: <String>['o$j.jpg'],
          pagePresets: <ScanPreset>[ScanPreset.none],
          pdfPath: 'd$j.pdf',
          createdAt: DateTime.utc(2026, 1, 1),
        ),
    ];
    cases.add(unit, 'search_by_name', <String, Object?>{'titles': ts, 'query': q},
        searchByName(docs, q).map((ScanDocument d) => d.title).toList());
  }
}

void recordEnums(Cases cases) {
  const List<String> names = <String>[
    'none', 'auto', 'colour', 'lighten', 'grayscale', 'blackWhite',
    'original', 'high', 'balanced', 'small',
    'None', 'AUTO', '', ' ', 'unknown', 'gray', 'bw',
  ];
  for (final String n in names) {
    cases.add('scan_preset', 'from_name', <String, Object?>{'name': n},
        ScanPreset.fromName(n).name);
    cases.add('save_quality', 'from_name', <String, Object?>{'name': n},
        SaveQuality.fromName(n).name);
  }
  cases.add('scan_preset', 'from_name', <String, Object?>{'name': null},
      ScanPreset.fromName(null).name);
  cases.add('save_quality', 'from_name', <String, Object?>{'name': null},
      SaveQuality.fromName(null).name);

  for (final ScanPreset p in ScanPreset.values) {
    cases.add('scan_preset', 'label', <String, Object?>{'name': p.name}, p.label);
  }
  for (final SaveQuality q in SaveQuality.values) {
    cases.add('save_quality', 'fields', <String, Object?>{'name': q.name},
        <String, Object?>{
          'label': q.label,
          'description': q.description,
          'maxEdge': q.maxEdge,
          'jpegQuality': q.jpegQuality,
        });
  }
}

void main() {
  final Rng rng = Rng(0x5EED1234);
  final Cases cases = Cases();

  recordCropQuad(cases, rng);
  recordLibraryPaths(cases, rng);
  recordLibrarySearch(cases, rng);
  recordEnums(cases);

  final Directory out = Directory(
    '${Directory.current.path}${Platform.pathSeparator}rust'
    '${Platform.pathSeparator}app-cases',
  );
  cases.write(out);
  stdout.writeln('total ${cases.total} cases -> ${out.path}');
}
