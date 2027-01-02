import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Daily automatic backups, ported from FitBook. A copy of the database goes
/// to a folder the user picked, at most once a day while Market Monk is used.
/// Market Monk's data only changes while it runs, so a backup on open and on
/// resume covers every change without a background job.
class AutomaticBackup {
  AutomaticBackup({
    MethodChannel channel = const MethodChannel('market_monk/backup'),
    DateTime Function()? now,
  })  : _channel = channel,
        _now = now ?? DateTime.now;

  static const enabledKey = 'automaticBackups';
  static const folderKey = 'automaticBackupFolder';
  static const lastRunKey = 'automaticBackupLastRun';
  static const keepDays = 7;

  final MethodChannel _channel;
  final DateTime Function() _now;
  bool _running = false;

  static bool get supported =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isLinux ||
          Platform.isWindows ||
          Platform.isMacOS);

  /// Asks for a folder. Returns its Android tree URI or desktop path.
  Future<String?> pickFolder() async {
    if (Platform.isAndroid) return _channel.invokeMethod<String>('pick');
    final folder = await FilePicker.pickDirectory();
    return folder?.toFilePath();
  }

  /// Backs up when enabled and the last backup is from an earlier day.
  /// Returns true when a backup was written.
  Future<bool> runIfDue(
    SqliteSettings settings,
    AccountManager accounts,
  ) async {
    if (_running || !supported) return false;
    if (settings.getBool(enabledKey) != true) return false;
    final folder = settings.getString(folderKey);
    if (folder == null) return false;
    final today = _day(_now());
    if (settings.getString(lastRunKey) == today) return false;
    _running = true;
    Directory? working;
    try {
      final temp = await getTemporaryDirectory();
      working = await temp.createTemp('market-monk-auto-backup-');
      final snapshot = await accounts.exportSqliteDatabase(working);
      final name = 'market-monk-$today.sqlite';
      if (Platform.isAndroid) {
        final status = await _channel.invokeMethod<String>('save', {
          'uri': folder,
          'path': snapshot.path,
          'name': name,
          'keep': keepDays,
        });
        if (status == 'no_access') {
          await settings.setBool(enabledKey, false);
          return false;
        }
        if (status != 'done') return false;
      } else {
        await snapshot.copy(p.join(folder, name));
        await pruneFolder(Directory(folder));
      }
      await settings.setString(lastRunKey, today);
      talker.info('Automatic backup saved');
      return true;
    } catch (error, stack) {
      talker.handle(error, stack, 'Automatic backup failed');
      return false;
    } finally {
      _running = false;
      await working?.delete(recursive: true);
    }
  }

  /// Keeps the newest [keepDays] automatic backups in a desktop folder.
  static Future<void> pruneFolder(Directory folder) async {
    final backups = folder
        .listSync()
        .whereType<File>()
        .where((file) => _backupName.hasMatch(p.basename(file.path)))
        .toList()
      ..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    for (final file in backups.skip(keepDays)) {
      await file.delete();
    }
  }

  static final _backupName = RegExp(r'^market-monk-\d{4}-\d{2}-\d{2}\.sqlite$');

  static String _day(DateTime time) =>
      '${time.year.toString().padLeft(4, '0')}-'
      '${time.month.toString().padLeft(2, '0')}-'
      '${time.day.toString().padLeft(2, '0')}';
}

final automaticBackup = AutomaticBackup();
