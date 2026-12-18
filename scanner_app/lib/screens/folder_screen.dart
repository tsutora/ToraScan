import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/scan_document.dart';
import '../models/scan_folder.dart';
import '../services/library_search.dart';
import '../services/scan_flow.dart';
import '../services/scan_store.dart';
import '../theme/app_theme.dart';
import '../theme/tora_widgets.dart';
import '../widgets/document_actions.dart';
import '../widgets/document_tile.dart';
import '../widgets/name_dialog.dart';
import '../widgets/no_matches.dart';
import '../widgets/progress_dialog.dart';
import '../widgets/search_field.dart';
import 'editor_screen.dart';

/// The scans inside one folder.
class FolderScreen extends StatefulWidget {
  const FolderScreen({super.key, required this.folder, required this.store});

  final ScanFolder folder;
  final ScanStore store;

  @override
  State<FolderScreen> createState() => _FolderScreenState();
}

class _FolderScreenState extends State<FolderScreen> {
  final DateFormat _stamp = DateFormat('d MMM yyyy · HH:mm');
  final TextEditingController _searchController = TextEditingController();

  List<ScanDocument> _documents = <ScanDocument>[];
  List<ScanFolder> _folders = <ScanFolder>[];
  String _path = '';
  bool _loading = true;
  bool _busy = false;
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// The folder's scans after the name filter, in the library's order.
  List<ScanDocument> get _visible => _searching
      ? searchByName(_documents, _searchController.text)
      : _documents;

  void _openSearch() {
    setState(() => _searching = true);
  }

  void _closeSearch() {
    _searchController.clear();
    setState(() => _searching = false);
    FocusScope.of(context).unfocus();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {});
  }

  // ------------------------------------------------------------- selecting

  /// Same rule as the home list: selection mode is "this set is not empty".
  final Set<String> _selected = <String>{};

  bool get _selecting => _selected.isNotEmpty;

  /// Picked scans in library order, not the order they were tapped.
  List<ScanDocument> get _pickedDocs => _documents
      .where((ScanDocument doc) => _selected.contains(doc.id))
      .toList();

  void _toggleSelection(ScanDocument doc) {
    setState(() {
      if (!_selected.remove(doc.id)) {
        _selected.add(doc.id);
      }
    });
  }

  void _clearSelection() {
    if (_selected.isEmpty) {
      return;
    }
    setState(_selected.clear);
  }

  /// Sends the picked scans to the share sheet as their PDFs.
  Future<void> _shareSelected() async {
    final List<ScanDocument> docs = _pickedDocs;
    if (docs.isEmpty) {
      return;
    }
    try {
      await DocumentActions.shareMany(docs);
    } catch (error) {
      if (mounted) {
        _toast('Could not share those scans: $error');
      }
    }
  }

  /// Joins the picked scans in this folder into one new scan.
  ///
  /// The pages are copied, so merging costs no quality, and the sources stay in
  /// the folder unless the merge is undone by deleting the result.
  Future<void> _mergeSelected() async {
    final List<ScanDocument> docs = _pickedDocs;
    if (docs.length < 2) {
      _toast('Pick at least two scans to merge.');
      return;
    }

    final String? title = await showNameDialog(
      context,
      initial: docs.first.title,
      title: 'Merge ${docs.length} scans',
      confirmLabel: 'Merge',
    );
    if (title == null || !mounted) {
      return;
    }

    try {
      final ScanDocument merged = await withProgress<ScanDocument>(
        context,
        (void Function(String) report) =>
            widget.store.merge(docs, title: title, folderId: widget.folder.id),
        initialLabel: 'Merging ${docs.length} scans…',
      );
      _clearSelection();
      await _reload();
      if (mounted) {
        _toast('Merged into "${merged.title}" · ${merged.pageCount} pages');
      }
    } catch (error) {
      if (mounted) {
        _toast('Could not merge those scans: $error');
      }
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _reload() async {
    try {
      final List<ScanDocument> docs = await widget.store.load();
      final List<ScanFolder> folders = await widget.store.loadFolders();
      final String path = (await widget.store.folderDirPath(widget.folder.name))
          .path;
      if (!mounted) {
        return;
      }
      setState(() {
        _documents = docs
            .where((ScanDocument d) => d.folderId == widget.folder.id)
            .toList();
        _folders = folders;
        _path = path;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _scan() async {
    setState(() => _busy = true);
    try {
      final ScanDocument? doc = await ScanFlow.run(
        context,
        store: widget.store,
        folderId: widget.folder.id,
      );
      await _reload();
      if (doc != null && mounted) {
        await _open(doc);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _open(ScanDocument doc) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EditorScreen(document: doc, store: widget.store),
      ),
    );
    await _reload();
  }

  Future<void> _renameFolder() async {
    final String? name = await showNameDialog(
      context,
      initial: widget.folder.name,
      title: 'Rename folder',
      confirmLabel: 'Save',
    );
    if (name == null) {
      return;
    }
    await widget.store.renameFolder(widget.folder, name);
    await _reload();
  }

  Future<void> _deleteFolder() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Delete folder?'),
        content: Text(
          '"${widget.folder.name}" will be removed. The '
          '${_documents.length} '
          '${_documents.length == 1 ? 'scan' : 'scans'} inside move to '
          'Unsorted — nothing is deleted.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    await widget.store.removeFolder(widget.folder);
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _rename(ScanDocument doc) async {
    final String? name = await DocumentActions.rename(context, doc);
    if (name == null) {
      return;
    }
    await widget.store.rename(doc, name);
    await _reload();
  }

  Future<void> _copy(ScanDocument doc) async {
    await DocumentActions.copy(context, widget.store, doc);
    await _reload();
  }

  Future<void> _move(ScanDocument doc) async {
    final FolderChoice? choice = await DocumentActions.pickFolder(
      context,
      folders: _folders,
      currentFolderId: doc.folderId,
    );
    if (choice == null) {
      return;
    }
    await widget.store.moveToFolder(doc, choice.folderId);
    await _reload();
  }

  Future<void> _delete(ScanDocument doc) async {
    if (!await DocumentActions.confirmDelete(context, doc)) {
      return;
    }
    await widget.store.remove(doc);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;

    return PopScope(
      // Back closes the in-folder search before it leaves the folder.
      canPop: !_searching && !_selecting,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) {
          return;
        }
        if (_selecting) {
          _clearSelection();
          return;
        }
        if (_searching) {
          _closeSearch();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                _selecting ? '${_selected.length} picked' : widget.folder.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.headlineSmall,
              ),
              ToraMicro(
                _selecting
                    ? (_selected.length < 2
                          ? 'Pick one more'
                          : 'Ready to merge')
                    : _searching
                    ? '${_visible.length} of ${_documents.length}'
                    : '${_documents.length} '
                          '${_documents.length == 1 ? 'scan' : 'scans'}',
              ),
            ],
          ),
          actions: <Widget>[
            if (_selecting) ...<Widget>[
              TextButton(
                onPressed: _shareSelected,
                child: Text(
                  'SHARE',
                  style: toraType(
                    11,
                    FontWeight.w700,
                    tracking: 1.2,
                    color: ToraPalette.of(context).accentText,
                  ),
                ),
              ),
              TextButton(
                onPressed: _selected.length < 2 ? null : _mergeSelected,
                child: Text(
                  'MERGE',
                  style: toraType(
                    11,
                    FontWeight.w700,
                    tracking: 1.2,
                    color: _selected.length < 2
                        ? ToraPalette.of(context).inkFaint
                        : ToraPalette.of(context).accentText,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Cancel selection',
                onPressed: _clearSelection,
                icon: const Icon(Icons.close, size: 20),
              ),
            ] else ...<Widget>[
              if (_documents.isNotEmpty && !_searching)
                IconButton(
                  tooltip: 'Search this folder',
                  onPressed: _openSearch,
                  icon: const Icon(Icons.search, size: 20),
                ),
              IconButton(
                tooltip: 'Rename folder',
                onPressed: _renameFolder,
                icon: const Icon(Icons.edit_outlined, size: 20),
              ),
              IconButton(
                tooltip: 'Delete folder',
                onPressed: _deleteFolder,
                icon: const Icon(Icons.delete_outline, size: 20),
              ),
            ],
            const SizedBox(width: 4),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _documents.isEmpty
            ? _EmptyFolder(path: _path, onScan: _busy ? null : _scan)
            : Column(
                children: <Widget>[
                  if (_searching)
                    ToraSearchField(
                      controller: _searchController,
                      onChanged: (_) => setState(() {}),
                      onCancel: _closeSearch,
                    )
                  else if (_path.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ToraMicro(_path, upper: false),
                      ),
                    ),
                  Expanded(
                    child: _visible.isEmpty
                        ? SingleChildScrollView(
                            child: NoMatches(
                              query: _searchController.text.trim(),
                              onClear: _clearSearch,
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                            itemCount: _visible.length,
                            itemBuilder: (BuildContext context, int index) {
                              final ScanDocument doc = _visible[index];
                              return DocumentTile(
                                document: doc,
                                isFirst: index == 0,
                                subtitle:
                                    '${doc.pageCount} '
                                    '${doc.pageCount == 1 ? 'page' : 'pages'}'
                                    ' · ${_stamp.format(doc.createdAt)}',
                                selecting: _selecting,
                                selected: _selected.contains(doc.id),
                                selectionOrder: _selected.contains(doc.id)
                                    ? _pickedDocs.indexWhere(
                                            (ScanDocument d) => d.id == doc.id,
                                          ) +
                                          1
                                    : null,
                                onLongPress: () => _toggleSelection(doc),
                                onTap: () => _selecting
                                    ? _toggleSelection(doc)
                                    : _open(doc),
                                onShare: () => DocumentActions.share(doc),
                                onShareJpg: () => DocumentActions.shareJpg(doc),
                                onCompress: () => DocumentActions.compressPdf(
                                  context,
                                  widget.store,
                                  doc,
                                ),
                                onDetails: () => DocumentActions.details(
                                  context,
                                  widget.store,
                                  doc,
                                  folderName: widget.folder.name,
                                ),
                                onRename: () => _rename(doc),
                                onCopy: () => _copy(doc),
                                onMove: () => _move(doc),
                                onDelete: () => _delete(doc),
                              );
                            },
                          ),
                  ),
                ],
              ),
        floatingActionButton: _selecting
            ? null
            : FloatingActionButton.extended(
                onPressed: _busy ? null : _scan,
                icon: const Icon(Icons.document_scanner_outlined, size: 20),
                label: const Text('SCAN HERE'),
              ),
      ),
    );
  }
}

class _EmptyFolder extends StatelessWidget {
  const _EmptyFolder({required this.path, this.onScan});

  final String path;
  final VoidCallback? onScan;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 90),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          const ToraMonogram(size: 64, outline: true),
          const SizedBox(height: 20),
          Text('This folder is empty', style: text.headlineMedium),
          const SizedBox(height: 8),
          Text(
            'Scan into it, or move a scan here from its menu.',
            style: text.bodyMedium,
          ),
          if (path.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            ToraMicro(path, upper: false),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: onScan,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Scan into folder'),
          ),
        ],
      ),
    );
  }
}
