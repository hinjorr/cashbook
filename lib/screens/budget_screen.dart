import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../logic/money.dart';
import '../logic/period.dart';
import '../logic/stats.dart';
import '../widgets/common.dart';

class _BudgetData {
  final Map<int, int> budgets;
  final List<Txn> txns;

  const _BudgetData(this.budgets, this.txns);
}

/// Monthly budget per expense category, with spending progress.
class BudgetScreen extends StatefulWidget {
  const BudgetScreen({super.key});

  @override
  State<BudgetScreen> createState() => _BudgetScreenState();
}

class _BudgetScreenState extends State<BudgetScreen> {
  Period _chosen = Period.of(PeriodKind.monthly, DateTime.now());

  /// Worked out again on each build, so closing a month updates it.
  Period get _period => _chosen.refreshed();

  Future<void> _edit(Category c, int? current) async {
    final s = context.read<AppState>();
    final ctl = TextEditingController(text: current == null ? '' : moneyToInput(current));
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Monthly budget: ${c.name}'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(prefixText: '${s.currency} ', helperText: 'Leave empty to remove'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    await s.db.setBudget(c.id!, parseMoney(v));
    await s.changed();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Budgets')),
      body: Column(
        children: [
          PeriodBar(period: _period, onChanged: (p) => setState(() => _chosen = p)),
          Expanded(
            child: Reloading<_BudgetData>(
              deps: [_period],
              load: () async => _BudgetData(await s.db.budgets(), await s.db.txnsBetween(_period.start, _period.end)),
              builder: (context, d) {
                final spent = {
                  for (final t in categoryTotals(d.txns, TxnType.expense, s.categoryById))
                    if (t.category != null) t.category!.id!: t.amount,
                };
                final cats = s.topCategories(TxnType.expense)
                  ..sort((a, b) => (d.budgets.containsKey(b.id) ? 1 : 0) - (d.budgets.containsKey(a.id) ? 1 : 0));
                // Budgets of deleted categories don't count.
                final active = {for (final e in d.budgets.entries) if (!s.isDeletedCategory(e.key)) e.key: e.value};
                final totalBudget = active.values.fold<int>(0, (a, b) => a + b);
                final totalSpent = active.keys.fold<int>(0, (a, id) => a + (spent[id] ?? 0));
                return ListView(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                      child: Text(
                        'Tap a category to set its monthly budget.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (totalBudget > 0)
                      _BudgetTile(title: 'Total', budget: totalBudget, spent: totalSpent, bold: true),
                    for (final c in cats.where((c) => d.budgets.containsKey(c.id)))
                      _BudgetTile(
                        title: c.name,
                        budget: d.budgets[c.id]!,
                        spent: spent[c.id] ?? 0,
                        onTap: () => _edit(c, d.budgets[c.id]),
                      ),
                    if (cats.any((c) => !d.budgets.containsKey(c.id))) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                        child: Text('No budget yet', style: Theme.of(context).textTheme.titleSmall),
                      ),
                      for (final c in cats.where((c) => !d.budgets.containsKey(c.id)))
                        ListTile(
                          dense: true,
                          title: Text(c.name),
                          trailing: Text(
                            (spent[c.id] ?? 0) == 0 ? 'Set budget' : 'spent ${s.money(spent[c.id]!)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          onTap: () => _edit(c, null),
                        ),
                    ],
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

/// One budget: the amount left in large type, a progress bar, and the
/// spent / budget figures in small type underneath.
class _BudgetTile extends StatelessWidget {
  const _BudgetTile({required this.title, required this.budget, required this.spent, this.onTap, this.bold = false});

  final String title;
  final int budget;
  final int spent;
  final VoidCallback? onTap;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final ratio = budget == 0 ? 0.0 : spent / budget;
    final left = budget - spent;
    final color = ratio > 1 ? expenseColor : (ratio > 0.8 ? Colors.orange : investColor);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: bold ? FontWeight.w700 : null),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  left >= 0 ? s.money(left) : s.money(-left),
                  style: theme.textTheme.titleMedium?.copyWith(color: color, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 4),
                Text(left >= 0 ? 'left' : 'over', style: theme.textTheme.bodySmall?.copyWith(color: color)),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: ratio.clamp(0, 1),
              color: color,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
            const SizedBox(height: 6),
            Text('${s.money(spent)} of ${s.money(budget)} spent', style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
