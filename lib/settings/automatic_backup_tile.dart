import 'dart:async';

import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/automatic_backup.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:market_monk/utils.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Turns daily automatic backups on or off and shows where they go.
class AutomaticBackupTile extends StatefulWidget {
  const AutomaticBackupTile({super.key, this.contentPadding});

  final EdgeInsetsGeometry? contentPadding;

  @override
  State<AutomaticBackupTile> createState() => _AutomaticBackupTileState();
}

class _AutomaticBackupTileState extends State<AutomaticBackupTile> {
  SqliteSettings? _settings;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final settings = await SqliteSettings.getInstance();
    if (mounted) setState(() => _settings = settings);
  }

  Future<void> _toggle(bool enable) async {
    final settings = _settings;
    if (settings == null) return;
    if (!enable) {
      await settings.setBool(AutomaticBackup.enabledKey, false);
      if (mounted) setState(() {});
      return;
    }
    final l10n = context.l10n;
    final accounts = context.read<AccountManager>();
    final folder = await automaticBackup.pickFolder();
    if (folder == null) return;
    await settings.setString(AutomaticBackup.folderKey, folder);
    await settings.setBool(AutomaticBackup.enabledKey, true);
    await settings.remove(AutomaticBackup.lastRunKey);
    if (mounted) setState(() {});
    final saved = await automaticBackup.runIfDue(settings, accounts);
    if (!mounted) return;
    setState(() {});
    toast(
      context,
      l10n.text(saved ? 'Backup saved' : 'Automatic backup failed'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final folder = settings?.getString(AutomaticBackup.folderKey);
    final enabled =
        settings?.getBool(AutomaticBackup.enabledKey) == true && folder != null;
    return SwitchListTile(
      contentPadding: widget.contentPadding,
      secondary: const Icon(Icons.backup_outlined),
      title: Text(context.l10n.text('Automatic backups')),
      subtitle: Text(
        enabled
            ? context.l10n.text('Saved each day to {folder}', {
                'folder': folderLabel(folder),
              })
            : context.l10n.text('Save a backup each day you use Market Monk'),
      ),
      value: enabled,
      onChanged: settings == null ? null : _toggle,
    );
  }
}

/// Shows a readable folder name for an Android tree URI or a desktop path.
String folderLabel(String folder) {
  if (!folder.startsWith('content://')) return folder;
  final document = Uri.decodeComponent(folder.split('/').last);
  final colon = document.indexOf(':');
  return colon == -1 ? document : document.substring(colon + 1);
}
