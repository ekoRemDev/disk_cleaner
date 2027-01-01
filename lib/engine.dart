import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'targets.dart';

typedef CommandResult = ({int exitCode, String out, String err});
typedef RunCommand = Future<CommandResult> Function(
  String executable,
  List<String> arguments,
  Duration? timeout, {
  String? workingDirectory,
});

Future<CommandResult> runCommand(
  String executable,
  List<String> arguments,
  Duration? timeout, {
  String? workingDirectory,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
  );
  final out = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final err = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  var timedOut = false;
  final timer = timeout == null
      ? null
      : Timer(timeout, () {
          timedOut = true;
          process.kill(ProcessSignal.sigkill);
        });
  final exitCode = await process.exitCode;
  timer?.cancel();
  if (timedOut) {
    return (exitCode: -1, out: '', err: 'Took too long to respond.');
  }
  return (exitCode: exitCode, out: await out, err: await err);
}

sealed class ScanResult {
  const ScanResult();
}

class Measured extends ScanResult {
  const Measured(this.bytes, {this.incomplete = false});
  final int bytes;

  /// Some files could not be read, so the real size is larger.
  final bool incomplete;
}

class NotPresent extends ScanResult {
  const NotPresent();
}

class ScanFailed extends ScanResult {
  const ScanFailed(this.reason);
  final String reason;
}

/// Null [error] means the whole target was cleaned.
typedef CleanResult = ({String? error});

/// Parses sizes as Docker prints them, such as `8.888GB` or `1.86GB (18%)`.
int? parseDockerSize(String text) {
  final match = RegExp(r'^([\d.]+(?:e\+?\d+)?)\s*(B|kB|KB|MB|GB|TB)\b')
      .firstMatch(text.trim());
  final value = double.tryParse(match?.group(1) ?? '');
  if (match == null || value == null) return null;
  const units = {
    'B': 1,
    'kB': 1e3,
    'KB': 1e3,
    'MB': 1e6,
    'GB': 1e9,
    'TB': 1e12,
  };
  return (value * units[match.group(2)]!).round();
}

class Engine {
  Engine({
    required this.home,
    this.run = runCommand,
    String? docker,
    String? flutter,
  }) : _docker = docker ?? _findDocker(home),
       _flutter = flutter ?? _findFlutter(home);

  final String home;
  final RunCommand run;
  final String? _docker;
  final String? _flutter;

  // Apps opened from Finder do not get the shell's PATH.
  static String? _findDocker(String home) => [
    '/usr/local/bin/docker',
    '/opt/homebrew/bin/docker',
    '$home/.docker/bin/docker',
    '/Applications/Docker.app/Contents/Resources/bin/docker',
  ].where((path) => File(path).existsSync()).firstOrNull;

  static String? _findFlutter(String home) => [
    for (final folder in (Platform.environment['PATH'] ?? '').split(':'))
      if (folder.startsWith('/')) '$folder/flutter',
    '$home/flutter/bin/flutter',
    '$home/development/flutter/bin/flutter',
    '$home/develop/flutter/bin/flutter',
    '$home/fvm/default/bin/flutter',
    '/opt/homebrew/bin/flutter',
    '/usr/local/bin/flutter',
  ].where((path) => File(path).existsSync()).firstOrNull;

  Future<int?> freeBytes() async {
    try {
      final result = await run('/bin/df', [
        '-k',
        '/System/Volumes/Data',
      ], const Duration(seconds: 10));
      final fields = result.out.trim().split('\n').last.split(RegExp(r'\s+'));
      final kilobytes = fields.length > 3 ? int.tryParse(fields[3]) : null;
      return kilobytes == null ? null : kilobytes * 1024;
    } on IOException {
      return null;
    }
  }

  static const _countTrash =
      'tell application "Finder" to count (items of trash)';

  /// How many items are in the Trash. Goes through Finder, because macOS does
  /// not let an app read the Trash folder without Full Disk Access.
  Future<({int? count, String? error})> trashCount() =>
      _askFinder([_countTrash], const Duration(minutes: 2));

  /// Deletes everything in the Trash, including what other apps put there.
  Future<CleanResult> emptyTrash() async {
    final (:count, :error) = await _askFinder([
      'with timeout of 3600 seconds',
      'tell application "Finder" to empty trash',
      'end timeout',
      _countTrash,
    ], null);
    if (count != null && count > 0) {
      return (error: '$count items are still in the Trash.');
    }
    return (error: error);
  }

  /// Runs an AppleScript whose last line returns a number.
  Future<({int? count, String? error})> _askFinder(
    List<String> script,
    Duration? timeout,
  ) async {
    try {
      final result = await run('/usr/bin/osascript', [
        for (final line in script) ...['-e', line],
      ], timeout);
      final count = int.tryParse(result.out.trim());
      if (result.exitCode == 0 && count != null) {
        return (count: count, error: null);
      }
      return (
        count: null,
        error: switch (result.err) {
          final err when err.contains('-1743') =>
            'Allow Disk Cleaner to control Finder in System Settings, '
                'Privacy & Security, Automation.',
          final err when err.contains('-128') => 'Emptying was cancelled.',
          final err => _firstLine(err),
        },
      );
    } on IOException catch (error) {
      return (count: null, error: '$error');
    }
  }

  Future<ScanResult> measure(CleanupTarget target) => _orFailure(
    () => switch (target.measure) {
      FolderSize(:final path) => _folderSize(path),
      FolderGroupSize(:final patterns) => _folderGroupSize(patterns),
      FlutterBuildSize(:final project) => _flutterBuildSize(project),
      UnavailableSimulatorsSize() => _unavailableSimulators(),
      SimulatorRuntimesSize() => _simulatorRuntimes(),
      DockerSize(:final type, :final column) => _dockerSize(type, column),
    },
  );

  /// Everything in the folder at [path], not only what can be cleaned.
  Future<ScanResult> measureFolder(String path) =>
      _orFailure(() => _folderSize(path));

  Future<ScanResult> _orFailure(Future<ScanResult> Function() measure) async {
    try {
      return await measure();
    } on IOException catch (error) {
      return ScanFailed('$error');
    } on FormatException {
      return const ScanFailed('Could not read the tool\'s answer.');
    }
  }

  Future<ScanResult> _folderSize(String path) async {
    if (!Directory(path).existsSync()) return const NotPresent();
    final result = await run('/usr/bin/du', [
      '-skx',
      path,
    ], const Duration(minutes: 10));
    final kilobytes = int.tryParse(result.out.split('\t').first.trim());
    if (kilobytes == null) {
      return ScanFailed(
        result.err.contains('Operation not permitted')
            ? 'Needs Full Disk Access.'
            : _firstLine(result.err),
      );
    }
    return Measured(kilobytes * 1024, incomplete: result.exitCode != 0);
  }

  Future<ScanResult> _folderGroupSize(List<String> patterns) async {
    final folders = patterns.expand(_matches).toList();
    if (folders.isEmpty) return const NotPresent();
    var bytes = 0;
    var incomplete = false;
    for (final folder in folders) {
      switch (await _folderSize(folder)) {
        case Measured(bytes: final size, incomplete: final partly):
          bytes += size;
          incomplete |= partly;
        case NotPresent():
          break;
        case final ScanFailed failed:
          return failed;
      }
    }
    return Measured(bytes, incomplete: incomplete);
  }

  /// The existing folders that [pattern] names. A `*` never matches a link.
  static List<String> _matches(String pattern) {
    final star = pattern.indexOf('/*/');
    if (star < 0) return [if (Directory(pattern).existsSync()) pattern];
    final parent = Directory(pattern.substring(0, star));
    if (!parent.existsSync()) return const [];
    return [
      for (final entry in parent.listSync(followLinks: false))
        if (entry is Directory)
          ..._matches('${entry.path}${pattern.substring(star + 2)}'),
    ];
  }

  Future<ScanResult> _unavailableSimulators() async {
    final result = await run('/usr/bin/xcrun', [
      'simctl',
      'list',
      'devices',
      'unavailable',
      '-j',
    ], const Duration(minutes: 1));
    if (result.exitCode != 0) return ScanFailed(_firstLine(result.err));
    if (jsonDecode(result.out) case {
      'devices': final Map<String, dynamic> runtimes,
    }) {
      var bytes = 0;
      for (final device in runtimes.values.expand((list) => list as List)) {
        if (device case {'dataPathSize': final int size}) bytes += size;
      }
      return Measured(bytes);
    }
    return const ScanFailed('Could not read the simulator list.');
  }

  Future<ScanResult> _simulatorRuntimes() async {
    final result = await run('/usr/bin/xcrun', [
      'simctl',
      'runtime',
      'list',
      '-j',
    ], const Duration(minutes: 1));
    if (result.exitCode != 0) return ScanFailed(_firstLine(result.err));
    if (jsonDecode(result.out) case final Map<String, dynamic> runtimes) {
      var bytes = 0;
      for (final runtime in runtimes.values) {
        if (runtime case {'sizeBytes': final int size}) bytes += size;
      }
      return Measured(bytes);
    }
    return const ScanFailed('Could not read the runtime list.');
  }

  Future<ScanResult> _dockerSize(String type, String column) async {
    final docker = _docker;
    if (docker == null) return const NotPresent();
    final result = await run(docker, [
      'system',
      'df',
      '--format',
      '{{json .}}',
    ], const Duration(minutes: 1));
    if (result.exitCode != 0) {
      return const ScanFailed('Start Docker to see this.');
    }
    for (final line in const LineSplitter().convert(result.out)) {
      if (line.trim().isEmpty) continue;
      final row = jsonDecode(line);
      if (row is Map && row['Type'] == type) {
        final bytes = parseDockerSize('${row[column]}');
        if (bytes != null) return Measured(bytes);
      }
    }
    return const ScanFailed('Could not read Docker\'s answer.');
  }

  Future<CleanResult> clean(CleanupTarget target) async {
    try {
      final blocker = target.mustBeClosed;
      if (blocker != null) {
        final check = await run(
          '/usr/bin/pgrep',
          _pgrepArguments(blocker),
          const Duration(seconds: 10),
        );
        // pgrep exits with 1 only when it looked and found nothing.
        if (check.exitCode == 0) {
          return (error: 'Close ${_label(blocker)} and try again.');
        }
        if (check.exitCode != 1) {
          return (
            error: 'Could not check whether ${_label(blocker)} is running.',
          );
        }
      }
      switch ((target.cleanup, target.measure)) {
        case (TrashContents(), FolderSize(:final path)):
          return await _trashContents(path);
        case (TrashContents(), FolderGroupSize(:final patterns)):
          final errors = [
            for (final path in patterns.expand(_matches))
              (await _trashContents(path)).error,
          ].nonNulls;
          return (error: errors.firstOrNull);
        case (FlutterClean(), FlutterBuildSize(:final project)):
          return await _flutterClean(project);
        case (DeleteWithTool(:final executable, :final arguments), _):
          final resolved = executable == 'docker' ? _docker : executable;
          if (resolved == null) return (error: '$executable is not installed.');
          final result = await run(resolved, arguments, null);
          return (error: result.exitCode == 0 ? null : _firstLine(result.err));
        default:
          return (error: 'This item is never cleaned by the app.');
      }
    } on FileSystemException catch (error) {
      const notPermitted = 1;
      return (
        error: error.osError?.errorCode == notPermitted
            ? 'Allow Disk Cleaner in System Settings, Privacy & Security, '
                  'Full Disk Access.'
            : '$error',
      );
    } on IOException catch (error) {
      return (error: '$error');
    }
  }

  // The Gradle daemon is a Java process, so only its full command line names it.
  static List<String> _pgrepArguments(String process) =>
      process == 'GradleDaemon' ? ['-f', process] : ['-x', process];

  static String _label(String process) =>
      process == 'GradleDaemon' ? 'Gradle (run: gradle --stop)' : process;

  Future<CleanResult> _trashContents(String path) async {
    final folder = Directory(path);
    if (!folder.existsSync()) return (error: null);
    if (!path.startsWith('$home/')) {
      return (error: 'Skipped: this folder is outside your home folder.');
    }
    // A link anywhere in the path could point the cleanup at another folder.
    final realHome = Directory(home).resolveSymbolicLinksSync();
    if (folder.resolveSymbolicLinksSync() !=
        path.replaceFirst(home, realHome)) {
      return (error: 'Skipped: this folder is a link to another place.');
    }
    final children = folder
        .listSync(followLinks: false)
        .map((entry) => entry.path)
        .toList();
    return _trash(children);
  }

  Future<CleanResult> _trash(List<String> paths) async {
    for (var start = 0; start < paths.length; start += 200) {
      await run('/usr/bin/trash', paths.skip(start).take(200).toList(), null);
    }
    // The trash tool can exit with 0 after a failed move, so look at the folder.
    final left = paths
        .where(
          (child) =>
              FileSystemEntity.typeSync(child, followLinks: false) !=
              FileSystemEntityType.notFound,
        )
        .length;
    return (
      error: left == 0
          ? null
          : '$left of ${paths.length} items could not be moved to the Trash.',
    );
  }

  /// Flutter projects in [root], without following links.
  Future<List<String>> findFlutterProjects(String root) async {
    const skipped = {
      'build', 'Pods', 'node_modules', //
      'android', 'ios', 'macos', 'linux', 'windows', 'web',
    };
    final projects = <String>[];
    Future<void> visit(Directory folder, int depth) async {
      final List<FileSystemEntity> entries;
      try {
        entries = await folder.list(followLinks: false).toList();
      } on FileSystemException {
        // An unreadable folder must not hide the projects next to it.
        if (depth == 0) rethrow;
        return;
      }
      for (final entry in entries) {
        final name = entry.path.split('/').last;
        if (entry is File && name == 'pubspec.yaml') {
          final text = utf8.decode(
            await entry.readAsBytes(),
            allowMalformed: true,
          );
          if (RegExp(r'^\s+sdk:\s*flutter\b', multiLine: true).hasMatch(text)) {
            projects.add(folder.path);
          }
        } else if (entry is Directory &&
            depth < 6 &&
            !name.startsWith('.') &&
            !skipped.contains(name)) {
          await visit(entry, depth + 1);
        }
      }
    }

    await visit(Directory(root), 0);
    return projects..sort();
  }

  /// The large folders `flutter clean` deletes, without links.
  List<String> _flutterBuildFolders(String project) => [
    for (final name in ['build', '.dart_tool'])
      if (FileSystemEntity.typeSync('$project/$name', followLinks: false) ==
          FileSystemEntityType.directory)
        name,
  ];

  /// Whether Git tracks files that `flutter clean` would delete in [project].
  Future<bool> _buildIsCommitted(String project) async {
    final git = await run('/usr/bin/git', [
      '-C',
      project,
      'ls-files',
      '-z',
      '--',
      'build',
      '.dart_tool',
    ], const Duration(seconds: 30));
    if (git.exitCode == 0) return git.out.isNotEmpty;
    if (git.err.contains('not a git repository')) return false;
    throw FileSystemException(
      'Could not check Git: ${_firstLine(git.err)}',
      project,
    );
  }

  Future<CleanResult> _flutterClean(String project) async {
    final flutter = _flutter;
    if (flutter == null) return (error: 'Flutter was not found.');
    if (await _buildIsCommitted(project)) {
      return (error: 'Skipped: its build files are committed to Git.');
    }
    final result = await run(
      flutter,
      ['clean'],
      const Duration(minutes: 10),
      workingDirectory: project,
    );
    if (result.exitCode != 0) {
      return (
        error: _firstLine(result.err.trim().isEmpty ? result.out : result.err),
      );
    }
    // flutter clean exits with 0 after a failed delete, so look at the folder.
    final left = _flutterBuildFolders(project);
    return (
      error: left.isEmpty
          ? null
          : 'flutter clean could not remove ${left.join(' and ')}.',
    );
  }

  Future<ScanResult> _flutterBuildSize(String project) async {
    final folders = _flutterBuildFolders(project);
    if (folders.isEmpty || await _buildIsCommitted(project)) {
      return const Measured(0);
    }
    final result = await run('/usr/bin/du', [
      '-skx',
      for (final name in folders) '$project/$name',
    ], const Duration(minutes: 10));
    var kilobytes = 0;
    for (final line in const LineSplitter().convert(result.out)) {
      kilobytes += int.parse(line.split('\t').first.trim());
    }
    return Measured(kilobytes * 1024, incomplete: result.exitCode != 0);
  }

  static String _firstLine(String text) {
    final line = text.trim().split('\n').first;
    return line.isEmpty ? 'The command failed without a message.' : line;
  }
}
