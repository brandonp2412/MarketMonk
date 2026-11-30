import 'package:flutter/material.dart';
import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/manual_cash.dart';
import 'package:market_monk/settings_state.dart';
import 'package:provider/provider.dart';

Future<void> showManualCashDialog(
  BuildContext context,
  String profileId, [
  CashHolding? holding,
]) async {
  final settings = context.read<SettingsState>();
  final brokerManaged = context.read<AccountManager>().ibkrConfigFor().enabled;
  final saved = await showDialog<bool>(
    barrierDismissible: false,
    context: context,
    builder: (_) => _ManualCashDialog(
      profileId,
      settings.displayCurrency,
      holding,
      brokerManaged,
    ),
  );
  if (saved == true && context.mounted) settings.notifyTradesImported();
}

class _ManualCashDialog extends StatefulWidget {
  final String profileId;
  final String defaultCurrency;
  final CashHolding? holding;
  final bool brokerManaged;

  const _ManualCashDialog(
    this.profileId,
    this.defaultCurrency,
    this.holding,
    this.brokerManaged,
  );

  @override
  State<_ManualCashDialog> createState() => _ManualCashDialogState();
}

enum _CashChange { deposit, withdrawal, interest }

class _ManualCashDialogState extends State<_ManualCashDialog> {
  late final _label =
      TextEditingController(text: widget.holding?.details.label);
  late final _rate = TextEditingController(
    text: widget.holding?.details.interestRate?.toString(),
  );
  final _amount = TextEditingController();
  late String _currency = widget.holding?.currency ?? widget.defaultCurrency;
  DateTime _date = DateTime.now();
  _CashChange _change = _CashChange.deposit;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _label.dispose();
    _rate.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final amount = _amount.text.trim().isEmpty && widget.holding != null
        ? 0.0
        : double.tryParse(_amount.text.trim());
    final rateText = _rate.text.trim();
    final rate = double.tryParse(rateText);
    if (amount == null ||
        !amount.isFinite ||
        amount < 0 ||
        (widget.holding == null && amount == 0) ||
        (rateText.isNotEmpty && (rate == null || !rate.isFinite || rate < 0))) {
      setState(
        () => _error =
            context.l10n.text('Enter a valid amount and interest rate.'),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await cashRepository.save(
        profileId: widget.profileId,
        holdingId: widget.holding?.details.id,
        currency: _currency,
        label: _label.text,
        interestRate: rate,
        date: _date,
        amount: _change == _CashChange.withdrawal ? -amount : amount,
        isInterest: _change == _CashChange.interest && amount != 0,
      );
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = context.l10n.text(error.message));
    } catch (_) {
      if (mounted)
        setState(
          () => _error = context.l10n.text('Could not save cash holding.'),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final holding = widget.holding;
    final l10n = context.l10n;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(
          l10n.text(
            holding != null
                ? 'Manage cash'
                : widget.brokerManaged
                    ? 'Add external cash'
                    : 'Add cash',
          ),
        ),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (holding != null)
                  Text(
                    formatManualCash(holding, DateTime.now()),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                if (holding == null)
                  DropdownButtonFormField<String>(
                    initialValue: _currency,
                    isExpanded: true,
                    decoration:
                        InputDecoration(labelText: l10n.text('Currency')),
                    items: [
                      for (final code in supportedCurrencies)
                        DropdownMenuItem(value: code, child: Text(code)),
                    ],
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _currency = value!),
                  ),
                TextField(
                  controller: _label,
                  maxLength: 120,
                  decoration: InputDecoration(
                    labelText: l10n.text('Label (optional)'),
                    counterText: '',
                  ),
                ),
                TextField(
                  controller: _rate,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: l10n.text('Annual rate (optional)'),
                    suffixText: '%',
                  ),
                ),
                const SizedBox(height: 12),
                if (holding != null)
                  DropdownButtonFormField<_CashChange>(
                    initialValue: _change,
                    decoration:
                        InputDecoration(labelText: l10n.text('Adjustment')),
                    items: [
                      for (final (type, label) in [
                        (_CashChange.deposit, 'Deposit'),
                        (_CashChange.withdrawal, 'Withdrawal'),
                        (_CashChange.interest, 'Interest'),
                      ])
                        DropdownMenuItem(
                          value: type,
                          child: Text(l10n.text(label)),
                        ),
                    ],
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _change = value!),
                  ),
                TextField(
                  controller: _amount,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: l10n
                        .text(holding == null ? 'Opening balance' : 'Amount'),
                    suffixText: _currency,
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.calendar_today_outlined),
                  title: Text(
                    MaterialLocalizations.of(context).formatMediumDate(_date),
                  ),
                  onTap: _saving
                      ? null
                      : () async {
                          final selected = await showDatePicker(
                            context: context,
                            initialDate: _date,
                            firstDate: DateTime(1900),
                            lastDate: DateTime.now(),
                          );
                          if (selected != null && mounted)
                            setState(() => _date = selected);
                        },
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (holding != null)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(l10n.text('History')),
                    children: [
                      for (final entry in holding.adjustments.reversed)
                        ListTile(
                          dense: true,
                          title: Text(
                            l10n.text(
                              entry.isInterest
                                  ? 'Interest'
                                  : entry.amount < 0
                                      ? 'Withdrawal'
                                      : 'Deposit',
                            ),
                          ),
                          subtitle: Text(
                            MaterialLocalizations.of(context)
                                .formatMediumDate(cashDate(entry.day)),
                          ),
                          trailing: Text(
                            '${holding.currency} ${entry.amount.toStringAsFixed(2)}',
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(l10n.text('Cancel')),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(l10n.text('Save')),
          ),
        ],
      ),
    );
  }
}
