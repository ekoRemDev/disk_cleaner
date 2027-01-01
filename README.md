# Disk Cleaner

A macOS app that shows what fills your disk and cleans developer leftovers.

## Run it

    flutter run -d macos

To build the app, run `flutter build macos --release`. The result is
`build/macos/Build/Products/Release/Disk Cleaner.app`.

## Add a cleanup item

Add a `CleanupTarget` to `buildTargets` in `lib/targets.dart`. The scan, the
screen and the confirmation pick it up.

## Safety rules

- Folders go to the Trash. Unavailable simulators, the Docker build cache and
  Flutter build files are deleted permanently.
- Flutter projects are cleaned with `flutter clean`, one at a time. It does not
  remove `Pods` or `android/.gradle`.
- Empty Trash asks Finder to delete everything in the Trash, not only what this
  app put there. macOS asks once for permission to control Finder.
- Protected items are never cleaned.
- Folders that are links are skipped. So are Flutter projects whose build files
  are committed to Git.
