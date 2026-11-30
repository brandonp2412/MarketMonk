import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:market_monk/investment_accounting.dart';
import 'package:market_monk/historical_valuations.dart';

Future<void> openInvestmentAccounting(BuildContext context) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const InvestmentAccountingPage(),
      ),
    );

class InvestmentAccountingPage extends StatefulWidget {
  const InvestmentAccountingPage({super.key});

  @override
  State<InvestmentAccountingPage> createState() =>
      _InvestmentAccountingPageState();
}

class _InvestmentAccountingPageState extends State<InvestmentAccountingPage> {
  InvestmentAccounting? _ledger;
  String? _error;
  bool _busy = false;
  bool _onlyUnresolved = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final ledger = await InvestmentAccounting.load();
      if (mounted) setState(() => _ledger = ledger);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['csv', 'json'],
      );
      if (files.isEmpty) return;
      final contents = utf8.decode(await files.first.readAsBytes());
      if (contents.trimLeft().startsWith('{')) {
        final book = await HistoricalValuationBook.import(contents);
        if (mounted) {
          setState(() {});
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Imported ${book.accountCount} account histories and ${book.transactionCount} exchange transactions',
              ),
            ),
          );
        }
        return;
      }
      final incoming = InvestmentAccounting.parseCsv(contents);
      final before = _ledger ?? await InvestmentAccounting.load();
      final after = before.merged(incoming);
      await after.save();
      if (mounted) {
        setState(() => _ledger = after);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Imported ${after.entries.length - before.entries.length} accounting records',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _money(String currency, int cents) =>
      '$currency ${NumberFormat('#,##0.00').format(cents / 100)}';

  String _kind(AccountingKind kind) => switch (kind) {
        AccountingKind.contribution => 'External contribution',
        AccountingKind.withdrawal => 'External withdrawal',
        AccountingKind.transfer => 'Internal transfer',
        AccountingKind.mixedFunding => 'Mixed funding — review',
        AccountingKind.income => 'Income',
        AccountingKind.fee => 'Fee',
        AccountingKind.unclassified => 'Unclassified — review',
      };

  Widget _totals(String label, Map<String, int> amounts) => ListTile(
        title: Text(label),
        subtitle: Text(
          amounts.isEmpty
              ? 'None recorded'
              : amounts.entries.map((e) => _money(e.key, e.value)).join(' · '),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final ledger = _ledger;
    final book = HistoricalValuationBook.loaded;
    final lifetime =
        book == null ? null : historicalPerformance(book.combined, 'NZD', 1);
    final unresolved = ledger?.unresolved ?? [];
    final entries = _onlyUnresolved ? unresolved : ledger?.entries ?? [];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Accounting'),
        actions: [
          IconButton(
            tooltip: 'Import accounting history',
            onPressed: _busy || ledger == null ? null : _import,
            icon: const Icon(Icons.upload_file),
          ),
        ],
      ),
      body: ledger == null && _error == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (book != null) ...[
                  Text(
                    'Historical portfolio',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          title: const Text('Recorded external capital'),
                          trailing: Text(
                            _money(
                              'NZD',
                              (book.combined
                                          .where((p) => p.flowNzd > 0)
                                          .fold<double>(
                                            0,
                                            (sum, p) => sum + p.flowNzd,
                                          ) *
                                      100)
                                  .round(),
                            ),
                          ),
                        ),
                        ListTile(
                          title: const Text('Recorded withdrawals'),
                          trailing: Text(
                            _money(
                              'NZD',
                              (-book.combined
                                          .where((p) => p.flowNzd < 0)
                                          .fold<double>(
                                            0,
                                            (sum, p) => sum + p.flowNzd,
                                          ) *
                                      100)
                                  .round(),
                            ),
                          ),
                        ),
                        if (lifetime != null)
                          ListTile(
                            title: const Text('Lifetime gain'),
                            subtitle:
                                Text('${lifetime.percent.toStringAsFixed(2)}%'),
                            trailing: Text(
                              _money('NZD', (lifetime.gain * 100).round()),
                            ),
                          ),
                        ListTile(
                          title: const Text('Historical account values'),
                          trailing: Text('${book.accountCount} accounts'),
                        ),
                        ListTile(
                          title: const Text('Binance transactions'),
                          subtitle: Text(
                            '${book.transactionCount} original exchange records',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) =>
                                  _ExchangeTransactionsPage(book: book),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (ledger != null) ...[
                  Text(
                    'Investment cash flows',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    book == null
                        ? '${ledger.entries.length} records · ${unresolved.length} require classification'
                        : '${ledger.entries.length} original cash-flow records',
                  ),
                  Card(
                    child: Column(
                      children: [
                        _totals(
                          'Confirmed external contributions',
                          ledger.totals(
                            (e) => e.kind == AccountingKind.contribution,
                          ),
                        ),
                        _totals(
                          'Confirmed external withdrawals',
                          ledger.totals(
                            (e) => e.kind == AccountingKind.withdrawal,
                          ),
                        ),
                        _totals(
                          'Income',
                          ledger.totals((e) => e.kind == AccountingKind.income),
                        ),
                        _totals(
                          'Fees',
                          ledger.totals((e) => e.kind == AccountingKind.fee),
                        ),
                        if (book == null)
                          const ListTile(
                            leading: Icon(Icons.info_outline),
                            title: Text('Lifetime return'),
                            subtitle: Text(
                              'Not calculated from partial accounting records. Current holdings and historical cash flows are kept separate.',
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (book == null && ledger.transferBalances.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Transfer reconciliation',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final group in ledger.transferBalances.entries)
                      ListTile(
                        title: Text(group.key),
                        subtitle: Text(
                          group.value.values.every((v) => v == 0)
                              ? 'Matched'
                              : 'Unallocated net: ${group.value.entries.map((e) => _money(e.key, e.value)).join(' · ')}',
                        ),
                        leading: Icon(
                          group.value.values.every((v) => v == 0)
                              ? Icons.check_circle_outline
                              : Icons.pending_outlined,
                        ),
                      ),
                  ],
                  const Divider(),
                  SwitchListTile(
                    title: const Text('Unclassified and mixed funding only'),
                    value: _onlyUnresolved,
                    onChanged: (v) => setState(() => _onlyUnresolved = v),
                  ),
                  if (entries.isEmpty)
                    const ListTile(title: Text('No accounting records')),
                  for (final entry in entries.reversed)
                    ExpansionTile(
                      title: Text(
                        '${entry.account} · ${_money(entry.currency, entry.minorAmount)}',
                      ),
                      subtitle: Text('${entry.date} · ${_kind(entry.kind)}'),
                      children: [
                        ListTile(
                          title: Text(entry.source),
                          subtitle: Text(entry.note),
                        ),
                        if (entry.transferGroup.isNotEmpty)
                          ListTile(
                            title: Text('Transfer: ${entry.transferGroup}'),
                          ),
                      ],
                    ),
                ],
              ],
            ),
    );
  }
}

class _ExchangeTransactionsPage extends StatelessWidget {
  final HistoricalValuationBook book;
  const _ExchangeTransactionsPage({required this.book});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Binance transactions')),
        body: ListView.builder(
          itemCount: book.exchangeTransactions.length,
          itemBuilder: (context, index) {
            final row = book.exchangeTransactions[
                book.exchangeTransactions.length - 1 - index];
            return ListTile(
              title: Text('${row[2]} · ${row[3]}'),
              subtitle: Text('${row[0]} · ${row[1]}'),
              trailing: Text(row[4]),
            );
          },
        ),
      );
}
