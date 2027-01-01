import 'package:disk_cleaner/cleaner.dart';
import 'package:disk_cleaner/engine.dart';
import 'package:disk_cleaner/main.dart';
import 'package:disk_cleaner/size_chart.dart';
import 'package:disk_cleaner/storage.dart';
import 'package:disk_cleaner/targets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeEngine extends Engine {
  FakeEngine() : super(home: '/nowhere', docker: '/fake/docker');
  final cleaned = <String>[];
  final failing = <String>{};
  int trashItems = 3;
  Map<String, int> sizes = {};
  Map<String, ScanResult> folders = {};

  @override
  Future<({int? count, String? error})> trashCount() async =>
      (count: trashItems, error: null);

  @override
  Future<CleanResult> emptyTrash() async {
    trashItems = 0;
    return (error: null);
  }

  @override
  Future<List<String>> findFlutterProjects(String root) async => [
    '$root/blog',
    '$root/shop',
  ];

  @override
  Future<int?> freeBytes() async => 94000000000;

  @override
  Future<ScanResult> measure(CleanupTarget target) async => Measured(
    cleaned.contains(target.id) ? 0 : sizes[target.id] ?? 2000000000,
  );

  @override
  Future<ScanResult> measureFolder(String path) async {
    final id = 'flutter:$path';
    final build = cleaned.contains(id) ? 0 : sizes[id] ?? 2000000000;
    return folders[path] ?? Measured(build + 1000000000);
  }

  @override
  Future<CleanResult> clean(CleanupTarget target) async {
    if (failing.contains(target.id)) return (error: 'Bad pubspec');
    cleaned.add(target.id);
    return (error: null);
  }
}

class FakeStorage extends StorageScanner {
  @override
  Future<({int used, int macOS})?> disk() async =>
      (used: 100000000000, macOS: 20000000000);

  @override
  Future<Breakdown> measure(StorageCategory category) async => (
    items: [
      if (category.name == 'Documents')
        const StorageItem('/home/work', 30000000000, canOpen: true)
      else
        const StorageItem('/home/work/video.mov', 9000000000, canOpen: false),
    ],
    incomplete: false,
  );
}

Finder row(String id) => find.byKey(ValueKey(id));

void main() {
  testWidgets('nothing is cleaned until the user selects and confirms', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final engine = FakeEngine();
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: Cleaner(
          engine: engine,
          preferences: await SharedPreferences.getInstance(),
          fixedTargets: buildTargets(
            home: '/nowhere',
            uid: '0',
            userTemp: '/nowhere',
          ),
        ),
        pickFolder: (_) async => null,
        reveal: (_) {},
        openTrash: () {},
      ),
    );
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing selected'), findsOneWidget);

    Finder inChart(String name) =>
        find.descendant(of: find.byType(SizeChart), matching: find.text(name));
    expect(inChart('App caches'), findsOneWidget);
    expect(inChart('pip cache'), findsNothing);
    expect(inChart('Chrome code-sign clones'), findsNothing);
    expect(
      find.descendant(
        of: row('chrome-clones'),
        matching: find.textContaining('Mostly shared, frees little'),
      ),
      findsOneWidget,
    );

    await tester.tap(row('docker-volumes'));
    await tester.pump();
    expect(find.text('Nothing selected'), findsOneWidget);

    await tester.tap(row('docker-build-cache'));
    await tester.tap(row('derived-data'));
    await tester.pump();
    expect(find.text('2 selected, 4.0 GB'), findsOneWidget);

    await tester.tap(find.text('Clean…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('This cannot be undone'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(engine.cleaned, isEmpty);

    await tester.tap(find.text('Clean…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clean'));
    await tester.pumpAndSettle();
    expect(
      engine.cleaned,
      unorderedEquals(['derived-data', 'docker-build-cache']),
    );
    expect(find.textContaining('Moved 2.0 GB to the Trash'), findsOneWidget);
    expect(find.textContaining('Deleted 2.0 GB'), findsOneWidget);
  });

  testWidgets('remembers the projects folder and shows its savings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    Future<void> start(String? picked) async => tester.pumpWidget(
      DiskCleanerApp(
        key: UniqueKey(),
        cleaner: Cleaner(
          engine: FakeEngine(),
          fixedTargets: const [],
          preferences: await SharedPreferences.getInstance(),
        ),
        pickFolder: (_) async => picked,
        reveal: (_) {},
        openTrash: () {},
      ),
    );
    await start('/work');
    await tester.tap(find.text('Choose folder…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('You could save 4.0 GB'), findsOneWidget);
    expect(find.text('shop'), findsNothing);
    await tester.tap(find.byTooltip('Show projects'));
    await tester.pump();
    expect(find.text('shop'), findsOneWidget);
    await tester.tap(find.byTooltip('Hide projects'));
    await tester.pump();
    expect(find.text('shop'), findsNothing);

    await tester.tap(find.byTooltip('Show projects'));
    await tester.pump();
    final cleanShop = find.descendant(
      of: row('flutter:/work/shop'),
      matching: find.text('Clean…'),
    );
    await tester.ensureVisible(cleanShop);
    await tester.pump();
    await tester.tap(cleanShop);
    await tester.pumpAndSettle();
    expect(find.textContaining('• shop'), findsOneWidget);
    expect(find.textContaining('• blog'), findsNothing);
    await tester.tap(find.text('Clean'));
    await tester.pumpAndSettle();
    expect(find.text('shop'), findsOneWidget);
    expect(find.text('blog'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Hide projects'));
    await tester.pump();
    await tester.tap(find.byTooltip('Hide projects'));
    await tester.pump();

    await start(null);
    expect(find.text('/work'), findsOneWidget);
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 projects found'), findsOneWidget);
  });

  testWidgets('sorts projects by size or name', (tester) async {
    SharedPreferences.setMockInitialValues({'flutterProjectsFolder': '/work'});
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: Cleaner(
          engine: FakeEngine()..sizes = {'flutter:/work/shop': 5000000000},
          fixedTargets: const [],
          preferences: await SharedPreferences.getInstance(),
        ),
        pickFolder: (_) async => null,
        reveal: (_) {},
        openTrash: () {},
      ),
    );
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.text('Sort by'), findsNothing);
    await tester.tap(find.byTooltip('Show projects'));
    await tester.pump();
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('shop'), lessThan(top('blog')));
    await tester.tap(find.text('Name'));
    await tester.pumpAndSettle();
    expect(top('blog'), lessThan(top('shop')));
    await tester.tap(find.text('Cleanable size'));
    await tester.pumpAndSettle();
    expect(top('shop'), lessThan(top('blog')));
  });

  testWidgets('cleaned projects stay listed with their new size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'flutterProjectsFolder': '/work'});
    final engine = FakeEngine()..sizes = {'flutter:/work/shop': 5000000000};
    final cleaner = Cleaner(
      engine: engine,
      fixedTargets: const [],
      preferences: await SharedPreferences.getInstance(),
    );
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: cleaner,
        pickFolder: (_) async => null,
        reveal: (_) {},
        openTrash: () {},
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Finder inRow(String name, Finder matching) =>
        find.descendant(of: row('flutter:/work/$name'), matching: matching);
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    void expectCleaned(String name) {
      expect(inRow(name, find.text('Nothing to clean')), findsOneWidget);
      final button = tester.widget<TextButton>(
        inRow(name, find.byType(TextButton)),
      );
      expect(button.onPressed, isNull);
    }

    await tap(find.text('Scan'));
    await tap(find.byTooltip('Show projects'));
    expect(top('shop'), lessThan(top('blog')));
    expect(inRow('shop', find.text('5.0 GB to clean')), findsOneWidget);
    expect(inRow('shop', find.text('Whole folder 6.0 GB')), findsOneWidget);
    expect(cleaner.chartBars.single.bytes, 7000000000);

    await tap(inRow('shop', find.text('Clean…')));
    await tap(find.text('Clean'));
    expectCleaned('shop');
    expect(inRow('shop', find.text('Whole folder 1.0 GB')), findsOneWidget);
    expect(top('blog'), lessThan(top('shop')));
    expect(find.textContaining('You could save 2.0 GB'), findsOneWidget);
    expect(cleaner.chartBars.single.bytes, 2000000000);

    engine.failing.add('flutter:/work/blog');
    await tap(inRow('blog', find.text('Clean…')));
    await tap(find.text('Clean'));
    expect(inRow('blog', find.text('Bad pubspec')), findsOneWidget);
    expect(inRow('blog', find.text('2.0 GB to clean')), findsOneWidget);
    expect(inRow('blog', find.text('Whole folder 3.0 GB')), findsOneWidget);

    engine
      ..failing.clear()
      ..cleaned.clear();
    await tap(find.text('Scan'));
    for (final name in ['shop', 'blog']) {
      await tap(inRow(name, find.text('Clean…')));
      await tap(find.text('Clean'));
    }
    expectCleaned('shop');
    expectCleaned('blog');
    expect(cleaner.chartBars, isEmpty);

    await tap(find.text('Scan'));
    expectCleaned('shop');
    expectCleaned('blog');
  });

  testWidgets('shows the version and admits unreadable project folders', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'flutterProjectsFolder': '/work'});
    final engine = FakeEngine()
      ..folders = {
        '/work/blog': const Measured(4000000000, incomplete: true),
        '/work/shop': const ScanFailed('Permission denied'),
      };
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: Cleaner(
          engine: engine,
          fixedTargets: const [],
          preferences: await SharedPreferences.getInstance(),
        ),
        pickFolder: (_) async => null,
        reveal: (_) {},
        openTrash: () {},
        version: '9.8.7',
        buildNumber: '6',
      ),
    );
    expect(find.text('Version 9.8.7 (6)'), findsOneWidget);
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show projects'));
    await tester.pump();
    expect(find.text('Whole folder at least 4.0 GB'), findsOneWidget);
    expect(find.text('Whole folder could not be read'), findsOneWidget);
    expect(find.textContaining('You could save 4.0 GB'), findsOneWidget);
  });

  testWidgets('the bottom button never cleans Flutter projects', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'flutterProjectsFolder': '/work'});
    final engine = FakeEngine();
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: Cleaner(
          engine: engine,
          preferences: await SharedPreferences.getInstance(),
          fixedTargets: buildTargets(
            home: '/nowhere',
            uid: '0',
            userTemp: '/nowhere',
          ),
        ),
        pickFolder: (_) async => null,
        reveal: (_) {},
        openTrash: () {},
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    final shop = row('flutter:/work/shop');
    final bottomClean = find.descendant(
      of: find.byKey(const ValueKey('footer')),
      matching: find.byType(FilledButton),
    );
    await tap(find.text('Scan'));
    await tap(find.byTooltip('Show projects'));
    expect(
      find.descendant(of: shop, matching: find.byType(Checkbox)),
      findsNothing,
    );
    await tap(shop);
    expect(find.text('Nothing selected'), findsOneWidget);
    expect(tester.widget<FilledButton>(bottomClean).onPressed, isNull);

    await tap(row('derived-data'));
    expect(find.text('1 selected, 2.0 GB'), findsOneWidget);
    await tap(find.descendant(of: shop, matching: find.text('Clean…')));
    expect(find.textContaining('• shop'), findsOneWidget);
    expect(find.textContaining('• Xcode'), findsNothing);
    await tap(find.text('Clean'));
    expect(engine.cleaned, ['flutter:/work/shop']);
    expect(find.text('Open Trash'), findsNothing);
    expect(find.text('1 selected, 2.0 GB'), findsOneWidget);

    await tap(find.text('Select all safe'));
    await tap(bottomClean);
    expect(find.textContaining('Run flutter clean'), findsNothing);
    await tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    expect(engine.cleaned.length, greaterThan(1));
    expect(engine.cleaned.where((id) => id.startsWith('flutter:')), [
      'flutter:/work/shop',
    ]);
    expect(find.text('Open Trash'), findsOneWidget);
  });

  testWidgets('empties the Trash only after confirming', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final engine = FakeEngine();
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: Cleaner(
          engine: engine,
          fixedTargets: const [],
          preferences: await SharedPreferences.getInstance(),
        ),
        pickFolder: (_) async => null,
        reveal: (_) {},
        openTrash: () {},
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('Empty Trash…');
    expect(find.textContaining('(3 items)'), findsOneWidget);
    await tap('Cancel');
    expect(engine.trashItems, 3);
    await tap('Empty Trash…');
    await tap('Empty Trash');
    expect(engine.trashItems, 0);
    expect(find.text('The Trash is empty.'), findsOneWidget);
    await tap('Empty Trash…');
    expect(find.text('The Trash is already empty.'), findsOneWidget);
  });

  testWidgets('storage rows add up and open to their largest folders', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final revealed = <String>[];
    await tester.pumpWidget(
      DiskCleanerApp(
        cleaner: Cleaner(
          engine: FakeEngine(),
          fixedTargets: const [],
          preferences: await SharedPreferences.getInstance(),
          categories: const [StorageCategory(name: 'Documents', folders: [])],
          storageScanner: FakeStorage(),
        ),
        pickFolder: (_) async => null,
        reveal: revealed.add,
        openTrash: () {},
      ),
    );
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.text('30.0 GB'), findsOneWidget);
    expect(find.text('50.0 GB'), findsOneWidget);

    await tester.tap(find.text('Documents'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('work'));
    await tester.pumpAndSettle();
    expect(find.text('video.mov'), findsOneWidget);
    await tester.tap(find.byTooltip('Show in Finder').last);
    expect(revealed, ['/home/work/video.mov']);
  });
}
