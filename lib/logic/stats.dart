import '../data/models.dart';
import 'period.dart';

class CategoryTotal {
  /// Top-level category; null for uncategorised transactions.
  final Category? category;
  final int amount;

  const CategoryTotal(this.category, this.amount);
}

class Totals {
  final int income;
  final int expense;

  const Totals(this.income, this.expense);

  int get net => income - expense;
}

/// Income and expense totals. Transfers are not income or expense.
Totals totalsOf(Iterable<Txn> txns) {
  var inc = 0, exp = 0;
  for (final t in txns) {
    if (t.type == TxnType.income) inc += t.amount;
    if (t.type == TxnType.expense) exp += t.amount;
  }
  return Totals(inc, exp);
}

/// Sums [type] transactions per top-level category, largest first.
/// Subcategory amounts roll up into their parent.
List<CategoryTotal> categoryTotals(
  Iterable<Txn> txns,
  TxnType type,
  Map<int, Category> categories,
) {
  final sums = <int?, int>{};
  for (final t in txns.where((t) => t.type == type)) {
    var cat = categories[t.categoryId];
    if (cat?.parentId != null) cat = categories[cat!.parentId] ?? cat;
    sums[cat?.id] = (sums[cat?.id] ?? 0) + t.amount;
  }
  final list = [
    for (final e in sums.entries) CategoryTotal(categories[e.key], e.value),
  ]..sort((a, b) => b.amount.compareTo(a.amount));
  return list;
}

/// Money moved into investment accounts minus money moved back out, for
/// [txns] (transfers between two investment accounts don't count).
int netInvested(Iterable<Txn> txns, Map<int, Account> accounts) {
  bool isInv(int? id) => id != null && (accounts[id]?.isInvestment ?? false);
  var net = 0;
  for (final t in txns.where((t) => t.type == TxnType.transfer)) {
    final fromInv = isInv(t.accountId), toInv = isInv(t.toAccountId);
    if (toInv && !fromInv) net += t.amount;
    if (fromInv && !toInv) net -= t.amount;
  }
  return net;
}

class InvestmentSummary {
  /// Money moved from regular accounts into investment accounts.
  final int invested;

  /// Money moved from investment accounts back to regular accounts.
  final int withdrawn;

  /// Income booked directly on investment accounts.
  final int returns;

  const InvestmentSummary({
    required this.invested,
    required this.withdrawn,
    required this.returns,
  });

  int get net => invested - withdrawn;
}

/// Works out how much was invested in [period].
///
/// A transfer counts as an investment when it goes from a regular account into
/// an account marked as an investment account, and as a withdrawal when it goes
/// the other way. Transfers between two investment accounts are rebalancing and
/// are ignored.
InvestmentSummary investmentSummary(Iterable<Txn> txns, Map<int, Account> accounts, Period period) {
  bool isInv(int? id) => id != null && (accounts[id]?.isInvestment ?? false);

  var invested = 0, withdrawn = 0, returns = 0;
  for (final t in txns) {
    if (!period.contains(t.date)) continue;
    if (t.type == TxnType.transfer) {
      final fromInv = isInv(t.accountId);
      final toInv = isInv(t.toAccountId);
      if (toInv && !fromInv) invested += t.amount;
      if (fromInv && !toInv) withdrawn += t.amount;
    } else if (t.type == TxnType.income && isInv(t.accountId)) {
      returns += t.amount;
    }
  }
  return InvestmentSummary(invested: invested, withdrawn: withdrawn, returns: returns);
}
