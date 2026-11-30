import 'dart:io';

import 'package:drift/drift.dart' show TableInfo;

import 'package:market_monk/native_sqlite_file.dart';
import 'package:market_monk/database.dart';

/// Creates a consistent snapshot of the unified database.
Future<File> snapshotUnifiedDatabase(
  Database database,
  File destination,
) async {
  if (await destination.exists()) await destination.delete();
  await database.customStatement('VACUUM INTO ?', [destination.path]);
  return destination;
}

/// Restores all unified tables within a single transaction while keeping the
/// live Drift executor open. A failed restore cannot partially replace data.
Future<void> restoreUnifiedDatabase(
  Database destination,
  File sourceFile, {
  List<String>? expectedProfiles,
  String? expectedActiveProfile,
}) async {
  final source = Database.connect(openNativeSqliteFile(sourceFile));
  try {
    final quickCheck = await source.customSelect('PRAGMA quick_check').get();
    if (quickCheck.length != 1 ||
        quickCheck.single.read<String>('quick_check') != 'ok') {
      throw const FormatException('Backup SQLite integrity check failed');
    }
    await source.validateSchema();
    final profiles = await source.readProfiles();
    if ((expectedProfiles != null &&
            (profiles.length != expectedProfiles.length ||
                profiles.asMap().entries.any(
                      (entry) =>
                          entry.value.name != expectedProfiles[entry.key],
                    ))) ||
        (expectedActiveProfile != null &&
            await source.readActiveProfile() != expectedActiveProfile)) {
      throw const FormatException(
        'Backup manifest does not match SQLite profiles',
      );
    }

    await destination.customStatement(
      'ATTACH DATABASE ? AS restore_source',
      [sourceFile.path],
    );
    try {
      await destination.transaction(() async {
        final tables = <TableInfo>[
          destination.profiles,
          destination.appState,
          destination.appSettings,
          destination.trades,
          destination.ibkrSettings,
          destination.ibkrCacheEntries,
          destination.candles,
          destination.symbolMetadata,
          destination.quoteCurrencyChanges,
          destination.manualCashHoldings,
          destination.manualCashAdjustments,
        ];
        for (final table in tables.reversed) {
          await destination
              .customStatement('DELETE FROM main."${table.actualTableName}"');
        }
        for (final table in tables) {
          final name = '"${table.actualTableName}"';
          final columns =
              table.$columns.map((column) => '"${column.$name}"').join(', ');
          await destination.customStatement(
            'INSERT INTO main.$name ($columns) SELECT $columns FROM restore_source.$name',
          );
        }
        await destination.writeSetting(
          Database.legacyMigrationCompleteKey,
          true,
        );
        await destination.writeSetting('sqliteMigrationCompleteV1', true);
        await destination.writeSetting(
          'legacyAppStateMigrationCompleteV1',
          true,
        );
        destination.markTablesUpdated(tables);
      });
    } finally {
      await destination.customStatement('DETACH DATABASE restore_source');
    }
  } finally {
    await source.close();
  }
}
