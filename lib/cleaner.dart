import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'engine.dart';
import 'storage.dart';
import 'targets.dart';

enum Phase { idle, scanning, cleaning }

class Cleaner extends ChangeNotifier {
  Cleaner({
    required this.engine,
    required this.fixedTargets,
    required this.preferences,
    this.categories = const [],
    this.storageScanner = const StorageScanner(),
  }) : projectsFolder = preferences.getString(_folderKey);

  static const _folderKey = 'flutterProjectsFolder';

  final Engine engine;
  final List<CleanupTarget> fixedTargets;
  final SharedPreferences preferences;
  final List<StorageCategory> categories;
  final StorageScanner storageScanner;

  /// Overview sizes by category name. Empty until the first scan.
  final Map<String, Breakdown> storage = {};
  ({int used, int macOS})? disk;

  /// What no other row explains, or null until every row is measured.
  int? get systemDataBytes {
    final disk = this.disk;
    if (disk == null || storage.length < categories.length) return null;
    final known = storage.values.fold(0, (sum, row) => sum + bytesIn(row));
    final rest = disk.used - disk.macOS - known;
    return rest < 0 ? 0 : rest;
  }

  Future<Breakdown> breakDown(String path) =>
      storageScanner.measure(StorageCategory(name: path, folders: [path]));

  /// Where the user keeps Flutter projects, or null until they choose.
  String? projectsFolder;
  String? projectsError;
  List<CleanupTarget> projects = [];

  List<CleanupTarget> get targets => [...fixedTargets, ...projects];

  int get projectBytes => _sum(projects);

  /// Everything the user could clean from the app.
  int get potentialBytes => _sum(targets.where((target) => target.canClean));

  int _sum(Iterable<CleanupTarget> list) =>
      list.fold(0, (sum, target) => sum + bytesOf(target));

  Phase phase = Phase.idle;

  /// The target that is being cleaned right now.
  CleanupTarget? cleaning;
  int? freeBytes;

  /// A target without an entry has not been measured yet.
  final Map<String, ScanResult> results = {};

  /// Whole folder sizes by project id. Information only, so no total uses them.
  final Map<String, ScanResult> projectFolders = {};
  final Map<String, String> errors = {};
  final Set<String> _selected = {};

  /// What the last cleanup did, or null when there was none since the last scan.
  String? summary;

  /// Whether the last cleanup put anything in the Trash.
  bool movedToTrash = false;

  int bytesOf(CleanupTarget target) => _bytes(results[target.id]);

  int folderBytesOf(CleanupTarget project) =>
      _bytes(projectFolders[project.id]);

  static int _bytes(ScanResult? result) => switch (result) {
    Measured(:final bytes) => bytes,
    _ => 0,
  };

  /// Largest first, without targets that another one already includes.
  List<({String name, int bytes})> get chartBars =>
      [
          for (final target in fixedTargets)
            if (target.partOf == null && !target.sharesSpace)
              (name: target.name, bytes: bytesOf(target)),
          (name: 'Flutter projects', bytes: projectBytes),
        ].where((bar) => bar.bytes > 0).toList()
        ..sort((a, b) => b.bytes.compareTo(a.bytes));

  bool canCleanNow(CleanupTarget target) =>
      phase == Phase.idle && target.canClean && bytesOf(target) > 0;

  bool isSelected(CleanupTarget target) => _selected.contains(target.id);

  /// Never holds Flutter projects. Each one is cleaned from its own row.
  List<CleanupTarget> get selected => fixedTargets.where(isSelected).toList();

  int get selectedBytes =>
      selected.fold(0, (sum, target) => sum + bytesOf(target));

  void setSelected(CleanupTarget target, bool value) {
    if (!canCleanNow(target)) return;
    value ? _selected.add(target.id) : _selected.remove(target.id);
    notifyListeners();
  }

  void selectSafe() {
    _selected.addAll([
      for (final target in fixedTargets)
        if (target.safety == Safety.safe && canCleanNow(target)) target.id,
    ]);
    notifyListeners();
  }

  Future<void> scan() async {
    if (phase != Phase.idle) return;
    phase = Phase.scanning;
    results.clear();
    projectFolders.clear();
    storage.clear();
    disk = null;
    errors.clear();
    _selected.clear();
    summary = null;
    notifyListeners();
    freeBytes = await engine.freeBytes();
    if (categories.isNotEmpty) disk = await storageScanner.disk();
    await _findProjects();
    await _runAll([
      for (final target in targets) () => _measure(target),
      for (final category in categories)
        () async {
          storage[category.name] = await storageScanner.measure(category);
        },
      // Last, so that these slower reads never delay what can be cleaned.
      for (final project in projects) () => _measureFolder(project),
    ]);
    phase = Phase.idle;
    notifyListeners();
  }

  Future<void> chooseProjectsFolder(String path) async {
    if (phase != Phase.idle) return;
    phase = Phase.scanning;
    for (final project in projects) {
      results.remove(project.id);
      projectFolders.remove(project.id);
      errors.remove(project.id);
    }
    projectsFolder = path;
    projects = [];
    notifyListeners();
    await preferences.setString(_folderKey, path);
    await _findProjects();
    await _runAll([
      for (final project in projects) () => _measure(project),
      for (final project in projects) () => _measureFolder(project),
    ]);
    phase = Phase.idle;
    notifyListeners();
  }

  Future<void> _findProjects() async {
    projects = [];
    projectsError = null;
    final root = projectsFolder;
    if (root != null) {
      try {
        projects = [
          for (final path in await engine.findFlutterProjects(root))
            flutterProjectTarget(path, root: root),
        ];
      } on FileSystemException {
        projectsError = 'This folder could not be read. Choose it again.';
      }
    }
    notifyListeners();
  }

  Future<void> _measure(CleanupTarget target) async {
    results[target.id] = await engine.measure(target);
  }

  Future<void> _measureFolder(CleanupTarget target) async {
    if (target.measure case FlutterBuildSize(:final project)) {
      projectFolders[target.id] = await engine.measureFolder(project);
    }
  }

  Future<void> _runAll(List<Future<void> Function()> jobs) async {
    final queue = jobs.iterator;
    // Three at a time keeps the Mac usable while large folders are read.
    await Future.wait(
      List.generate(3, (_) async {
        while (queue.moveNext()) {
          await queue.current();
          notifyListeners();
        }
      }),
    );
  }

  /// Deletes everything in the Trash for good.
  Future<void> emptyTrash() async {
    if (phase != Phase.idle) return;
    phase = Phase.cleaning;
    summary = null;
    notifyListeners();
    final error = (await engine.emptyTrash()).error;
    freeBytes = await engine.freeBytes();
    movedToTrash = false;
    summary = error ?? 'The Trash is empty.';
    phase = Phase.idle;
    notifyListeners();
  }

  Future<void> clean(List<CleanupTarget> chosen) async {
    if (phase != Phase.idle || chosen.isEmpty) return;
    phase = Phase.cleaning;
    errors.clear();
    summary = null;
    notifyListeners();
    var trashed = 0;
    var deleted = 0;
    for (final target in chosen) {
      cleaning = target;
      notifyListeners();
      final before = bytesOf(target);
      final error = (await engine.clean(target)).error;
      if (error != null) errors[target.id] = error;
      final after = await engine.measure(target);
      results[target.id] = after;
      await _measureFolder(target);
      _selected.remove(target.id);
      if (after is Measured && after.bytes < before) {
        if (target.usesTrash) {
          trashed += before - after.bytes;
        } else {
          deleted += before - after.bytes;
        }
      }
      notifyListeners();
    }
    cleaning = null;
    freeBytes = await engine.freeBytes();
    movedToTrash = trashed > 0;
    summary = [
      if (trashed > 0)
        'Moved ${formatBytes(trashed)} to the Trash. Empty it to free the space.',
      if (deleted > 0) 'Deleted ${formatBytes(deleted)}.',
      if (errors.isNotEmpty) 'Some items were not fully cleaned. See below.',
      if (trashed == 0 && deleted == 0 && errors.isEmpty)
        'Nothing needed cleaning.',
    ].join(' ');
    phase = Phase.idle;
    notifyListeners();
  }
}

/// Decimal units, to match Finder and System Settings.
String formatBytes(int bytes) {
  if (bytes >= 1e9) return '${(bytes / 1e9).toStringAsFixed(1)} GB';
  if (bytes >= 1e6) return '${(bytes / 1e6).toStringAsFixed(0)} MB';
  return '${(bytes / 1e3).toStringAsFixed(0)} KB';
}
