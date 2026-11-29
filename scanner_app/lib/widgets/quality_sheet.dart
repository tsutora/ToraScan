import 'package:flutter/material.dart';

import '../models/save_quality.dart';
import '../theme/app_theme.dart';
import '../theme/tora_widgets.dart';

/// The compression chooser: four steps, each with what it is good for and what
/// it is likely to cost in bytes.
///
/// The wording avoids pegging a step to a megabyte count, because the same
/// page can be text on white (tiny) or a photo (large); the description says
/// the trade-off. Where the caller can measure — [estimates] — the row shows a
/// real number for this document instead, marked `≈` because it is scaled from
/// the first page and no two documents are alike.
///
/// One sheet serves both places a page size is chosen: the preview screen,
/// where it decides how a new scan is rendered, and the library's compress
/// action, where it decides how an existing scan is re-rendered.
class QualitySheet extends StatelessWidget {
  const QualitySheet({
    super.key,
    required this.selected,
    this.title = 'Save quality',
    this.body =
        'Pages are downscaled with an area average, then encoded. '
        'The untouched capture stays in the library either way.',
    this.estimates,
    this.currentBytes,
  });

  final SaveQuality selected;
  final String title;
  final String body;

  /// Bytes per level for this document, if the caller can measure it. Rows
  /// show `…` until it lands.
  final Future<Map<SaveQuality, int>>? estimates;

  /// Size of the file as it stands, shown above the options.
  final int? currentBytes;

  static Future<SaveQuality?> show(
    BuildContext context, {
    required SaveQuality selected,
    String title = 'Save quality',
    String? body,
    Future<Map<SaveQuality, int>>? estimates,
    int? currentBytes,
  }) {
    return showModalBottomSheet<SaveQuality>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ToraPalette.of(context).surface,
      builder: (BuildContext context) => QualitySheet(
        selected: selected,
        title: title,
        body:
            body ??
            'Pages are downscaled with an area average, then encoded. '
                'The untouched capture stays in the library either way.',
        estimates: estimates,
        currentBytes: currentBytes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ToraPalette p = ToraPalette.of(context);

    return SafeArea(
      child: FutureBuilder<Map<SaveQuality, int>>(
        future: estimates,
        builder:
            (
              BuildContext context,
              AsyncSnapshot<Map<SaveQuality, int>> snapshot,
            ) {
              final Map<SaveQuality, int>? measured = snapshot.data;

              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    ToraLabel(title, color: p.ink),
                    const SizedBox(height: 6),
                    Text(
                      body,
                      style: toraType(
                        11,
                        FontWeight.w500,
                        color: p.inkSoft,
                        height: 1.5,
                      ),
                    ),
                    if (currentBytes != null) ...<Widget>[
                      const SizedBox(height: 8),
                      ToraMicro(
                        'Now ${formatBytes(currentBytes!)}',
                        color: p.accentText,
                        upper: false,
                      ),
                    ],
                    const SizedBox(height: 12),
                    const ToraRule(),
                    for (final SaveQuality quality in SaveQuality.values)
                      _QualityRow(
                        quality: quality,
                        selected: quality == selected,
                        estimate: measured == null ? null : measured[quality],
                        estimating: estimates != null,
                        onTap: () => Navigator.pop(context, quality),
                      ),
                  ],
                ),
              );
            },
      ),
    );
  }
}

class _QualityRow extends StatelessWidget {
  const _QualityRow({
    required this.quality,
    required this.selected,
    required this.onTap,
    this.estimate,
    this.estimating = false,
  });

  final SaveQuality quality;
  final bool selected;
  final VoidCallback onTap;

  /// Measured bytes for this level, or null while the measurement runs.
  final int? estimate;
  final bool estimating;

  @override
  Widget build(BuildContext context) {
    final ToraPalette p = ToraPalette.of(context);

    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: p.line)),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: ToraShape.tag,
                border: Border.all(
                  color: selected ? p.accent : p.lineStrong,
                  width: ToraShape.stroke,
                ),
              ),
              child: selected
                  ? Icon(Icons.check, size: 15, color: p.accent)
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    quality.label,
                    style: toraType(13, FontWeight.w700, color: p.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    quality.description,
                    style: toraType(10, FontWeight.w500, color: p.inkSoft),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '${quality.maxEdge} px',
                  style: toraType(
                    10,
                    FontWeight.w600,
                    tracking: 0.8,
                    color: p.inkFaint,
                    tabular: true,
                  ),
                ),
                if (estimating)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      estimate == null ? '…' : '≈ ${formatBytes(estimate!)}',
                      style: toraType(
                        10,
                        FontWeight.w700,
                        tracking: 0.4,
                        color: estimate == null ? p.inkFaint : p.accentText,
                        tabular: true,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One place for the size wording, so a row, a snackbar and a details sheet all
/// say the same thing about the same number of bytes.
String formatBytes(int bytes) {
  if (bytes <= 0) {
    return '—';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024).round()} KB';
}
