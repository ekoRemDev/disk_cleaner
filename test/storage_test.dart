import 'dart:io';

import 'package:disk_cleaner/storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Documents counts visible home folders and leaves out Photos', () async {
    final home = Directory.systemTemp.createTempSync('disk_cleaner_storage');
    addTearDown(() => home.deleteSync(recursive: true));
    void file(String path, int size) => File('${home.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(size, 1));
    file('work/big.bin', 3000000);
    file('Pictures/me.jpg', 1000000);
    file('Pictures/Photos Library.photoslibrary/db', 5000000);
    file('Library/cache', 5000000);
    file('.hidden/cache', 5000000);

    final documents = buildCategories(home.path)
        .singleWhere((category) => category.name == 'Documents');
    final result = await const StorageScanner().measure(documents);
    expect(result.items.map((item) => item.name), ['work', 'Pictures']);
    expect(bytesIn(result), inInclusiveRange(4000000, 4200000));
    expect(result.incomplete, isFalse);
  });

  test('reads the real disk', () async {
    final disk = (await const StorageScanner().disk())!;
    expect(disk.macOS, greaterThan(1000000000));
    expect(disk.used, greaterThan(disk.macOS));
  });
}
