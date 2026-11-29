import 'dart:io';

import 'package:flutter/material.dart';

import '../models/scan_document.dart';
import '../theme/app_theme.dart';
import '../theme/tora_widgets.dart';

/// One scan in a library list.
///
/// Drawn as a table row — hairline underneath, framed thumbnail, tabular meta —
/// rather than a floating card, so the list reads like the rest of the system.
class DocumentTile extends StatelessWidget {
  const DocumentTile({
    super.key,
    required this.document,
    required this.subtitle,
    required this.onTap,
    required this.onShare,
    required this.onShareJpg,
    required this.onCompress,
    required this.onDetails,
    required this.onRename,
    required this.onCopy,
    required this.onMove,
    required this.onDelete,
    this.folderLabel,
    this.isFirst = false,
    this.selecting = false,
    this.selected = false,
    this.selectionOrder,
    this.onLongPress,
  });

  final ScanDocument document;
  final String subtitle;
  final String? folderLabel;
  final bool isFirst;

  /// Multi-select mode: a long press starts it, a tap toggles, and every row
  /// grows a mark so the list reads as a set rather than a library.
  final bool selecting;
  final bool selected;

  /// Where this scan sits in the merge order, shown inside the mark. The order
  /// is the library order, which is also the order the pages will land in, so
  /// the number is the answer to "which one comes first?".
  final int? selectionOrder;

  final VoidCallback? onLongPress;
  final VoidCallback onTap;
  final VoidCallback onShare;
  final VoidCallback onShareJpg;
  final VoidCallback onCompress;
  final VoidCallback onDetails;
  final VoidCallback onRename;
  final VoidCallback onCopy;
  final VoidCallback onMove;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final ToraPalette p = ToraPalette.of(context);
    final TextTheme text = Theme.of(context).textTheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              top: isFirst ? BorderSide(color: p.line) : BorderSide.none,
              bottom: BorderSide(color: p.line),
            ),
          ),
          child: Row(
            children: <Widget>[
              if (selecting)
                Container(
                  width: 22,
                  height: 22,
                  margin: const EdgeInsets.only(right: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? p.accent : Colors.transparent,
                    border: Border.all(
                      color: selected ? p.accent : p.lineStrong,
                      width: ToraShape.stroke,
                    ),
                  ),
                  child: selected
                      ? (selectionOrder == null
                            ? Icon(Icons.check, size: 14, color: p.onAccent)
                            : Text(
                                '$selectionOrder',
                                style: toraType(
                                  10,
                                  FontWeight.w700,
                                  color: p.onAccent,
                                  tabular: true,
                                  height: 1.1,
                                ),
                              ))
                      : null,
                ),
              Container(
                width: 44,
                height: 56,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: ToraShape.tag,
                  border: Border.all(
                    color: p.lineStrong,
                    width: ToraShape.stroke,
                  ),
                ),
                child: Image.file(
                  File(document.pagePaths.first),
                  key: ValueKey<String>(
                    '${document.id}-${document.updatedAt.microsecondsSinceEpoch}',
                  ),
                  fit: BoxFit.cover,
                  cacheWidth: 132,
                  errorBuilder:
                      (
                        BuildContext context,
                        Object error,
                        StackTrace? stackTrace,
                      ) => ColoredBox(
                        color: p.surface2,
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 16,
                          color: p.inkFaint,
                        ),
                      ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      document.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium,
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        if (folderLabel != null) ToraTag(folderLabel!),
                        ToraMicro(subtitle),
                      ],
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'More',
                icon: Icon(Icons.more_vert, size: 20, color: p.inkFaint),
                padding: EdgeInsets.zero,
                splashRadius: 20,
                onSelected: (String value) {
                  switch (value) {
                    case 'share':
                      onShare();
                    case 'shareJpg':
                      onShareJpg();
                    case 'compress':
                      onCompress();
                    case 'details':
                      onDetails();
                    case 'rename':
                      onRename();
                    case 'copy':
                      onCopy();
                    case 'move':
                      onMove();
                    case 'delete':
                      onDelete();
                  }
                },
                itemBuilder: (BuildContext context) =>
                    const <PopupMenuEntry<String>>[
                      PopupMenuItem<String>(
                        value: 'share',
                        child: Text('Share PDF'),
                      ),
                      PopupMenuItem<String>(
                        value: 'shareJpg',
                        child: Text('Share as JPG'),
                      ),
                      PopupMenuItem<String>(
                        value: 'compress',
                        child: Text('Compress PDF'),
                      ),
                      PopupMenuItem<String>(
                        value: 'rename',
                        child: Text('Rename'),
                      ),
                      PopupMenuItem<String>(value: 'copy', child: Text('Copy')),
                      PopupMenuItem<String>(
                        value: 'move',
                        child: Text('Move to folder'),
                      ),
                      PopupMenuItem<String>(
                        value: 'delete',
                        child: Text('Delete'),
                      ),
                      // Last on purpose: properties are a look, not an action,
                      // so they sit apart from the things that change the file.
                      PopupMenuItem<String>(
                        value: 'details',
                        child: Text('Details'),
                      ),
                    ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
