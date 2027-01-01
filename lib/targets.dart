/// The list of things the app knows about. To add one, add an entry to
/// [buildTargets]; the scan, the screen and the confirmation pick it up.
library;

enum Safety { safe, review, protected }

/// How a target's size is found.
sealed class Measure {
  const Measure();
}

class FolderSize extends Measure {
  const FolderSize(this.path);
  final String path;
}

/// Folders that are measured and emptied together. A `*` stands for one folder
/// of any name, for apps that keep a cache per account.
class FolderGroupSize extends Measure {
  const FolderGroupSize(this.patterns);
  final List<String> patterns;
}

class UnavailableSimulatorsSize extends Measure {
  const UnavailableSimulatorsSize();
}

/// The large folders that `flutter clean` deletes in one project.
class FlutterBuildSize extends Measure {
  const FlutterBuildSize(this.project);
  final String project;
}

/// Runtimes are mounted disk images, so `du` on their folder is misleading.
class SimulatorRuntimesSize extends Measure {
  const SimulatorRuntimesSize();
}

/// Reads one column of `docker system df` for the row named [type].
class DockerSize extends Measure {
  const DockerSize(this.type, {required this.column});
  final String type;
  final String column;
}

/// What cleaning a target does.
sealed class Cleanup {
  const Cleanup();
}

/// Moves everything inside the measured folders to the Trash, keeping them.
class TrashContents extends Cleanup {
  const TrashContents();
}

/// Runs `flutter clean` in the measured project. This cannot be undone.
class FlutterClean extends Cleanup {
  const FlutterClean();
}

/// Lets the owning tool delete its own data. This cannot be undone.
class DeleteWithTool extends Cleanup {
  const DeleteWithTool(this.executable, this.arguments);
  final String executable;
  final List<String> arguments;
}

/// The app only shows the size. [advice] says what the user can do instead.
class ReportOnly extends Cleanup {
  const ReportOnly(this.advice);
  final String advice;
}

class CleanupTarget {
  const CleanupTarget({
    required this.id,
    required this.name,
    required this.effect,
    required this.safety,
    required this.measure,
    required this.cleanup,
    this.mustBeClosed,
    this.partOf,
    this.sharesSpace = false,
  }) : assert(safety != Safety.protected || cleanup is ReportOnly),
       assert(
         cleanup is! TrashContents ||
             measure is FolderSize ||
             measure is FolderGroupSize,
       ),
       assert(cleanup is! FlutterClean || measure is FlutterBuildSize);

  final String id;
  final String name;

  /// What the user notices after cleaning, or what the data is.
  final String effect;
  final Safety safety;
  final Measure measure;
  final Cleanup cleanup;

  /// Name of a process that must not be running while this is cleaned.
  final String? mustBeClosed;

  /// Id of the larger target that already includes this one. The chart leaves
  /// these out so the same bytes are not drawn twice.
  final String? partOf;

  /// Whether the files are APFS clones. `du` counts their shared space once per
  /// copy, so the measured size is far too large and the chart leaves it out.
  final bool sharesSpace;

  bool get usesTrash => cleanup is TrashContents;

  bool get canClean => cleanup is! ReportOnly;
}

/// [userTemp] is the per-user folder in /var/folders that holds T, C and X.
List<CleanupTarget> buildTargets({
  required String home,
  required String uid,
  required String userTemp,
}) => [
  CleanupTarget(
    id: 'derived-data',
    name: 'Xcode DerivedData',
    effect: 'Build files. Your next Xcode build is slower.',
    safety: Safety.safe,
    measure: FolderSize('$home/Library/Developer/Xcode/DerivedData'),
    cleanup: const TrashContents(),
    mustBeClosed: 'Xcode',
  ),
  CleanupTarget(
    id: 'device-support',
    name: 'Xcode iOS DeviceSupport',
    effect: 'Debug files. Copied again when you connect an iPhone.',
    safety: Safety.safe,
    measure: FolderSize('$home/Library/Developer/Xcode/iOS DeviceSupport'),
    cleanup: const TrashContents(),
    mustBeClosed: 'Xcode',
  ),
  CleanupTarget(
    id: 'swiftpm-cache',
    partOf: 'app-caches',
    name: 'Swift package cache',
    effect: 'Downloaded again when a project needs it.',
    safety: Safety.safe,
    measure: FolderSize('$home/Library/Caches/org.swift.swiftpm'),
    cleanup: const TrashContents(),
    mustBeClosed: 'Xcode',
  ),
  CleanupTarget(
    id: 'cocoapods-cache',
    partOf: 'app-caches',
    name: 'CocoaPods cache',
    effect: 'Downloaded again on the next pod install.',
    safety: Safety.safe,
    measure: FolderSize('$home/Library/Caches/CocoaPods'),
    cleanup: const TrashContents(),
  ),
  CleanupTarget(
    id: 'homebrew-cache',
    partOf: 'app-caches',
    name: 'Homebrew downloads',
    effect: 'Installers only. Installed packages stay.',
    safety: Safety.safe,
    measure: FolderSize('$home/Library/Caches/Homebrew'),
    cleanup: const TrashContents(),
  ),
  CleanupTarget(
    id: 'pip-cache',
    partOf: 'app-caches',
    name: 'pip cache',
    effect: 'Downloaded again when needed.',
    safety: Safety.safe,
    measure: FolderSize('$home/Library/Caches/pip'),
    cleanup: const TrashContents(),
  ),
  CleanupTarget(
    id: 'npm-cache',
    name: 'npm cache',
    effect: 'Downloaded again when needed.',
    safety: Safety.safe,
    measure: FolderSize('$home/.npm/_cacache'),
    cleanup: const TrashContents(),
  ),
  // The same account folder holds chats, Downloads and Thumbnails. Never add
  // those: Viber may not be able to download old media again.
  CleanupTarget(
    id: 'viber-cache',
    name: 'Viber cache',
    effect: 'Web content, downloaded again when needed. Chats and media stay.',
    safety: Safety.safe,
    measure: FolderGroupSize([
      '$home/Library/Application Support/ViberPC/*/QmlWebCache',
      '$home/Library/Application Support/ViberPC/*/QmlUrlCache',
      '$home/Library/Caches/com.viber.osx',
      '$home/Library/Caches/Viber Media S.à r.l',
    ]),
    cleanup: const TrashContents(),
    mustBeClosed: 'Viber',
  ),
  // Chats and media are in WhatsApp's group container. Never add that.
  CleanupTarget(
    id: 'whatsapp-cache',
    name: 'WhatsApp cache',
    effect: 'Temporary app files, created again when needed.',
    safety: Safety.review,
    measure: FolderSize(
      '$home/Library/Containers/net.whatsapp.WhatsApp/Data/Library/Caches',
    ),
    cleanup: const TrashContents(),
    mustBeClosed: 'WhatsApp',
  ),
  const CleanupTarget(
    id: 'unavailable-simulators',
    partOf: 'simulator-devices',
    name: 'Unavailable simulators',
    effect: 'Their iOS version is not installed. App data in them is lost.',
    safety: Safety.review,
    measure: UnavailableSimulatorsSize(),
    cleanup: DeleteWithTool('/usr/bin/xcrun', [
      'simctl',
      'delete',
      'unavailable',
    ]),
  ),
  CleanupTarget(
    id: 'gradle-cache',
    name: 'Gradle caches',
    effect: 'Close Android Studio first. Your next builds are much slower.',
    safety: Safety.review,
    measure: FolderSize('$home/.gradle/caches'),
    cleanup: const TrashContents(),
    mustBeClosed: 'GradleDaemon',
  ),
  const CleanupTarget(
    id: 'docker-build-cache',
    partOf: 'docker',
    name: 'Docker build cache',
    effect: 'Your next image builds are slower. Images and volumes stay.',
    safety: Safety.review,
    measure: DockerSize('Build Cache', column: 'Reclaimable'),
    cleanup: DeleteWithTool('docker', ['builder', 'prune', '--force']),
  ),
  CleanupTarget(
    id: 'simulator-devices',
    name: 'iOS simulators',
    effect: 'All simulators and the app data inside them.',
    safety: Safety.review,
    measure: FolderSize('$home/Library/Developer/CoreSimulator/Devices'),
    cleanup: const ReportOnly('Remove ones you do not use in Xcode.'),
  ),
  CleanupTarget(
    id: 'android-emulators',
    name: 'Android emulators',
    effect: 'Emulators and the app data inside them.',
    safety: Safety.review,
    measure: FolderSize('$home/.android/avd'),
    cleanup: const ReportOnly('Remove in Android Studio, Device Manager.'),
  ),
  CleanupTarget(
    id: 'claude-temp',
    name: 'Claude temp files',
    effect: 'Scratch files from Claude sessions. Open sessions still use them.',
    safety: Safety.review,
    measure: FolderSize('/private/tmp/claude-$uid'),
    cleanup: const ReportOnly('Restart your Mac to clear these.'),
  ),
  CleanupTarget(
    id: 'chrome-clones',
    name: 'Chrome code-sign clones',
    effect: 'Copies of Chrome. Mostly shared, frees little.',
    safety: Safety.review,
    sharesSpace: true,
    measure: FolderSize('$userTemp/X/com.google.Chrome.code_sign_clone'),
    cleanup: const ReportOnly('Restart your Mac to clear these.'),
  ),
  const CleanupTarget(
    id: 'simulator-runtimes',
    name: 'Simulator runtimes',
    effect: 'The iOS versions your simulators run on.',
    safety: Safety.review,
    measure: SimulatorRuntimesSize(),
    cleanup: ReportOnly('Remove old ones in Xcode, Settings, Components.'),
  ),
  CleanupTarget(
    id: 'docker',
    name: 'Docker',
    effect: 'Everything Docker stores: images, volumes and build cache.',
    safety: Safety.review,
    measure: FolderSize('$home/Library/Containers/com.docker.docker'),
    cleanup: const ReportOnly('Remove unused images in Docker Desktop.'),
  ),
  CleanupTarget(
    id: 'app-caches',
    name: 'App caches',
    effect: 'Caches of all your apps, including the ones listed here.',
    safety: Safety.review,
    measure: FolderSize('$home/Library/Caches'),
    cleanup: const ReportOnly('Clean the listed caches one by one.'),
  ),
  CleanupTarget(
    id: 'android-sdk',
    name: 'Android SDK',
    effect: 'Needed for Android builds.',
    safety: Safety.review,
    measure: FolderSize('$home/Library/Android/sdk'),
    cleanup: const ReportOnly('Remove old versions in the SDK Manager.'),
  ),
  CleanupTarget(
    id: 'jetbrains-cache',
    partOf: 'app-caches',
    name: 'JetBrains caches',
    effect: 'Includes Local History, which can hold unsaved work.',
    safety: Safety.protected,
    measure: FolderSize('$home/Library/Caches/JetBrains'),
    cleanup: const ReportOnly('Use Invalidate Caches inside the IDE.'),
  ),
  CleanupTarget(
    id: 'xcode-archives',
    name: 'Xcode Archives',
    effect: 'Your release builds and their crash symbols.',
    safety: Safety.protected,
    measure: FolderSize('$home/Library/Developer/Xcode/Archives'),
    cleanup: const ReportOnly('Manage in Xcode, Window, Organizer.'),
  ),
  const CleanupTarget(
    id: 'docker-volumes',
    partOf: 'docker',
    name: 'Docker volumes',
    effect: 'Your local databases and uploaded files.',
    safety: Safety.protected,
    measure: DockerSize('Local Volumes', column: 'Size'),
    cleanup: ReportOnly('Manage in Docker Desktop, Volumes.'),
  ),
];

CleanupTarget flutterProjectTarget(String project, {required String root}) =>
    CleanupTarget(
      id: 'flutter:$project',
      name: project == root
          ? project.split('/').last
          : project.substring(root.length + 1),
      effect: 'Build output, including built apps. Runs flutter clean.',
      safety: Safety.review,
      measure: FlutterBuildSize(project),
      cleanup: const FlutterClean(),
    );
