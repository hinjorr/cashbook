import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../logic/money.dart';
import '../logic/period.dart';
import '../widgets/common.dart';

class AccountsScreen extends StatelessWidget {
  const AccountsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Accounts')),
      floatingActionButton: FloatingActionButton(
        heroTag: null,
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const EditAccountScreen())),
        child: const Icon(Icons.add),
      ),
      body: Reloading<(Map<int, int>, Map<int, double>)>(
        load: () async => (await s.db.balances(), await s.db.goldTola()),
        builder: (context, data) {
          final (bal, tola) = data;
          // Gold accounts count at their current value.
          int worth(Account a) => s.worth(a, bal, tola);
          final active = s.activeAccounts;
          var assets = 0, liabilities = 0;
          for (final a in active) {
            final b = worth(a);
            if (b >= 0) {
              assets += b;
            } else {
              liabilities += b;
            }
          }
          final groups = <String, List<Account>>{};
          for (final a in active) {
            groups.putIfAbsent(a.group, () => []).add(a);
          }
          final order = [...accountGroups, ...groups.keys.where((g) => !accountGroups.contains(g))];

          Widget head(String l, int v, Color? c) => Expanded(
                child: Column(children: [
                  Text(l, style: Theme.of(context).textTheme.bodySmall),
                  FittedBox(child: Text(s.money(v), style: TextStyle(color: c, fontWeight: FontWeight.w600))),
                ]),
              );

          return ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  head('Assets', assets, incomeColor),
                  head('Liabilities', liabilities, expenseColor),
                  head('Total', assets + liabilities, null),
                ]),
              ),
              for (final g in order)
                if (groups[g] != null) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Row(children: [
                      Text(g, style: Theme.of(context).textTheme.titleSmall),
                      const Spacer(),
                      Text(s.money(groups[g]!.fold(0, (a, acc) => a + worth(acc))),
                          style: Theme.of(context).textTheme.bodySmall),
                    ]),
                  ),
                  for (final a in groups[g]!)
                    ListTile(
                      leading: Icon(
                        a.isGold
                            ? Icons.diamond_outlined
                            : a.isInvestment
                                ? Icons.trending_up
                                : Icons.account_balance_wallet_outlined,
                        color: a.isGold ? goldColor : (a.isInvestment ? investColor : null),
                      ),
                      title: Text(a.name + (a.hidden ? ' (hidden)' : '')),
                      subtitle: a.isGold ? Text('${formatTola(tola[a.id] ?? 0)} tola') : null,
                      trailing: Text(
                        s.money(worth(a)),
                        style: TextStyle(color: worth(a) < 0 ? expenseColor : incomeColor),
                      ),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountDetailScreen(account: a))),
                    ),
                ],
            ],
          );
        },
      ),
    );
  }
}

class AccountDetailScreen extends StatefulWidget {
  const AccountDetailScreen({super.key, required this.account});

  final Account account;

  @override
  State<AccountDetailScreen> createState() => _AccountDetailScreenState();
}

class _AccountDetailScreenState extends State<AccountDetailScreen> {
  Period _chosen = Period.of(PeriodKind.monthly, DateTime.now());

  /// Worked out again on each build, so closing a month updates it.
  Period get _period => _chosen.refreshed();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final acc = s.accountById[widget.account.id] ?? widget.account;
    return Scaffold(
      appBar: AppBar(
        title: Text.rich(accountSpan(s, acc.id, size: 22)),
        actions: [
          if (acc.deleted)
            TextButton(
              onPressed: () async {
                await s.db.restoreAccount(acc.id!);
                await s.changed();
              },
              child: const Text('Restore'),
            )
          else
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditAccountScreen(account: acc))),
            ),
        ],
      ),
      body: Column(
        children: [
          PeriodBar(
            period: _period,
            kinds: const [PeriodKind.monthly, PeriodKind.yearly, PeriodKind.all],
            onChanged: (p) => setState(() => _chosen = p),
          ),
          Expanded(
            child: Reloading<List<Txn>>(
              deps: [_period, acc.id],
              load: () => s.db.txnsForAccount(acc.id!, _period.start, _period.end),
              builder: (context, list) {
                var inflow = 0, outflow = 0;
                for (final t in list) {
                  final incoming = t.type == TxnType.income || (t.type == TxnType.transfer && t.toAccountId == acc.id);
                  if (incoming) {
                    inflow += t.amount;
                  } else {
                    outflow += t.amount;
                  }
                }
                return ListView(
                  children: [
                    // Scrolls with the list, so a long card never overflows.
                    if (acc.isGold) _GoldCard(account: acc),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(children: [
                        Expanded(child: ListTile(title: const Text('In'), subtitle: Text(s.money(inflow), style: const TextStyle(color: incomeColor)))),
                        Expanded(child: ListTile(title: const Text('Out'), subtitle: Text(s.money(outflow), style: const TextStyle(color: expenseColor)))),
                        Expanded(child: ListTile(title: const Text('Net'), subtitle: Text(s.money(inflow - outflow)))),
                      ]),
                    ),
                    const Divider(height: 1),
                    if (list.isEmpty) const EmptyHint('No transactions in this period.'),
                    for (final t in list) TxnTile(txn: t, showDate: true, forAccountId: acc.id),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Gold held, today's rate, current value and profit or loss, with buttons
/// to set your own rate or fetch the world price.
class _GoldCard extends StatefulWidget {
  const _GoldCard({required this.account});

  final Account account;

  @override
  State<_GoldCard> createState() => _GoldCardState();
}

class _GoldCardState extends State<_GoldCard> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh(force: false);
  }

  Future<void> _refresh({required bool force}) async {
    final s = context.read<AppState>();
    setState(() => _busy = true);
    try {
      await s.refreshGold(force: force);
      // Asking for the world price switches away from your own rate.
      if (force && (s.goldRate?.mine ?? false)) await s.setMyGoldRate(null);
    } catch (e) {
      if (mounted && force) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't fetch the gold price. Check your internet and try again.")),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Adds or edits gold already owned. Without a known price, its value at
  /// today's rate is used as the cost.
  Future<void> _editOwned(GoldHolding? existing) async {
    final s = context.read<AppState>();
    final tolaCtl = TextEditingController(text: existing == null ? '' : formatTola(existing.tola));
    final noteCtl = TextEditingController(text: existing?.note ?? '');
    final costCtl = TextEditingController(
      text: existing == null || existing.estimated ? '' : moneyToInput(existing.cost),
    );
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add gold I already own' : 'Gold I already own'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: tolaCtl,
              autofocus: existing == null,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Gold', suffixText: 'tola', helperText: '1 tola = 11.66 g'),
            ),
            TextField(controller: noteCtl, decoration: const InputDecoration(labelText: 'Note (optional)', hintText: 'e.g. ring, wedding set')),
            TextField(
              controller: costCtl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'What you paid (optional)',
                prefixText: '${s.currency} ',
                helperText: "Don't know? Leave it empty: today's value is used, so profit counts from today.",
                helperMaxLines: 3,
              ),
            ),
          ]),
        ),
        actions: [
          if (existing != null) TextButton(onPressed: () => Navigator.pop(ctx, 'delete'), child: const Text('Delete')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
        ],
      ),
    );
    if (!mounted || action == null) return;
    void say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    if (action == 'delete') {
      await s.db.deleteGoldHolding(existing!.id!);
      await s.changed();
      return;
    }
    final tola = double.tryParse(tolaCtl.text.trim()) ?? 0;
    if (tola <= 0) return say('Enter how much gold, in tola.');
    var cost = parseMoney(costCtl.text);
    var estimated = false;
    if (cost == null) {
      // Keep an earlier estimate if the amount of gold didn't change.
      if (existing != null && existing.estimated && existing.tola == tola) {
        cost = existing.cost;
      } else {
        if (s.goldRate == null) {
          try {
            await s.refreshGold(force: true);
          } catch (_) {}
        }
        final rate = s.goldRate;
        if (rate == null) return say("Couldn't get today's gold rate. Enter what you paid, or set your rate first.");
        cost = (tola * rate.perTola / 100).round() * 100;
      }
      estimated = true;
    }
    await s.db.saveGoldHolding(GoldHolding(
      id: existing?.id,
      accountId: widget.account.id!,
      date: existing?.date ?? DateTime.now(),
      tola: tola,
      cost: cost,
      estimated: estimated,
      note: noteCtl.text.trim(),
    ));
    await s.changed();
  }

  Future<void> _setMyRate() async {
    final s = context.read<AppState>();
    final current = s.goldRate;
    final c = TextEditingController(text: current == null ? '' : moneyToInput(current.perTola));
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your gold rate'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            prefixText: '${s.currency} ',
            suffixText: 'per tola',
            helperText: 'E.g. today\'s local (sarafa) rate for 24k.',
          ),
        ),
        actions: [
          if (current?.mine ?? false)
            TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Use world price')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    await s.setMyGoldRate(v.trim().isEmpty ? null : parseMoney(v));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final rate = s.goldRate;
    return Reloading<(Map<int, int>, Map<int, double>, List<GoldHolding>)>(
      load: () async => (await s.db.balances(), await s.db.goldTola(), await s.db.goldHoldings(widget.account.id!)),
      builder: (context, data) {
        final (bal, tola, owned) = data;
        final held = tola[widget.account.id] ?? 0;
        // Money moved in (net of sales) plus the cost of gold already owned.
        final paid = (bal[widget.account.id] ?? 0) + owned.fold<int>(0, (a, h) => a + h.cost);
        final anyEstimated = owned.any((h) => h.estimated);
        final value = rate == null ? null : s.worth(widget.account, bal, tola);
        final gain = value == null ? null : value - paid;
        final when = rate == null ? '' : DateFormat('d MMM, h:mm a').format(rate.at);

        Widget figure(String label, String text, {Color? color, bool big = false}) => Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: theme.textTheme.bodySmall),
                Text(text,
                    style: (big ? theme.textTheme.titleLarge : theme.textTheme.titleMedium)
                        ?.copyWith(color: color, fontWeight: FontWeight.w700)),
              ]),
            );

        return Card(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  figure('Gold held', '${formatTola(held)} tola', big: true),
                  figure('Worth now', value == null ? '—' : s.money(value), big: true, color: goldColor),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  figure('You paid', s.money(paid)),
                  figure(
                    gain == null || gain >= 0 ? 'Profit' : 'Loss',
                    gain == null ? '—' : s.money(gain.abs()),
                    color: gain == null ? null : (gain >= 0 ? investColor : expenseColor),
                  ),
                ]),
                const SizedBox(height: 12),
                Text(
                  rate == null
                      ? 'No gold rate yet. Fetch the world price or set your own.'
                      : '${s.money(rate.perTola)} per tola (24k) · '
                          '${rate.mine ? 'your rate, set $when' : 'world price, $when'}',
                  style: theme.textTheme.bodySmall,
                ),
                Row(children: [
                  TextButton.icon(
                    onPressed: _setMyRate,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Set my rate'),
                  ),
                  TextButton.icon(
                    onPressed: _busy ? null : () => _refresh(force: true),
                    icon: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh, size: 18),
                    label: const Text('World price'),
                  ),
                ]),
                if (anyEstimated)
                  Text(
                    'For gold you already owned without a known price, "You paid" uses its value on the day you added it.',
                    style: theme.textTheme.bodySmall,
                  ),
                const Divider(height: 24),
                Row(children: [
                  Expanded(child: Text('Gold you already owned', style: theme.textTheme.titleSmall)),
                  TextButton.icon(
                    onPressed: () => _editOwned(null),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add'),
                  ),
                ]),
                if (owned.isEmpty)
                  Text('Add gold you had before you started tracking it, e.g. jewellery.', style: theme.textTheme.bodySmall),
                for (final h in owned)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: const Icon(Icons.diamond_outlined, color: goldColor),
                    title: Text('${formatTola(h.tola)} tola${h.note.isEmpty ? '' : ' · ${h.note}'}'),
                    subtitle: Text('Added ${DateFormat('d MMM yyyy').format(h.date)} · '
                        '${h.estimated ? 'valued then at' : 'paid'} ${s.money(h.cost)}'),
                    onTap: () => _editOwned(h),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class EditAccountScreen extends StatefulWidget {
  const EditAccountScreen({super.key, this.account});

  final Account? account;

  @override
  State<EditAccountScreen> createState() => _EditAccountScreenState();
}

class _EditAccountScreenState extends State<EditAccountScreen> {
  late final _name = TextEditingController(text: widget.account?.name);
  late final _initial = TextEditingController(
    text: widget.account == null ? '' : moneyToInput(widget.account!.initialBalance),
  );
  late String _group = widget.account?.group ?? 'Bank Accounts';
  late bool _hidden = widget.account?.hidden ?? false;
  late bool _gold = widget.account?.holdsGold ?? false;

  @override
  void dispose() {
    _name.dispose();
    _initial.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a name.')));
      return;
    }
    final s = context.read<AppState>();
    final base = widget.account ?? Account(name: name, sort: s.accounts.length);
    await s.db.saveAccount(base.copyWith(
      name: name,
      group: _group,
      initialBalance: parseMoney(_initial.text) ?? 0,
      hidden: _hidden,
      holdsGold: _group == investmentGroup && _gold,
    ));
    await s.changed();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final s = context.read<AppState>();
    final account = widget.account!;
    final month = Period.of(PeriodKind.monthly, DateTime.now());
    final counts = await s.db.accountTxnCounts(account.id!, month.start);
    if (!mounted) return;
    String n(int c) => c == 1 ? '1 transaction' : '$c transactions';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${account.name}?'),
        content: Text(
          '${counts.removed == 0 ? 'Nothing' : n(counts.removed)} from this month (${month.label}) will be deleted.\n\n'
          '${counts.kept == 0 ? 'There are no earlier transactions.' : '${n(counts.kept)} from earlier months will be kept'
              ' and show the account with a bin icon.'}\n\n'
          'The account leaves your account list and totals. You can restore it from More › Deleted items.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await s.db.deleteAccount(account.id!, from: month.start);
    await s.changed();
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final groups = [...accountGroups, if (!accountGroups.contains(_group)) _group];
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.account == null ? 'New account' : 'Edit account'),
        actions: [
          if (widget.account != null) IconButton(icon: const Icon(Icons.delete_outline), onPressed: _delete),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _group,
            decoration: const InputDecoration(
              labelText: 'Group',
              helperText: 'Transfers into Investments accounts count as invested in Stats.',
              helperMaxLines: 2,
            ),
            items: [for (final g in groups) DropdownMenuItem(value: g, child: Text(g))],
            onChanged: (v) => setState(() => _group = v!),
          ),
          if (_group == investmentGroup) ...[
            const SizedBox(height: 16),
            Text('This investment holds', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 6),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Money'), icon: Icon(Icons.trending_up)),
                ButtonSegment(value: true, label: Text('Gold (tola)'), icon: Icon(Icons.diamond_outlined)),
              ],
              selected: {_gold},
              onSelectionChanged: (v) => setState(() => _gold = v.first),
            ),
            if (_gold)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Counted in tola and valued at today\'s gold rate. Enter the tola on each transfer in or out.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _initial,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: const InputDecoration(labelText: 'Opening balance'),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Hide in pickers'),
            value: _hidden,
            onChanged: (v) => setState(() => _hidden = v),
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
    );
  }
}
