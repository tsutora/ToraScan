import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'confirm_dialog.dart';
import '../theme/tora_widgets.dart';

/// What the reorder sheet hands back: the surviving pages in their new order,
/// and the ones the user deleted while reordering.
///
/// [order] is expressed in indices *after* the deletions, so a caller that
/// drops [removed] first (highest index first) can then apply [order] directly.
class PageOrderResult {
  const PageOrderResult({required this.order, required this.removed});

  final List<int> order;
  final Set<int> removed;

  /// True when nothing moved and nothing was deleted.
  bool get unchanged =>
      removed.isEmpty && order.every((int page) => order.indexOf(page) == page);
}

/// A drag-to-reorder list of page thumbnails, in a bottom sheet.
///
/// The result is the new order expressed as *old* indices — `result[i]` is the
/// page that now sits at position `i` — which is exactly what both callers need
/// to permute their parallel page lists.
///
/// The sheet paints in the dark token set even when the app is light: like the
/// crop screen and the editor, it is a room where a page is judged.
class PageOrderSheet extends StatefulWidget {
  const PageOrderSheet({
    super.key,
    required this.thumbnails,
    required this.palette,
    this.allowDelete = true,
  });

  final List<ImageProvider> thumbnails;
  final ToraPalette palette;

  /// A capture session has no pages on disk yet, so it offers reordering only.
  final bool allowDelete;

  /// Returns null when the sheet was dismissed without pressing DONE.
  static Future<PageOrderResult?> show(
    BuildContext context, {
    required List<ImageProvider> thumbnails,
    required ToraPalette palette,
    bool allowDelete = true,
  }) {
    return showModalBottomSheet<PageOrderResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: palette.surface,
      builder: (BuildContext context) => PageOrderSheet(
        thumbnails: thumbnails,
        palette: palette,
        allowDelete: allowDelete,
      ),
    );
  }

  @override
  State<PageOrderSheet> createState() => _PageOrderSheetState();
}

class _PageOrderSheetState extends State<PageOrderSheet> {
  late final List<int> _order = <int>[
    for (int i = 0; i < widget.thumbnails.length; i++) i,
  ];

  /// Pages the user deleted here. They are dropped from the list on DONE, not
  /// while the sheet is open, so a mis-tap is one CANCEL away from nothing.
  final Set<int> _removed = <int>{};

  int get _remaining => _order.length - _removed.length;

  Future<void> _delete(int pageIndex) async {
    if (_remaining <= 1) {
      return;
    }
    final bool confirmed = await confirmDiscard(
      context,
      title: 'Delete page ${pageIndex + 1}?',
      message:
          'The page is removed from this document and from its PDF. '
          'Cancel here and nothing changes.',
      discardLabel: 'Delete page',
      keepLabel: 'Keep page',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _removed.add(pageIndex));
  }

  /// The order to hand back: surviving pages, renumbered for a list that no
  /// longer holds the deleted ones.
  List<int> _keptOrder() {
    final List<int> kept = <int>[
      for (final int page in _order)
        if (!_removed.contains(page)) page,
    ];
    return <int>[
      for (final int page in kept)
        page - _removed.where((int r) => r < page).length,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final ToraPalette p = widget.palette;

    return Theme(
      data: AppTheme.dark(p),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
              child: Row(
                children: <Widget>[
                  ToraLabel('Reorder pages', color: p.ink),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(
                      context,
                      PageOrderResult(
                        order: _keptOrder(),
                        removed: Set<int>.from(_removed),
                      ),
                    ),
                    child: const Text('DONE'),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ReorderableListView.builder(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                itemCount: _order.length,
                onReorderItem: (int oldIndex, int newIndex) {
                  setState(() {
                    final int moved = _order.removeAt(oldIndex);
                    _order.insert(newIndex, moved);
                  });
                },
                itemBuilder: (BuildContext context, int index) {
                  final int pageIndex = _order[index];
                  final bool gone = _removed.contains(pageIndex);
                  // The trash sits between the thumbnail and the name, as far
                  // from the drag handle as the row allows: a thumb reaching
                  // for the handle must never land on delete.
                  return ListTile(
                    key: ValueKey<int>(pageIndex),
                    enabled: !gone,
                    leading: Opacity(
                      opacity: gone ? 0.35 : 1,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Container(
                            width: 34,
                            height: 44,
                            clipBehavior: Clip.antiAlias,
                            decoration: BoxDecoration(
                              borderRadius: ToraShape.tag,
                              border: Border.all(color: p.lineStrong),
                            ),
                            child: Image(
                              image: widget.thumbnails[pageIndex],
                              fit: BoxFit.cover,
                            ),
                          ),
                          if (widget.allowDelete) ...<Widget>[
                            const SizedBox(width: 4),
                            IconButton(
                              tooltip: gone
                                  ? 'Page ${pageIndex + 1} will be deleted'
                                  : 'Delete page ${pageIndex + 1}',
                              onPressed: _remaining <= 1
                                  ? null
                                  : () => _delete(pageIndex),
                              icon: Icon(
                                gone ? Icons.undo : Icons.delete_outline,
                                size: 19,
                                color: gone ? p.accentText : p.inkFaint,
                              ),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 34,
                                height: 34,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    title: Text(
                      gone
                          ? 'Page ${pageIndex + 1} · deleting'
                          : 'Page ${pageIndex + 1}',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: p.ink,
                        decoration: gone ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    trailing: ReorderableDragStartListener(
                      index: index,
                      child: Icon(
                        Icons.drag_handle,
                        color: p.inkFaint,
                        size: 20,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
