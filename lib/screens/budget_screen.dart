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
    final month = _period;
    final ctl = TextEditingController(text: current == null ? '' : moneyToInput(current));
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Monthly budget: ${c.name}'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            prefixText: '${s.currency} ',
            helperText: 'Applies from ${month.label} onwards; earlier months keep theirs. Leave empty to remove.',
            helperMaxLines: 3,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    await s.db.setBudget(c.id!, parseMoney(v), from: month.start);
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
              load: () async => _BudgetData(await s.db.budgets(_period), await s.db.txnsBetween(_period.start, _period.end)),
              builder: (context, d) {
                final spent = {
                  for (final t in categoryTotals(d.txns, TxnType.expense, s.categoryById))
                    if (t.category != null) t.category!.id!: t.amount,
                };
                // Deleted categories still show in months where they had a budget.
                final cats = s
                    .topCategories(TxnType.expense, includeDeleted: true)
                    .where((c) => !c.deleted || d.budgets.containsKey(c.id))
                    .toList()
                  ..sort((a, b) => (d.budgets.containsKey(b.id) ? 1 : 0) - (d.budgets.containsKey(a.id) ? 1 : 0));
                // Months that are over are a record: nothing to set or change.
                final past = !_period.isOpen && !_period.end.isAfter(DateTime.now());
                final unbudgeted = cats
                    .where((c) => !d.budgets.containsKey(c.id) && (!past || (spent[c.id] ?? 0) > 0))
                    .toList();
                return ListView(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                      child: Text(
                        past ? 'Past month: budgets can\'t be changed here.' : 'Tap a category to set its monthly budget.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    for (final c in cats.where((c) => d.budgets.containsKey(c.id)))
                      _BudgetTile(
                        title: c.name,
                        deleted: c.deleted,
                        budget: d.budgets[c.id]!,
                        spent: spent[c.id] ?? 0,
                        // Past months and deleted categories are read-only.
                        onTap: past || c.deleted ? null : () => _edit(c, d.budgets[c.id]),
                      ),
                    if (unbudgeted.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                        child: Text(past ? 'Spent without a budget' : 'No budget yet', style: Theme.of(context).textTheme.titleSmall),
                      ),
                      for (final c in unbudgeted)
                        ListTile(
                          dense: true,
                          title: Text(c.name),
                          trailing: Text(
                            (spent[c.id] ?? 0) == 0 ? 'Set budget' : 'spent ${s.money(spent[c.id]!)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          onTap: past ? null : () => _edit(c, null),
                        ),
                    ],
                    if (past && d.budgets.isEmpty && unbudgeted.isEmpty) const EmptyHint('No budgets or spending in this month.'),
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
  const _BudgetTile({required this.title, required this.budget, required this.spent, this.onTap, this.deleted = false});

  final String title;
  final bool deleted;
  final int budget;
  final int spent;
  final VoidCallback? onTap;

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
                if (deleted)
                  const Padding(
                    padding: EdgeInsets.only(right: 4),
                    child: Icon(Icons.delete_outline, size: 18, semanticLabel: 'deleted category'),
                  ),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium,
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
