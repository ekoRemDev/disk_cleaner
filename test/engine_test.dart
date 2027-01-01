import 'dart:io';

import 'package:disk_cleaner/engine.dart';
import 'package:disk_cleaner/targets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory home;
  late List<(String, List<String>)> calls;
  late int pgrepExit;
  late bool trashWorks;

  // Uses real folders, but never the real Trash, Docker or simulators.
  Future<CommandResult> fakeRun(
    String executable,
    List<String> arguments,
    Duration? timeout, {
    String? workingDirectory,
  }) async {
    calls.add((executable, arguments));
    if (executable == '/usr/bin/trash' && trashWorks) {
      for (final path in arguments) {
        final link = Link(path);
        FileSystemEntity.isLinkSync(path)
            ? link.deleteSync()
            : File(path).deleteSync(recursive: true);
      }
    }
    return (
      exitCode: executable == '/usr/bin/pgrep' ? pgrepExit : 0,
      out: '',
      err: '',
    );
  }

  Engine engine() =>
      Engine(home: home.path, run: fakeRun, docker: '/fake/docker');
  List<CleanupTarget> testTargets() =>
      buildTargets(home: home.path, uid: '0', userTemp: home.path);
  CleanupTarget target(String id) =>
      testTargets().singleWhere((target) => target.id == id);
  File derivedFile(String name) =>
      File('${home.path}/Library/Developer/Xcode/DerivedData/$name')
        ..createSync(recursive: true);
  bool ranTrash() => calls.any((call) => call.$1 == '/usr/bin/trash');

  setUp(() {
    home = Directory.systemTemp.createTempSync('disk_cleaner_test');
    calls = [];
    pgrepExit = 1;
    trashWorks = true;
  });
  tearDown(() => home.deleteSync(recursive: true));

  test(
    'cleaning empties the folder and keeps the folder and its neighbours',
    () async {
      final inside = derivedFile('App/build.o');
      final neighbour = File('${home.path}/Library/Developer/Xcode/keep.txt')
        ..createSync();
      expect((await engine().clean(target('derived-data'))).error, isNull);
      expect(inside.existsSync(), isFalse);
      expect(inside.parent.parent.existsSync(), isTrue);
      expect(neighbour.existsSync(), isTrue);
    },
  );

  test('refuses a folder that is a link to somewhere else', () async {
    final documents = Directory('${home.path}/Documents')..createSync();
    final precious = File('${documents.path}/thesis.txt')..createSync();
    Directory('${home.path}/Library/Developer/Xcode')
        .createSync(recursive: true);
    Link('${home.path}/Library/Developer/Xcode/DerivedData')
        .createSync(documents.path);
    expect(
      (await engine().clean(target('derived-data'))).error,
      contains('link'),
    );
    expect(precious.existsSync(), isTrue);
    expect(ranTrash(), isFalse);
  });

  test('does nothing while Xcode is running or cannot be checked', () async {
    derivedFile('a');
    for (final exit in [0, 2, -1]) {
      pgrepExit = exit;
      expect(
        (await engine().clean(target('derived-data'))).error,
        contains('Xcode'),
      );
    }
    expect(ranTrash(), isFalse);
  });

  group('chat apps', () {
    File file(String path) => File('${home.path}/Library/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(100000, 1));

    test('cleaning Viber never touches its chats or media', () async {
      const account = 'Application Support/ViberPC/100000000001';
      final caches = [
        file('$account/QmlWebCache/data8/0/a.d'),
        file('$account/QmlUrlCache/data8/0/b.d'),
        file('Caches/com.viber.osx/Cache.db'),
        file('Caches/Viber Media S.à r.l/ViberPC/qmlcache/c.qmlc'),
      ];
      final keep = [
        for (final name in [
          'viber.db', 'data.db', 'Downloads/photo.jpg', //
          'Thumbnails/t.jpg', 'Avatars/a', 'Backgrounds/b.jpg',
        ])
          file('$account/$name'),
        file('Application Support/ViberPC/config.db'),
        file('Application Support/ViberPC/data/emoji_tags.db'),
        file('Caches/com.other.app/x'),
      ];
      final viber = target('viber-cache');
      final size = await Engine(home: home.path).measure(viber) as Measured;
      expect(size.bytes, inInclusiveRange(400000, 480000));
      expect((await engine().clean(viber)).error, isNull);
      expect(caches.where((file) => file.existsSync()), isEmpty);
      expect(keep.where((file) => !file.existsSync()), isEmpty);
    });

    test('cleaning WhatsApp never touches its chats or media', () async {
      const data = 'Containers/net.whatsapp.WhatsApp/Data';
      const group = 'Group Containers/group.net.whatsapp.WhatsApp.shared';
      final cache = file('$data/Library/Caches/a');
      final keep = [
        file('$data/Documents/b'),
        file('$data/Library/Preferences/c.plist'),
        file('$group/ChatStorage.sqlite'),
        file('$group/Message/Media/photo.jpg'),
        file('$group/Library/Caches/d'),
      ];
      expect((await engine().clean(target('whatsapp-cache'))).error, isNull);
      expect(cache.existsSync(), isFalse);
      expect(keep.where((file) => !file.existsSync()), isEmpty);
    });

    test('nothing is cleaned while the app is open', () async {
      file('Caches/com.viber.osx/Cache.db');
      file('Containers/net.whatsapp.WhatsApp/Data/Library/Caches/a');
      pgrepExit = 0;
      for (final (id, app) in [
        ('viber-cache', 'Viber'),
        ('whatsapp-cache', 'WhatsApp'),
      ]) {
        expect((await engine().clean(target(id))).error, contains(app));
      }
      expect(calls.map((call) => call.$2), [
        ['-x', 'Viber'],
        ['-x', 'WhatsApp'],
      ]);
    });

    test('refuses a Viber cache that is a link', () async {
      final precious = file('Pictures/photo.jpg');
      Directory('${home.path}/Library/Application Support/ViberPC/1')
          .createSync(recursive: true);
      Link('${home.path}/Library/Application Support/ViberPC/1/QmlWebCache')
          .createSync(precious.parent.path);
      expect(
        (await engine().clean(target('viber-cache'))).error,
        contains('link'),
      );
      expect(precious.existsSync(), isTrue);
    });

    test('missing and blocked folders are not shown as a size', () async {
      for (final id in ['viber-cache', 'whatsapp-cache']) {
        expect(await engine().measure(target(id)), isA<NotPresent>());
      }
      file('Containers/net.whatsapp.WhatsApp/Data/Library/Caches/a');
      final result = await Engine(
        home: home.path,
        run: (executable, arguments, timeout, {workingDirectory}) async =>
            (exitCode: 1, out: '', err: 'du: x: Operation not permitted'),
      ).measure(target('whatsapp-cache'));
      expect((result as ScanFailed).reason, 'Needs Full Disk Access.');
    });
  });

  test(
    'reports items the trash tool left behind despite exit code 0',
    () async {
      derivedFile('a');
      derivedFile('b');
      trashWorks = false;
      expect(
        (await engine().clean(target('derived-data'))).error,
        startsWith('2 of 2'),
      );
    },
  );

  test('protected and report-only targets never run a command', () async {
    final blocked = testTargets().where((target) => !target.canClean);
    expect(
      blocked.map((target) => target.id),
      containsAll(['docker-volumes', 'xcode-archives', 'jetbrains-cache']),
    );
    for (final target in blocked) {
      expect((await engine().clean(target)).error, isNotNull);
    }
    expect(calls, isEmpty);
  });

  test(
    'the only fixed permanent deletions are simulators and Docker cache',
    () {
      final commands = [
        for (final target in testTargets())
          if (target.cleanup case DeleteWithTool(
            :final executable,
            :final arguments,
          ))
            [executable, ...arguments].join(' '),
      ];
      expect(commands, [
        '/usr/bin/xcrun simctl delete unavailable',
        'docker builder prune --force',
      ]);
    },
  );

  test('every partOf names a listed target', () {
    final ids = testTargets().map((target) => target.id).toSet();
    final parents = testTargets()
        .map((target) => target.partOf)
        .nonNulls
        .toSet();
    expect(ids, containsAll(parents));
    expect(ids.length, testTargets().length);
  });

  test('emptying the Trash reports refusals and leftovers', () async {
    Future<String?> emptyWith(int exitCode, String out, String err) async =>
        (await Engine(
          home: home.path,
          run: (_, _, _, {workingDirectory}) async =>
              (exitCode: exitCode, out: out, err: err),
        ).emptyTrash()).error;
    expect(await emptyWith(0, '0\n', ''), isNull);
    expect(await emptyWith(0, '2\n', ''), contains('2 items are still'));
    expect(await emptyWith(1, '', 'error (-1743)'), contains('Automation'));
    expect(await emptyWith(1, '', 'error (-128)'), contains('cancelled'));
  });

  test('reads Docker sizes', () {
    expect(parseDockerSize('8.888GB'), 8888000000);
    expect(parseDockerSize('372.7MB (95%)'), 372700000);
    expect(parseDockerSize('0B'), 0);
    expect(parseDockerSize('unknown'), isNull);
  });

  test('real du measures a real folder', () async {
    derivedFile('a').writeAsBytesSync(List.filled(1000000, 1));
    final result = await Engine(home: home.path)
        .measure(target('derived-data'));
    expect((result as Measured).bytes, inInclusiveRange(1000000, 1100000));
  });

  group('Flutter projects', () {
    Directory project(String name, {bool flutter = true}) {
      final folder = Directory('${home.path}/work/$name')
        ..createSync(recursive: true);
      File('${folder.path}/pubspec.yaml').writeAsStringSync(
        flutter
            ? 'name: x\ndependencies:\n  flutter:\n    sdk: flutter\n'
            : 'name: x\n',
      );
      File('${folder.path}/lib/main.dart').createSync(recursive: true);
      File('${folder.path}/build/app.apk')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(500000, 1));
      return folder;
    }

    // Real git, du and flutter clean, all inside the temporary folder.
    Engine realEngine() => Engine(home: home.path);
    CleanupTarget targetFor(Directory folder) =>
        flutterProjectTarget(folder.path, root: '${home.path}/work');

    test(
      'finds nested Flutter projects only, without following links',
      () async {
        final app = project('client/app');
        final example = project('client/app/example');
        project('dart_only', flutter: false);
        project('client/app/build/copied');
        Link('${home.path}/work/linked').createSync(app.path);
        expect(await realEngine().findFlutterProjects('${home.path}/work'), [
          app.path,
          example.path,
        ]);
      },
    );

    test('flutter clean removes build files and keeps source code', () async {
      final app = project('app');
      final target = targetFor(app);
      final before = await realEngine().measure(target) as Measured;
      expect(before.bytes, greaterThanOrEqualTo(500000));
      File('${app.path}/video.mov').writeAsBytesSync(List.filled(300000, 1));
      final whole = await realEngine().measureFolder(app.path) as Measured;
      expect(whole.bytes, greaterThanOrEqualTo(before.bytes + 300000));
      final pods = File('${app.path}/ios/Pods/keep')
        ..createSync(recursive: true);
      expect((await realEngine().clean(target)).error, isNull);
      expect(pods.existsSync(), isTrue);
      expect(Directory('${app.path}/build').existsSync(), isFalse);
      expect(File('${app.path}/lib/main.dart').existsSync(), isTrue);
      expect((await realEngine().measure(target) as Measured).bytes, 0);
      final left = await realEngine().measureFolder(app.path) as Measured;
      expect(left.bytes, inInclusiveRange(300000, whole.bytes - 500000));
    });

    test('keeps a build folder that is committed to Git', () async {
      final app = project('app');
      for (final arguments in [
        ['init', '-q'],
        ['add', '-f', 'build'],
      ]) {
        final result = Process.runSync('/usr/bin/git', [
          '-C',
          app.path,
          ...arguments,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }
      final target = targetFor(app);
      expect((await realEngine().measure(target) as Measured).bytes, 0);
      expect((await realEngine().clean(target)).error, contains('Git'));
      expect(File('${app.path}/build/app.apk').existsSync(), isTrue);
    });

    test('never deletes what a linked build folder points to', () async {
      final app = project('app');
      final precious = File('${home.path}/precious/file')
        ..createSync(recursive: true);
      Directory('${app.path}/build').deleteSync(recursive: true);
      Link('${app.path}/build').createSync(precious.parent.path);
      await realEngine().clean(targetFor(app));
      expect(precious.existsSync(), isTrue);
    });

    test('reports leftovers despite exit code 0, and tool errors', () async {
      final app = project('app');
      Future<String?> cleanWith(int exitCode, String err) async =>
          (await Engine(
            home: home.path,
            flutter: '/fake/flutter',
            run: (executable, arguments, timeout, {workingDirectory}) async {
              if (executable != '/fake/flutter') {
                return (exitCode: 0, out: '', err: '');
              }
              expect(arguments, ['clean']);
              expect(workingDirectory, app.path);
              return (exitCode: exitCode, out: '', err: err);
            },
          ).clean(targetFor(app))).error;
      expect(await cleanWith(0, ''), contains('could not remove build'));
      expect(await cleanWith(1, 'Bad pubspec'), 'Bad pubspec');
    });
  });
}
