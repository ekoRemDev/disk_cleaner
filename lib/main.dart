import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show appBuildName, appBuildNumber;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cleaner.dart';
import 'engine.dart';
import 'size_chart.dart';
import 'storage.dart';
import 'storage_view.dart';
import 'targets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final home = Platform.environment['HOME']!;
  String ask(String command, String argument) =>
      '${Process.runSync(command, [argument]).stdout}'.trim();
  final targets = buildTargets(
    home: home,
    uid: ask('/usr/bin/id', '-u'),
    userTemp: Directory(ask('/usr/bin/getconf', 'DARWIN_USER_TEMP_DIR'))
        .parent
        .path,
  );
  runApp(
    DiskCleanerApp(
      cleaner: Cleaner(
        engine: Engine(home: home),
        fixedTargets: targets,
        categories: buildCategories(home),
        preferences: await SharedPreferences.getInstance(),
      ),
      pickFolder: (current) => getDirectoryPath(
        initialDirectory: current,
        confirmButtonText: 'Choose',
      ),
      reveal: (path) => Process.run('/usr/bin/open', ['-R', path]),
      openTrash: () => Process.run('/usr/bin/open', ['$home/.Trash']),
    ),
  );
}

class DiskCleanerApp extends StatelessWidget {
  const DiskCleanerApp({
    super.key,
    required this.cleaner,
    required this.pickFolder,
    required this.reveal,
    required this.openTrash,
    this.version = appBuildName,
    this.buildNumber = appBuildNumber,
  });

  final Cleaner cleaner;
  final Future<String?> Function(String? current) pickFolder;
  final void Function(String path) reveal;
  final VoidCallback openTrash;

  /// From `version` in pubspec.yaml, which the build puts into the app.
  final String? version;
  final String? buildNumber;

  // The colors of the owl in logo/owl.svg.
  static const _purple = Color(0xFF552583);
  static const _deepPurple = Color(0xFF2B1145);
  static const _gold = Color(0xFFFDB927);

  /// Gold is too pale to read on white, so it leads only in dark mode.
  static ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: _purple,
        brightness: brightness,
        primary: dark ? _gold : _purple,
        onPrimary: dark ? _deepPurple : Colors.white,
        secondaryContainer: dark ? _purple : _gold,
        onSecondaryContainer: dark ? Colors.white : _deepPurple,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Disk Cleaner',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: HomePage(
      cleaner: cleaner,
      pickFolder: pickFolder,
      reveal: reveal,
      openTrash: openTrash,
      version: version == null
          ? null
          : 'Version $version${buildNumber == null ? '' : ' ($buildNumber)'}',
    ),
  );
}

const _sections = {
  Safety.safe: ('Safe to clean', 'Can be rebuilt or downloaded again'),
  Safety.review: ('Review first', 'May hold app data or slow you down later'),
  Safety.protected: ('Protected', 'Never cleaned by this app'),
};

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.cleaner,
    required this.pickFolder,
    required this.reveal,
    required this.openTrash,
    required this.version,
  });

  final Cleaner cleaner;
  final Future<String?> Function(String? current) pickFolder;
  final void Function(String path) reveal;
  final VoidCallback openTrash;
  final String? version;

  @override
  State<HomePage> createState() => _HomePageState();
}

enum _ProjectSort { size, name }

class _HomePageState extends State<HomePage> {
  bool _showProjects = false;
  _ProjectSort _projectSort = _ProjectSort.size;

  int _compareProjects(CleanupTarget a, CleanupTarget b) {
    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    if (_projectSort == _ProjectSort.name) return byName;
    final byCleanable = cleaner.bytesOf(b).compareTo(cleaner.bytesOf(a));
    if (byCleanable != 0) return byCleanable;
    final byFolder = cleaner
        .folderBytesOf(b)
        .compareTo(cleaner.folderBytesOf(a));
    return byFolder == 0 ? byName : byFolder;
  }

  Cleaner get cleaner => widget.cleaner;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: cleaner,
    builder: (context, _) => Scaffold(
      body: Column(
        children: [
          _header(context),
          if (cleaner.phase != Phase.idle) const LinearProgressIndicator(),
          if (cleaner.summary case final summary?) _summary(context, summary),
          Expanded(
            // Clips row highlights, which are drawn on the nearest Material.
            child: Material(
              type: MaterialType.transparency,
              clipBehavior: Clip.hardEdge,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                children: [
                  StorageView(cleaner: cleaner, reveal: widget.reveal),
                  const SizedBox(height: 20),
                  SizeChart(cleaner: cleaner),
                  ..._projects(context),
                  for (final safety in Safety.values)
                    ..._section(context, safety),
                ],
              ),
            ),
          ),
          _footer(context),
        ],
      ),
    ),
  );

  Widget _header(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final free = cleaner.freeBytes;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Disk Cleaner', style: text.headlineSmall),
                    if (widget.version case final version?)
                      Text(version, style: text.bodySmall),
                  ],
                ),
                Text(
                  free == null
                      ? 'Scan to see what is using your disk.'
                      : '${formatBytes(free)} free. '
                            'You could clean up to ${formatBytes(cleaner.potentialBytes)}.',
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: cleaner.phase == Phase.idle
                ? () => _confirmEmptyTrash(context)
                : null,
            child: const Text('Empty Trash…'),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            onPressed: cleaner.phase == Phase.idle ? cleaner.scan : null,
            child: Text(cleaner.phase == Phase.scanning ? 'Scanning…' : 'Scan'),
          ),
        ],
      ),
    );
  }

  Widget _summary(BuildContext context, String summary) => Container(
    width: double.infinity,
    color: Theme.of(context).colorScheme.secondaryContainer,
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
    child: Row(
      children: [
        Expanded(child: Text(summary)),
        if (cleaner.movedToTrash)
          TextButton(
            onPressed: widget.openTrash,
            child: const Text('Open Trash'),
          ),
      ],
    ),
  );

  List<Widget> _projects(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final folder = cleaner.projectsFolder;
    final idle = cleaner.phase == Phase.idle;
    final rows = [...cleaner.projects]..sort(_compareProjects);
    final status = switch ((folder, cleaner.projectsError)) {
      (null, _) => 'Choose the folder where you keep your Flutter projects.',
      (_, final error?) => error,
      _ when cleaner.phase == Phase.scanning => 'Looking for projects…',
      _ when cleaner.results.isEmpty => 'Scan to see what you could save.',
      _ =>
        '${cleaner.projects.length} projects found. You could save '
            '${formatBytes(cleaner.projectBytes)}. Run flutter pub get in a '
            'project after cleaning it.',
    };
    final failed = rows
        .where((project) => cleaner.errors.containsKey(project.id))
        .length;
    return [
      Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Row(
          children: [
            if (rows.isNotEmpty)
              IconButton(
                tooltip: _showProjects ? 'Hide projects' : 'Show projects',
                onPressed: () => setState(() => _showProjects = !_showProjects),
                icon: Icon(
                  _showProjects ? Icons.expand_more : Icons.chevron_right,
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Flutter projects', style: text.titleMedium),
                  if (folder != null) Text(folder, style: text.bodySmall),
                  Text(status, style: text.bodySmall),
                  // Keeps this visible while the list is closed.
                  if (failed > 0)
                    Text(
                      '$failed could not be cleaned. Open the list to see why.',
                      style: text.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
            TextButton(
              onPressed: idle
                  ? () async {
                      final path = await widget.pickFolder(folder);
                      if (path != null) {
                        await cleaner.chooseProjectsFolder(path);
                      }
                    }
                  : null,
              child: Text(folder == null ? 'Choose folder…' : 'Change…'),
            ),
          ],
        ),
      ),
      if (_showProjects && rows.isNotEmpty) ...[
        Row(
          children: [
            Text('Sort by', style: text.bodySmall),
            const SizedBox(width: 12),
            SegmentedButton(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(
                  value: _ProjectSort.size,
                  label: Text('Cleanable size'),
                ),
                ButtonSegment(value: _ProjectSort.name, label: Text('Name')),
              ],
              selected: {_projectSort},
              onSelectionChanged: (value) =>
                  setState(() => _projectSort = value.single),
            ),
          ],
        ),
        for (final project in rows) _row(context, project),
      ],
    ];
  }

  List<Widget> _section(BuildContext context, Safety safety) {
    final (title, subtitle) = _sections[safety]!;
    final text = Theme.of(context).textTheme;
    final rows =
        cleaner.fixedTargets.where((target) => target.safety == safety).toList()
          ..sort((a, b) => cleaner.bytesOf(b).compareTo(cleaner.bytesOf(a)));
    return [
      Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(title, style: text.titleMedium),
            const SizedBox(width: 12),
            Expanded(child: Text(subtitle, style: text.bodySmall)),
            if (safety == Safety.safe)
              TextButton(
                onPressed: rows.any(cleaner.canCleanNow)
                    ? cleaner.selectSafe
                    : null,
                child: const Text('Select all safe'),
              ),
          ],
        ),
      ),
      for (final target in rows) _row(context, target),
    ];
  }

  Widget _row(BuildContext context, CleanupTarget target) {
    final colors = Theme.of(context).colorScheme;
    final error = cleaner.errors[target.id];
    final advice = switch (target.cleanup) {
      ReportOnly(:final advice) => ' $advice',
      _ => '',
    };
    final isProject = target.cleanup is FlutterClean;
    return ListTile(
      key: ValueKey(target.id),
      contentPadding: EdgeInsets.only(left: isProject ? 40 : 0),
      onTap: !isProject && cleaner.canCleanNow(target)
          ? () => cleaner.setSelected(target, !cleaner.isSelected(target))
          : null,
      leading: isProject
          ? null
          : target.canClean
          ? Checkbox(
              value: cleaner.isSelected(target),
              onChanged: cleaner.canCleanNow(target)
                  ? (value) => cleaner.setSelected(target, value!)
                  : null,
            )
          : SizedBox(
              width: 40,
              child: Icon(
                target.safety == Safety.protected
                    ? Icons.lock_outline
                    : Icons.info_outline,
                size: 20,
              ),
            ),
      title: Text(target.name),
      subtitle: error == null
          ? Text('${target.effect}$advice')
          : Text(error, style: TextStyle(color: colors.error)),
      trailing: isProject
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    _size(context, target),
                    Text(
                      _folderSize(target),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: cleaner.canCleanNow(target)
                      ? () => _confirm(context, [target])
                      : null,
                  child: Text(
                    cleaner.cleaning == target ? 'Cleaning…' : 'Clean…',
                  ),
                ),
              ],
            )
          : _size(context, target),
    );
  }

  String _folderSize(CleanupTarget project) =>
      switch (cleaner.projectFolders[project.id]) {
        null =>
          cleaner.phase == Phase.scanning ? 'Whole folder…' : 'Whole folder –',
        Measured(:final bytes, :final incomplete) =>
          'Whole folder ${incomplete ? 'at least ' : ''}${formatBytes(bytes)}',
        NotPresent() => 'Folder not found',
        ScanFailed() => 'Whole folder could not be read',
      };

  Widget _size(BuildContext context, CleanupTarget target) {
    final style = Theme.of(context).textTheme.bodyLarge;
    return switch (cleaner.results[target.id]) {
      null =>
        cleaner.phase == Phase.scanning
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Text('–'),
      Measured(bytes: 0, incomplete: false) => Text(
        // The size is build output only, so the project itself is not empty.
        target.cleanup is FlutterClean ? 'Nothing to clean' : 'Empty',
      ),
      Measured(:final bytes, :final incomplete) => Text(
        '${incomplete ? 'At least ' : ''}${formatBytes(bytes)}'
        '${target.cleanup is FlutterClean ? ' to clean' : ''}',
        style: style,
      ),
      NotPresent() => const Text('Not found'),
      ScanFailed(:final reason) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 200),
        child: Text(reason, textAlign: TextAlign.end),
      ),
    };
  }

  Widget _footer(BuildContext context) => Material(
    key: const ValueKey('footer'),
    elevation: 4,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Row(
        children: [
          Expanded(
            child: Text(
              cleaner.selected.isEmpty
                  ? 'Nothing selected'
                  : '${cleaner.selected.length} selected, '
                        '${formatBytes(cleaner.selectedBytes)}',
            ),
          ),
          FilledButton(
            onPressed:
                cleaner.phase == Phase.idle && cleaner.selected.isNotEmpty
                ? () => _confirm(context, cleaner.selected)
                : null,
            child: Text(
              cleaner.fixedTargets.contains(cleaner.cleaning)
                  ? 'Cleaning…'
                  : 'Clean…',
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> _confirmEmptyTrash(BuildContext context) async {
    final (:count, :error) = await cleaner.engine.trashCount();
    if (!context.mounted) return;
    final canEmpty = count != null && count > 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(canEmpty ? 'Empty the Trash?' : 'Trash'),
        content: Text(switch (count) {
          null => error ?? 'Could not read the Trash.',
          0 => 'The Trash is already empty.',
          _ =>
            'This permanently deletes everything in the Trash ($count '
                '${count == 1 ? 'item' : 'items'}), including things you put '
                'there yourself. This cannot be undone.',
        }),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(canEmpty ? 'Cancel' : 'Close'),
          ),
          if (canEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Empty Trash'),
            ),
        ],
      ),
    );
    if (confirmed == true) await cleaner.emptyTrash();
  }

  Future<void> _confirm(
    BuildContext context,
    List<CleanupTarget> chosen,
  ) async {
    final total = chosen.fold(
      0,
      (sum, target) => sum + cleaner.bytesOf(target),
    );
    final trash = chosen.where((target) => target.usesTrash).toList();
    final flutter = chosen
        .where((target) => target.cleanup is FlutterClean)
        .toList();
    final permanent = chosen
        .where((target) => target.cleanup is DeleteWithTool)
        .toList();
    String line(CleanupTarget target) =>
        '• ${target.name}, ${formatBytes(cleaner.bytesOf(target))}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Clean ${formatBytes(total)}?'),
        content: SingleChildScrollView(
          child: Text(
            [
              if (trash.isNotEmpty)
                ['Move to the Trash:', ...trash.map(line)].join('\n'),
              if (permanent.isNotEmpty)
                [
                  'Delete permanently. This cannot be undone:',
                  ...permanent.map(line),
                ].join('\n'),
              if (flutter.isNotEmpty)
                [
                  'Run flutter clean. This permanently deletes build files, '
                      'including built apps such as APKs:',
                  ...flutter.map(line),
                ].join('\n'),
            ].join('\n\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              trash.length == chosen.length ? 'Move to Trash' : 'Clean',
            ),
          ),
        ],
      ),
    );
    if (confirmed == true) await cleaner.clean(chosen);
  }
}
