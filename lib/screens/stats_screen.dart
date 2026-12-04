import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../logic/period.dart';
import '../logic/stats.dart';
import '../widgets/common.dart';
import '../widgets/labeled_pie.dart';
import 'accounts_screen.dart';
import 'category_detail_screen.dart';

const _statKinds = [PeriodKind.weekly, PeriodKind.monthly, PeriodKind.yearly, PeriodKind.all, PeriodKind.custom];

class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsData {
  final List<Txn> txns;
  final Map<int, int> balances;
  final Map<int, double> goldTola;

  const _StatsData(this.txns, this.balances, this.goldTola);
}

class _StatsScreenState extends State<StatsScreen> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, initialIndex: 1, vsync: this);
  Period _chosen = Period.of(PeriodKind.monthly, DateTime.now());

  /// Worked out again on each build, so closing a month updates it.
  Period get _period => _chosen.refreshed();

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Stats')),
      body: Column(
        children: [
          PeriodBar(period: _period, kinds: _statKinds, onChanged: (p) => setState(() => _chosen = p)),
          Expanded(
            child: Reloading<_StatsData>(
              deps: [_period],
              load: () async => _StatsData(
                await s.db.txnsBetween(_period.start, _period.end),
                await s.db.balances(),
                await s.db.goldTola(),
              ),
              builder: (context, data) {
                final tot = totalsOf(data.txns);
                final inv = investmentSummary(data.txns, s.accountById, _period);
                return Column(
                  children: [
                    TabBar(
                      controller: _tabs,
                      labelPadding: EdgeInsets.zero,
                      tabs: [
                        _tabLabel('Income', s.money(tot.income)),
                        _tabLabel('Expenses', s.money(tot.expense)),
                        _tabLabel('Invested', s.money(inv.net)),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabs,
                        children: [
                          _CategoryStats(type: TxnType.income, txns: data.txns, period: _period),
                          _CategoryStats(type: TxnType.expense, txns: data.txns, period: _period),
                          _InvestmentStats(summary: inv, balances: data.balances, goldTola: data.goldTola, txns: data.txns),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabLabel(String title, String amount) => Tab(
        height: 54,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(title),
            FittedBox(child: Text(amount, style: const TextStyle(fontWeight: FontWeight.w600))),
          ],
        ),
      );
}

class _CategoryStats extends StatelessWidget {
  const _CategoryStats({required this.type, required this.txns, required this.period});

  final TxnType type;
  final List<Txn> txns;
  final Period period;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final totals = categoryTotals(txns, type, s.categoryById);
    final sum = totals.fold<int>(0, (a, c) => a + c.amount);
    if (sum == 0) return EmptyHint('No ${type == TxnType.income ? 'income' : 'expenses'} in this period.');

    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 20),
          child: LabeledPie(slices: [
            for (var i = 0; i < totals.length; i++)
              PieSlice(
                totals[i].category?.name ?? 'Uncategorized',
                totals[i].amount.toDouble(),
                chartColors[i % chartColors.length],
              ),
          ]),
        ),
        const Divider(height: 1),
        for (var i = 0; i < totals.length; i++)
          ListTile(
            leading: _PercentBadge(percent: totals[i].amount / sum, color: chartColors[i % chartColors.length]),
            title: Text(totals[i].category?.name ?? 'Uncategorized'),
            trailing: Text(s.money(totals[i].amount)),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => CategoryDetailScreen(
                category: totals[i].category,
                type: type,
                period: period,
              ),
            )),
          ),
      ],
    );
  }
}

class _InvestmentStats extends StatelessWidget {
  const _InvestmentStats({required this.summary, required this.balances, required this.goldTola, required this.txns});

  final InvestmentSummary summary;
  final Map<int, int> balances;
  final Map<int, double> goldTola;
  final List<Txn> txns;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final invAccounts = s.activeAccounts.where((a) => a.isInvestment).toList();
    if (invAccounts.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.trending_up, size: 48, color: investColor),
            const SizedBox(height: 12),
            const Text(
              'Put the accounts you invest into (stocks, funds, gold…) in the Investments group. '
              'Transfers into them will then show up here as investments.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountsScreen())),
              child: const Text('Open accounts'),
            ),
          ],
        ),
      );
    }

    // Gold counts at today's rate.
    final holdings = invAccounts.fold<int>(0, (a, acc) => a + s.worth(acc, balances, goldTola));

    Widget stat(String label, int v, Color? c) => Expanded(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 4),
                  FittedBox(child: Text(s.money(v), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: c))),
                ],
              ),
            ),
          ),
        );

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
      children: [
        Row(children: [
          stat('Invested', summary.invested, investColor),
          stat('Withdrawn', summary.withdrawn, expenseColor),
        ]),
        Row(children: [
          stat('Net invested', summary.net, null),
          stat('Returns / income', summary.returns, incomeColor),
        ]),
        Card(
          child: ListTile(
            leading: const Icon(Icons.savings_outlined, color: investColor),
            title: const Text('Current holdings'),
            subtitle: Text('Balance of ${invAccounts.length} investment account${invAccounts.length == 1 ? '' : 's'}, all time'),
            trailing: Text(s.money(holdings), style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
      ],
    );
  }
}

class _PercentBadge extends StatelessWidget {
  const _PercentBadge({required this.percent, required this.color});

  final double percent;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 52,
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(6)),
        alignment: Alignment.center,
        child: Text('${(percent * 100).round()}%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
      );
}
