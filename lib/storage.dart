import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'engine.dart';

/// One row of the storage overview, named like in macOS System Settings.
/// Apple does not publish its grouping rules, so sizes differ from Apple's.
class StorageCategory {
  const StorageCategory({
    required this.name,
    required this.folders,
    this.leaveOut = const {},
    this.visibleOnly = false,
  });

  final String name;

  /// The items directly inside these folders make up the category.
  final List<String> folders;

  /// Paths that belong to another category.
  final Set<String> leaveOut;
  final bool visibleOnly;
}

List<StorageCategory> buildCategories(String home) {
  final photos = '$home/Pictures/Photos Library.photoslibrary';
  return [
    StorageCategory(
      name: 'Applications',
      folders: ['/Applications', '$home/Applications'],
    ),
    StorageCategory(
      name: 'Developer',
      folders: ['$home/Library/Developer', '/Library/Developer'],
    ),
    StorageCategory(
      name: 'Documents',
      folders: [home],
      leaveOut: {'$home/Library', '$home/Applications', photos},
      visibleOnly: true,
    ),
    StorageCategory(
      name: 'iCloud Drive',
      folders: ['$home/Library/Mobile Documents'],
    ),
    StorageCategory(name: 'Mail', folders: ['$home/Library/Mail']),
    StorageCategory(name: 'Photos', folders: [photos]),
  ];
}

class StorageItem {
  const StorageItem(this.path, this.bytes, {required this.canOpen});
  final String path;
  final int bytes;

  /// False for files and for bundles such as apps, which look like one file.
  final bool canOpen;

  String get name => path.split('/').last;
}

/// Items are largest first. [incomplete] means macOS kept some of them private.
typedef Breakdown = ({List<StorageItem> items, bool incomplete});

int bytesIn(Breakdown breakdown) =>
    breakdown.items.fold(0, (sum, item) => sum + item.bytes);

class StorageScanner {
  const StorageScanner({this.run = runCommand});

  final RunCommand run;

  Future<Breakdown> measure(StorageCategory category) async {
    final paths = <String>[];
    var incomplete = false;
    for (final folder in category.folders) {
      if (FileSystemEntity.typeSync(folder) == FileSystemEntityType.notFound) {
        continue;
      }
      try {
        await for (final entry in Directory(folder).list(followLinks: false)) {
          if (category.leaveOut.contains(entry.path)) continue;
          if (category.visibleOnly && entry.path.split('/').last[0] == '.') {
            continue;
          }
          paths.add(entry.path);
        }
      } on FileSystemException {
        incomplete = true;
      }
    }
    final items = <StorageItem>[];
    for (var start = 0; start < paths.length; start += 500) {
      final result = await run('/usr/bin/du', [
        '-skx',
        for (final path in category.leaveOut) ...['-I', path.split('/').last],
        ...paths.skip(start).take(500),
      ], const Duration(minutes: 15));
      if (result.exitCode != 0) incomplete = true;
      for (final line in const LineSplitter().convert(result.out)) {
        final tab = line.indexOf('\t');
        final kilobytes = tab < 0 ? null : int.tryParse(line.substring(0, tab));
        if (kilobytes == null) continue;
        final path = line.substring(tab + 1);
        items.add(
          StorageItem(path, kilobytes * 1024, canOpen: _isPlainFolder(path)),
        );
      }
    }
    items.sort((a, b) => b.bytes.compareTo(a.bytes));
    return (items: items, incomplete: incomplete);
  }

  static bool _isPlainFolder(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.directory &&
      !RegExp(r'\.(app|photoslibrary|bundle|framework)$').hasMatch(path);

  /// Bytes used on the whole disk, and by macOS itself including swap.
  Future<({int used, int macOS})?> disk() async {
    final result = await run('/bin/df', [
      '-k',
      '/',
      '/System/Volumes/Preboot',
      '/System/Volumes/VM',
      '/System/Volumes/Update',
    ], const Duration(seconds: 10));
    final rows = [
      for (final line in result.out.trim().split('\n').skip(1))
        line.split(RegExp(r'\s+')),
    ];
    try {
      return (
        used: (int.parse(rows.first[1]) - int.parse(rows.first[3])) * 1024,
        macOS: rows.fold(0, (sum, row) => sum + int.parse(row[2])) * 1024,
      );
    } on FormatException {
      return null;
    } on StateError {
      return null;
    } on RangeError {
      return null;
    }
  }
}
