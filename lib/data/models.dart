/// Core data types. Amounts are stored as integer minor units (e.g. paisa),
/// so Rs 1,234.50 is stored as 123450.
library;

enum TxnType { income, expense, transfer }

const accountGroups = [
  'Cash',
  'Bank Accounts',
  'Card',
  'Savings',
  'Investments',
  'Loan',
  'Insurance',
  'Others',
];

/// Accounts in this group count as investments in Stats.
const investmentGroup = 'Investments';

class Account {
  final int? id;
  final String name;
  final String group;
  final int initialBalance;
  final bool hidden;
  final int sort;

  /// Deleted accounts keep their past transactions but drop out of the
  /// account list, totals and pickers.
  final bool deleted;

  /// Set for investment accounts that hold gold; see [isGold].
  final bool holdsGold;

  const Account({
    this.id,
    required this.name,
    this.group = 'Others',
    this.initialBalance = 0,
    this.hidden = false,
    this.sort = 0,
    this.deleted = false,
    this.holdsGold = false,
  });

  /// Transfers into an account in the Investments group count as invested.
  bool get isInvestment => group == investmentGroup;

  /// An investment account that holds gold: counted in tola and valued at
  /// the current gold rate.
  bool get isGold => holdsGold && isInvestment;

  Account copyWith({
    String? name,
    String? group,
    int? initialBalance,
    bool? hidden,
    int? sort,
    bool? deleted,
    bool? holdsGold,
  }) =>
      Account(
        id: id,
        name: name ?? this.name,
        group: group ?? this.group,
        initialBalance: initialBalance ?? this.initialBalance,
        hidden: hidden ?? this.hidden,
        sort: sort ?? this.sort,
        deleted: deleted ?? this.deleted,
        holdsGold: holdsGold ?? this.holdsGold,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'grp': group,
        // Kept for older backups; the group is what counts.
        'is_investment': isInvestment ? 1 : 0,
        'initial': initialBalance,
        'hidden': hidden ? 1 : 0,
        'sort': sort,
        'deleted': deleted ? 1 : 0,
        'gold': holdsGold ? 1 : 0,
      };

  factory Account.fromMap(Map<String, Object?> m) => Account(
        id: m['id'] as int?,
        name: m['name'] as String,
        group: (m['grp'] as String?) ?? 'Others',
        initialBalance: m['initial'] as int? ?? 0,
        hidden: (m['hidden'] as int? ?? 0) == 1,
        sort: m['sort'] as int? ?? 0,
        deleted: (m['deleted'] as int? ?? 0) == 1,
        holdsGold: (m['gold'] as int? ?? 0) == 1,
      );
}

class Category {
  final int? id;
  final String name;

  /// Either [TxnType.income] or [TxnType.expense].
  final TxnType type;
  final int? parentId;
  final int sort;

  /// Deleted categories stay on their transactions but drop out of pickers,
  /// the category list and budgets.
  final bool deleted;

  const Category({
    this.id,
    required this.name,
    required this.type,
    this.parentId,
    this.sort = 0,
    this.deleted = false,
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'type': type.index,
        'parent_id': parentId,
        'sort': sort,
        'deleted': deleted ? 1 : 0,
      };

  factory Category.fromMap(Map<String, Object?> m) => Category(
        id: m['id'] as int?,
        name: m['name'] as String,
        type: TxnType.values[m['type'] as int],
        parentId: m['parent_id'] as int?,
        sort: m['sort'] as int? ?? 0,
        deleted: (m['deleted'] as int? ?? 0) == 1,
      );
}

class Txn {
  final int? id;
  final TxnType type;
  final DateTime date;
  final int amount;

  /// Source account (for transfers: the account money leaves).
  final int accountId;

  /// Destination account, only for transfers.
  final int? toAccountId;

  /// Category, for income and expense only. May point at a subcategory.
  final int? categoryId;
  final String note;
  final String description;

  /// Tola of gold bought or sold, for transfers into or out of a gold
  /// account. Always positive; the transfer's direction says which.
  final double? goldTola;

  const Txn({
    this.id,
    required this.type,
    required this.date,
    required this.amount,
    required this.accountId,
    this.toAccountId,
    this.categoryId,
    this.note = '',
    this.description = '',
    this.goldTola,
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'type': type.index,
        'date': date.millisecondsSinceEpoch,
        'amount': amount,
        'account_id': accountId,
        'to_account_id': toAccountId,
        'category_id': categoryId,
        'note': note,
        'description': description,
        'gold_tola': goldTola,
      };

  factory Txn.fromMap(Map<String, Object?> m) => Txn(
        id: m['id'] as int?,
        type: TxnType.values[m['type'] as int],
        date: DateTime.fromMillisecondsSinceEpoch(m['date'] as int),
        amount: m['amount'] as int,
        accountId: m['account_id'] as int,
        toAccountId: m['to_account_id'] as int?,
        categoryId: m['category_id'] as int?,
        note: (m['note'] as String?) ?? '',
        description: (m['description'] as String?) ?? '',
        goldTola: (m['gold_tola'] as num?)?.toDouble(),
      );
}

/// Gold the user already owned before tracking it, added straight to a gold
/// account without moving money from another account.
class GoldHolding {
  final int? id;
  final int accountId;
  final DateTime date;
  final double tola;

  /// What it cost (paisa). When the user didn't know, this is the gold's
  /// value on [date], and [estimated] is set.
  final int cost;
  final bool estimated;
  final String note;

  const GoldHolding({
    this.id,
    required this.accountId,
    required this.date,
    required this.tola,
    required this.cost,
    this.estimated = false,
    this.note = '',
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'account_id': accountId,
        'date': date.millisecondsSinceEpoch,
        'tola': tola,
        'cost': cost,
        'estimated': estimated ? 1 : 0,
        'note': note,
      };

  factory GoldHolding.fromMap(Map<String, Object?> m) => GoldHolding(
        id: m['id'] as int?,
        accountId: m['account_id'] as int,
        date: DateTime.fromMillisecondsSinceEpoch(m['date'] as int),
        tola: (m['tola'] as num).toDouble(),
        cost: m['cost'] as int,
        estimated: (m['estimated'] as int? ?? 0) == 1,
        note: (m['note'] as String?) ?? '',
      );
}

class Budget {
  final int categoryId;
  final int amount;

  const Budget({required this.categoryId, required this.amount});
}
