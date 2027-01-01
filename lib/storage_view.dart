import 'package:material_ui/material_ui.dart';

import 'cleaner.dart';
import 'storage.dart';

class StorageView extends StatelessWidget {
  const StorageView({super.key, required this.cleaner, required this.reveal});

  final Cleaner cleaner;

  /// Shows a path in Finder.
  final void Function(String path) reveal;

  @override
  Widget build(BuildContext context) {
    if (cleaner.storage.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final hidden = cleaner.storage.values.any((result) => result.incomplete);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Storage on this Mac', style: text.titleMedium),
        Text(
          'Measured folder by folder. System Settings groups files '
          'differently, so its sizes differ. Open a row to see its '
          'largest folders.'
          '${hidden ? ' For rows marked "At least", allow Disk Cleaner in '
                    'System Settings, Privacy & Security, Full Disk Access.' : ''}',
          style: text.bodySmall,
        ),
        for (final category in cleaner.categories)
          if (cleaner.storage[category.name] case final result?)
            ExpansionTile(
              key: PageStorageKey('storage:${category.name}'),
              tilePadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(category.name),
              trailing: Text(
                '${result.incomplete ? 'At least ' : ''}'
                '${formatBytes(bytesIn(result))}',
                style: text.bodyLarge,
              ),
              children: _items(result),
            ),
        if (cleaner.disk case final disk?)
          _plain(context, 'macOS, including swap', disk.macOS),
        if (cleaner.systemDataBytes case final bytes?)
          _plain(context, 'System Data and everything else', bytes),
      ],
    );
  }

  Widget _plain(BuildContext context, String name, int bytes) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const SizedBox(width: 24),
    title: Text(name),
    trailing: Text(
      formatBytes(bytes),
      style: Theme.of(context).textTheme.bodyLarge,
    ),
  );

  static const _shown = 12;

  List<Widget> _items(Breakdown result) => [
    for (final item in result.items.take(_shown))
      _FolderTile(
        key: PageStorageKey('folder:${item.path}'),
        item: item,
        load: cleaner.breakDown,
        reveal: reveal,
        children: _items,
      ),
    if (result.items.length > _shown)
      ListTile(
        dense: true,
        title: Text('${result.items.length - _shown} smaller items'),
        trailing: Text(
          formatBytes(
            result.items.skip(_shown).fold(0, (sum, item) => sum + item.bytes),
          ),
        ),
      ),
  ];
}

class _FolderTile extends StatefulWidget {
  const _FolderTile({
    super.key,
    required this.item,
    required this.load,
    required this.reveal,
    required this.children,
  });

  final StorageItem item;
  final Future<Breakdown> Function(String path) load;
  final void Function(String path) reveal;
  final List<Widget> Function(Breakdown result) children;

  @override
  State<_FolderTile> createState() => _FolderTileState();
}

class _FolderTileState extends State<_FolderTile> {
  Future<Breakdown>? _contents;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(formatBytes(item.bytes)),
        IconButton(
          tooltip: 'Show in Finder',
          iconSize: 18,
          icon: const Icon(Icons.folder_open),
          onPressed: () => widget.reveal(item.path),
        ),
      ],
    );
    if (!item.canOpen) {
      return ListTile(dense: true, title: Text(item.name), trailing: trailing);
    }
    return ExpansionTile(
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      childrenPadding: const EdgeInsets.only(left: 24),
      title: Text(item.name),
      trailing: trailing,
      onExpansionChanged: (open) {
        if (open) {
          setState(() {
            _contents ??= widget.load(item.path);
          });
        }
      },
      children: [
        FutureBuilder(
          future: _contents,
          builder: (context, snapshot) => switch (snapshot) {
            AsyncSnapshot(:final data?) => Column(
              children: widget.children(data),
            ),
            AsyncSnapshot(hasError: true) => const ListTile(
              dense: true,
              title: Text('This folder could not be read.'),
            ),
            _ => const LinearProgressIndicator(),
          },
        ),
      ],
    );
  }
}
