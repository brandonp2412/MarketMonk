part of '../settings_page.dart';

abstract final class SettingsDataTransfer {
  static Future<void> showImportPicker(BuildContext context) async {
    Widget choices(BuildContext routeContext) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.storage_rounded),
              title: Text(routeContext.l10n.text('Import database')),
              onTap: () => Navigator.pop(routeContext, true),
            ),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: Text(routeContext.l10n.text('Import CSV')),
              onTap: () => Navigator.pop(routeContext, false),
            ),
          ],
        );

    final database = isDesktopLayout(context)
        ? await showDialog<bool>(
            context: context,
            builder: (routeContext) => AlertDialog(
              title: Text(routeContext.l10n.text('Import')),
              content: SizedBox(width: 320, child: choices(routeContext)),
            ),
          )
        : await showModalBottomSheet<bool>(
            context: context,
            showDragHandle: true,
            builder: (routeContext) => SafeArea(
              child: choices(routeContext),
            ),
          );
    if (database == null || !context.mounted) return;
    if (database) {
      await importDatabase(context);
    } else {
      await importCsv(context);
    }
  }

  static Future<void> importCsv(BuildContext context) async {
    BrokerCsvParser? selectedParser;
    BrokerCsvParser currentSelection = supportedBrokers.first;

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(context.l10n.text('Select broker')),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButton<BrokerCsvParser>(
                  value: currentSelection,
                  isExpanded: true,
                  items: supportedBrokers
                      .map(
                        (parser) => DropdownMenuItem(
                          value: parser,
                          child: Text(parser.name),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) setState(() => currentSelection = value);
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  context.l10n.text('How to get this CSV from {broker}:', {
                    'broker': currentSelection.name,
                  }),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                ...(_SettingsPageState
                            ._brokerCsvInstructions[currentSelection.name] ??
                        [])
                    .asMap()
                    .entries
                    .map(
                      (entry) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '${entry.key + 1}. ${context.l10n.text(entry.value)}',
                        ),
                      ),
                    ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.text('Cancel')),
            ),
            TextButton(
              onPressed: () {
                selectedParser = currentSelection;
                Navigator.pop(context);
              },
              child: Text(context.l10n.text('Continue')),
            ),
          ],
        ),
      ),
    );

    if (selectedParser == null || !context.mounted) return;

    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['csv'],
    );
    if (result.isEmpty || !context.mounted) return;

    ParseResult parsed;
    final contents = <String>[];
    try {
      for (final pickedFile in result) {
        contents.add(utf8.decode(await pickedFile.readAsBytes()));
      }
      parsed = parseBrokerCsvBatch(selectedParser!, contents);
    } catch (error) {
      if (!context.mounted) return;
      toast(
        context,
        context.l10n.text('Failed to parse CSV: {error}', {'error': error}),
      );
      return;
    }

    if (parsed.trades.isEmpty) {
      if (!context.mounted) return;
      BrokerCsvParser? detectedBroker;
      for (final content in contents) {
        detectedBroker = detectBrokerCsv(content, exclude: selectedParser);
        if (detectedBroker != null) break;
      }
      if (detectedBroker != null) {
        toast(
          context,
          'These files look like ${detectedBroker.name} CSVs. Select ${detectedBroker.name} and try again.',
        );
      } else {
        toast(
          context,
          context.l10n.text('No trades found in the selected files'),
        );
      }
      return;
    }

    bool confirmed = false;
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          context.l10n.text('Import {count} trades', {
            'count': parsed.trades.length,
          }),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              ...parsed.trades.take(10).map(
                    (trade) => ListTile(
                      dense: true,
                      title: Text(
                        '${trade.symbol} — ${trade.tradeType.toUpperCase()}',
                      ),
                      subtitle: Text(
                        trade.tradeDate.toIso8601String().substring(0, 10),
                      ),
                      trailing: Text(
                        '${trade.quantity.abs().toStringAsFixed(2)} @ ${trade.price.toStringAsFixed(2)} ${trade.rawCurrency ?? 'unit unknown'}',
                      ),
                    ),
                  ),
              if (parsed.trades.length > 10)
                ListTile(
                  dense: true,
                  title: Text(
                    '... and ${parsed.trades.length - 10} more trades',
                    style: const TextStyle(fontStyle: FontStyle.italic),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.text('Cancel')),
          ),
          TextButton(
            onPressed: () {
              confirmed = true;
              Navigator.pop(context);
            },
            child: Text(context.l10n.text('Import')),
          ),
        ],
      ),
    );

    if (!confirmed || !context.mounted) return;

    final accounts = context.read<AccountManager>();
    final profileId = await profileDataRepository.profileIdForName(
      accounts.activeAccount,
    );
    final tradesCount = await importTrades(parsed.trades, profileId: profileId);
    if (!context.mounted) return;
    final settings = context.read<SettingsState>();
    settings.notifyTradesImported();
    final allTrades = await profileDataRepository.readTrades(profileId);
    if (!context.mounted) return;
    final symbols = allTrades.map((trade) => trade.symbol).toSet();
    for (final symbol in symbols) {
      clearSyncCache(symbol);
    }
    await settings.syncTickers(symbols, syncCandles);
    if (!context.mounted) return;
    toast(
      context,
      context.l10n.text('Imported {count} trades', {'count': tradesCount}),
    );
  }

  static Future<void> importDatabase(BuildContext context) async {
    final accounts = context.read<AccountManager>();
    final settingsState = context.read<SettingsState>();
    if (kIsWeb) {
      final navigator = Navigator.of(context, rootNavigator: true);
      final messenger = ScaffoldMessenger.of(context);
      final progressLabel = context.l10n.text('Importing database…');
      final successLabel = context.l10n.text('Full backup restored');
      final failureLabel = context.l10n.text('Backup import failed');
      DialogRoute<void>? progress;
      try {
        final picked = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['json', 'zip', 'sqlite'],
        );
        if (picked.isEmpty || !context.mounted) return;
        progress = DialogRoute<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => PopScope(
            canPop: false,
            child: AlertDialog(
              content: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  const SizedBox(width: 16),
                  Flexible(child: Text(progressLabel)),
                ],
              ),
            ),
          ),
        );
        unawaited(navigator.push(progress));
        await WidgetsBinding.instance.endOfFrame;
        final prefs = await SqliteSettings.getInstance();
        await prefs.flush();
        final bytes = await picked.single.readAsBytes();
        if (isNativeBackup(bytes)) {
          await importNativeBackup(profileDataDatabase, bytes);
        } else {
          await importWebDatabaseBackup(profileDataDatabase, bytes);
        }
        await prefs.reload();
        await accounts.init();
        await settingsState.reloadAfterBackupImport();
        clearAllSyncCache();
      } catch (error, stackTrace) {
        talker.handle(error, stackTrace, 'Browser backup import failed');
        if (messenger.mounted) {
          messenger.showSnackBar(SnackBar(content: Text(failureLabel)));
        }
        return;
      } finally {
        if (progress != null && progress.isActive && navigator.mounted) {
          navigator.removeRoute(progress);
        }
      }
      if (!navigator.mounted) return;
      unawaited(
        navigator.pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const MyHomePage()),
          (_) => false,
        ),
      );
      if (messenger.mounted) {
        messenger.clearSnackBars();
        messenger.showSnackBar(SnackBar(content: Text(successLabel)));
      }
      return;
    }
    final List<PlatformFile> result;
    try {
      result = await FilePicker.pickFiles(
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid ? null : const ['zip', 'sqlite'],
      );
    } catch (error, stackTrace) {
      talker.handle(error, stackTrace, 'Backup file selection failed');
      if (context.mounted) {
        toast(context, context.l10n.text('Backup import failed'));
      }
      return;
    }
    if (!context.mounted || result.isEmpty) return;

    final selectedPath = result.single.path;
    if (selectedPath == null) {
      toast(context, context.l10n.text('Could not access the selected backup'));
      return;
    }

    final sourceFile = File(selectedPath);
    final isArchive = p.extension(selectedPath).toLowerCase() == '.zip';
    var isFullBackup = isArchive;
    try {
      if (isArchive) {
        await accounts.importBackup(sourceFile);
      } else {
        await validateMarketMonkSqliteFile(sourceFile);
        isFullBackup = await accounts.importSqliteDatabase(sourceFile);
      }
    } catch (error, stackTrace) {
      talker.handle(error, stackTrace, 'Backup import failed');
      if (context.mounted) {
        toast(context, context.l10n.text('Backup import failed'));
      }
      return;
    }

    if (!context.mounted) return;
    await settingsState.reloadAfterBackupImport();
    if (!context.mounted) return;
    toast(
      context,
      context.l10n.text(
        isFullBackup
            ? 'Full backup restored'
            : 'Database imported into the active profile',
      ),
    );
    unawaited(
      Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
        adaptivePageRoute(context, builder: (_) => const MyHomePage()),
        (_) => false,
      ),
    );
  }

  static Future<void> exportBackup(BuildContext context) async {
    final accounts = context.read<AccountManager>();
    if (kIsWeb) {
      try {
        final settings = await SqliteSettings.getInstance();
        await settings.flush();
        final bytes = await exportSqliteBackup(profileDataDatabase);
        await FilePicker.saveFile(
          fileName: sqliteBackupFileName,
          bytes: bytes,
          mimeType: 'application/x-sqlite3',
        );
      } catch (error, stackTrace) {
        talker.handle(error, stackTrace, 'Browser backup export failed');
        if (context.mounted) {
          toast(context, context.l10n.text('Backup export failed'));
        }
      }
      return;
    }
    Directory? workingDirectory;
    try {
      final tempDirectory = await getTemporaryDirectory();
      workingDirectory = await tempDirectory.createTemp('market-monk-backup-');
      final snapshot = await accounts.exportSqliteDatabase(workingDirectory);
      final result = await FilePicker.saveFile(
        fileName: sqliteBackupFileName,
        bytes: await snapshot.readAsBytes(),
        mimeType: 'application/x-sqlite3',
      );
      if (result == null) return;
      if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
        await snapshot.copy(result.toFilePath());
      }
    } catch (error, stackTrace) {
      talker.handle(error, stackTrace, 'Backup export failed');
      if (context.mounted) {
        toast(context, context.l10n.text('Backup export failed'));
      }
    } finally {
      if (workingDirectory != null) {
        await workingDirectory.delete(recursive: true);
      }
    }
  }
}
