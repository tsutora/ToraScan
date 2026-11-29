import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/scan_document.dart';
import '../services/scan_store.dart';
import '../theme/app_theme.dart';
import '../theme/tora_widgets.dart';
import 'quality_sheet.dart';

/// One label/value pair in the properties sheet.
class DetailRow {
  const DetailRow(this.label, this.value);

  final String label;
  final String value;
}

/// Everything about one scan: what it contains, how big it is, where it lives.
///
/// The file facts are read before the sheet opens rather than shown as
/// placeholders, because the whole point of a properties view is a number the
/// user can trust the moment it appears.
class DocumentDetails {
  const DocumentDetails._();

  static Future<void> show(
    BuildContext context,
    ScanDocument doc, {
    required ScanStore store,
    String? folderName,
  }) async {
    final List<DetailRow> rows = await _read(doc, store, folderName);
    if (!context.mounted) {
      return;
    }

    final ToraPalette p = ToraPalette.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.surface,
      builder: (BuildContext context) => _Sheet(doc: doc, rows: rows),
    );
  }

  static Future<List<DetailRow>> _read(
    ScanDocument doc,
    ScanStore store,
    String? folderName,
  ) async {
    final DateFormat stamp = DateFormat('d MMM y · HH:mm');
    final File pdf = File(doc.pdfPath);
    final int pdfBytes = await pdf.exists() ? await pdf.length() : 0;

    int pageBytes = 0;
    for (final String path in doc.pagePaths) {
      final File file = File(path);
      if (await file.exists()) {
        pageBytes += await file.length();
      }
    }

    int originalBytes = 0;
    for (final String path in doc.originalPaths) {
      final File file = File(path);
      if (await file.exists()) {
        originalBytes += await file.length();
      }
    }

    final String library = (await store.location()).root.path;

    return <DetailRow>[
      DetailRow('Folder', folderName ?? 'No folder'),
      DetailRow(
        'Pages',
        '${doc.pageCount} · ${doc.pageCount == 1 ? 'page' : 'pages'}',
      ),
      DetailRow('PDF', pdfBytes == 0 ? 'Missing' : formatBytes(pdfBytes)),
      DetailRow('Page files', formatBytes(pageBytes)),
      DetailRow('Originals', formatBytes(originalBytes)),
      DetailRow('On disk', formatBytes(pdfBytes + pageBytes + originalBytes)),
      DetailRow(
        'Saved at',
        '${doc.quality.label} · ${doc.quality.maxEdge} px · q${doc.quality.jpegQuality}',
      ),
      DetailRow('Created', stamp.format(doc.createdAt)),
      DetailRow('Updated', stamp.format(doc.updatedAt)),
      DetailRow('File', pdf.path),
      DetailRow('Library', library),
    ];
  }
}

class _Sheet extends StatelessWidget {
  const _Sheet({required this.doc, required this.rows});

  final ScanDocument doc;
  final List<DetailRow> rows;

  @override
  Widget build(BuildContext context) {
    final ToraPalette p = ToraPalette.of(context);

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ToraLabel('Details', color: p.ink),
              const SizedBox(height: 8),
              Text(
                doc.title,
                style: toraType(16, FontWeight.w700, color: p.ink, height: 1.3),
              ),
              const SizedBox(height: 14),
              const ToraRule(),
              for (final DetailRow row in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: 86,
                        child: ToraMicro(row.label, color: p.inkFaint),
                      ),
                      Expanded(
                        child: Text(
                          row.value,
                          style: toraType(
                            12,
                            FontWeight.w500,
                            height: 1.4,
                            color: p.inkSoft,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
