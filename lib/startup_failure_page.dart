import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// Shown instead of the app when the database cannot be opened or upgraded,
/// so the user can keep a copy of their data before anything else happens.
/// Ported from Flex's and FitBook's failed migrations page.
class StartupFailurePage extends StatefulWidget {
  const StartupFailurePage({
    super.key,
    required this.error,
    required this.onRetry,
    this.saveRecoveryCopy = saveDatabaseRecoveryCopy,
  });

  final Object error;
  final Future<void> Function() onRetry;
  final Future<bool> Function() saveRecoveryCopy;

  @override
  State<StartupFailurePage> createState() => _StartupFailurePageState();
}

class _StartupFailurePageState extends State<StartupFailurePage> {
  bool _busy = false;
  String? _message;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save(BuildContext context) => _run(() async {
        final l10n = context.l10n;
        try {
          final saved = await widget.saveRecoveryCopy();
          if (saved && mounted) {
            setState(() => _message = l10n.text('Database copy saved'));
          }
        } catch (_) {
          if (mounted)
            setState(() => _message = l10n.text('Backup export failed'));
        }
      });

  Future<void> _report() async {
    final info = await PackageInfo.fromPlatform();
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    await launchUrl(
      Uri.https('github.com', '/brandonp2412/MarketMonk/issues/new', {
        'title': 'Cannot open the database',
        'body': '${widget.error}\n\n${info.version} on $platform',
      }),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.teal,
        brightness: Brightness.dark,
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(
            leading: const Icon(Icons.error_outline),
            title: const Text('Market Monk'),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      context.l10n.text("Market Monk couldn't open your data"),
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      context.l10n.text(
                        'Your data is still on this device. Try again, or save a copy of the database before you reinstall the app or clear its storage.',
                      ),
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: _busy ? null : () => _run(widget.onRetry),
                          icon: const Icon(Icons.refresh),
                          label: Text(context.l10n.text('Try again')),
                        ),
                        if (!kIsWeb)
                          OutlinedButton.icon(
                            onPressed: _busy ? null : () => _save(context),
                            icon: const Icon(Icons.download),
                            label:
                                Text(context.l10n.text('Save database copy')),
                          ),
                        TextButton.icon(
                          onPressed: _report,
                          icon: const Icon(Icons.bug_report_outlined),
                          label: Text(context.l10n.text('Report on GitHub')),
                        ),
                      ],
                    ),
                    if (_message != null) ...[
                      const SizedBox(height: 16),
                      Text(_message!, textAlign: TextAlign.center),
                    ],
                    const SizedBox(height: 24),
                    Text(
                      context.l10n.text('Error message'),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    SelectableText(widget.error.toString()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Saves the raw database files, write-ahead log included, in one zip.
/// The database may be mid-upgrade or unreadable, so nothing is opened.
Future<bool> saveDatabaseRecoveryCopy() async {
  final directory = await getApplicationSupportDirectory();
  final archive = Archive();
  for (final entry in directory.listSync()) {
    if (entry is! File) continue;
    final name = p.basename(entry.path);
    if (!name.contains('.sqlite')) continue;
    final bytes = await entry.readAsBytes();
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }
  if (archive.isEmpty) throw StateError('No database files found');
  final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
  final result = await FilePicker.saveFile(
    fileName: 'market-monk-recovery.zip',
    bytes: bytes,
  );
  if (result == null) return false;
  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
    await File(result.toFilePath()).writeAsBytes(bytes);
  }
  return true;
}
