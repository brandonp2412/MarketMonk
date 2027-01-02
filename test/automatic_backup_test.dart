import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/automatic_backup.dart';
import 'package:market_monk/settings/automatic_backup_tile.dart';
import 'package:path/path.dart' as p;

void main() {
  test('pruning keeps the newest seven daily backups and other files',
      () async {
    final folder = await Directory.systemTemp.createTemp('mm-backups-');
    addTearDown(() => folder.delete(recursive: true));
    for (var day = 1; day <= 10; day++) {
      final name =
          'market-monk-2027-01-${day.toString().padLeft(2, '0')}.sqlite';
      await File(p.join(folder.path, name)).writeAsString('x');
    }
    await File(p.join(folder.path, 'market-monk.sqlite'))
        .writeAsString('manual');

    await AutomaticBackup.pruneFolder(folder);

    final names = folder.listSync().map((e) => p.basename(e.path)).toSet();
    expect(names, contains('market-monk.sqlite'));
    expect(names, isNot(contains('market-monk-2027-01-03.sqlite')));
    expect(names, contains('market-monk-2027-01-04.sqlite'));
    expect(names, contains('market-monk-2027-01-10.sqlite'));
    expect(names, hasLength(8));
  });

  test('folder labels read Android tree URIs and desktop paths', () {
    expect(
      folderLabel(
        'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FBackups',
      ),
      'Documents/Backups',
    );
    expect(folderLabel('/home/me/Backups'), '/home/me/Backups');
  });
}
