import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../logic/period.dart';
import 'models.dart';

const _defaultExpenseCategories = [
  'Food',
  'Transport',
  'Home',
  'Bills',
  'Shopping',
  'Health',
  'Education',
  'Entertainment',
  'Subscriptions',
  'Gift',
  'Other',
];

const _defaultIncomeCategories = [
  'Salary',
  'Bonus',
  'Allowance',
  'Profit',
  'Other',
];

const _defaultAccounts = [
  Account(name: 'Cash', group: 'Cash'),
  Account(name: 'Salary', group: 'Bank Accounts', sort: 1),
  Account(
    name: 'Investments',
    group: investmentGroup,
    sort: 2,
  ),
];

/// Thin wrapper around the SQLite database.
class AppDatabase {
  AppDatabase(this.db);

  final Database db;

  static Future<AppDatabase> open({String? path, DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final dbPath = path ?? p.join(await f.getDatabasesPath(), 'cashbook.db');
    final db = await f.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 9,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onUpgrade: (db, from, _) async {
          // v2: the Investments group replaces the per-account switch.
          if (from < 2) {
            await db.execute("UPDATE accounts SET grp = 'Investments' WHERE is_investment = 1");
          }
          // v3: manual month closing.
          if (from < 3) await _createMonthCloses(db);
          // v4: deleting an account keeps its past transactions.
          if (from < 4) await db.execute('ALTER TABLE accounts ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0');
          // v5: deleting a category keeps it on its transactions.
          if (from < 5) await db.execute('ALTER TABLE categories ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0');
          // v6: gold quantity on transfers into/out of gold accounts.
          if (from < 6) await db.execute('ALTER TABLE txns ADD COLUMN gold_tola REAL');
          // v7: gold accounts live in the Investments group, with a flag.
          if (from < 7) {
            await db.execute('ALTER TABLE accounts ADD COLUMN gold INTEGER NOT NULL DEFAULT 0');
            await _moveGoldGroup(db);
          }
          // v8: gold already owned, added without a transfer.
          if (from < 8) await _createGoldHoldings(db);
          // v9: a budget applies from the month it was set, onwards.
          if (from < 9) {
            await _createBudgetVersions(db);
            final start = await _currentMonthStart(db);
            await db.execute(
                'INSERT INTO budget_versions(category_id, start, amount) SELECT category_id, ?, amount FROM budgets', [start]);
            await db.execute('DROP TABLE budgets');
          }
        },
        onCreate: (db, _) async {
          await _createSchema(db);
          await _seed(db);
        },
      ),
    );
    return AppDatabase(db);
  }

  static Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE accounts(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        grp TEXT NOT NULL DEFAULT 'Others',
        is_investment INTEGER NOT NULL DEFAULT 0,
        initial INTEGER NOT NULL DEFAULT 0,
        hidden INTEGER NOT NULL DEFAULT 0,
        sort INTEGER NOT NULL DEFAULT 0,
        deleted INTEGER NOT NULL DEFAULT 0,
        gold INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('''
      CREATE TABLE categories(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type INTEGER NOT NULL,
        parent_id INTEGER REFERENCES categories(id) ON DELETE CASCADE,
        sort INTEGER NOT NULL DEFAULT 0,
        deleted INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('''
      CREATE TABLE txns(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type INTEGER NOT NULL,
        date INTEGER NOT NULL,
        amount INTEGER NOT NULL,
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        to_account_id INTEGER REFERENCES accounts(id) ON DELETE CASCADE,
        category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
        note TEXT NOT NULL DEFAULT '',
        description TEXT NOT NULL DEFAULT '',
        gold_tola REAL
      )''');
    await db.execute('CREATE INDEX txns_date ON txns(date)');
    await _createBudgetVersions(db);
    await _createMonthCloses(db);
    await _createGoldHoldings(db);
  }

  /// Each row sets a category's monthly budget from [start] (ms) onwards,
  /// until a later row for the same category. Amount 0 means no budget.
  static Future<void> _createBudgetVersions(DatabaseExecutor db) => db.execute('''
      CREATE TABLE IF NOT EXISTS budget_versions(
        category_id INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
        start INTEGER NOT NULL,
        amount INTEGER NOT NULL,
        PRIMARY KEY (category_id, start)
      )''');

  /// Start (ms) of the month now running: the latest closing date, or the
  /// 1st of this month when nothing has been closed. Used when moving old
  /// budgets, which had no date, so they apply from this month.
  static Future<int> _currentMonthStart(DatabaseExecutor db, [List<int>? closes]) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    closes ??= [for (final r in await db.query('month_closes')) r['day'] as int];
    final past = closes.where((c) => c <= now).toList()..sort();
    if (past.isNotEmpty) return past.last;
    final n = DateTime.now();
    return DateTime(n.year, n.month).millisecondsSinceEpoch;
  }

  static Future<void> _createGoldHoldings(DatabaseExecutor db) => db.execute('''
      CREATE TABLE IF NOT EXISTS gold_holdings(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        date INTEGER NOT NULL,
        tola REAL NOT NULL,
        cost INTEGER NOT NULL,
        estimated INTEGER NOT NULL DEFAULT 0,
        note TEXT NOT NULL DEFAULT ''
      )''');

  /// Accounts in the old separate "Gold" group become gold accounts in the
  /// Investments group.
  static Future<void> _moveGoldGroup(DatabaseExecutor db) =>
      db.execute("UPDATE accounts SET grp = 'Investments', gold = 1 WHERE grp = 'Gold'");

  /// Each row is a day on which a month was closed; a new month starts that
  /// day. Stored as milliseconds since epoch of local midnight.
  static Future<void> _createMonthCloses(DatabaseExecutor db) =>
      db.execute('CREATE TABLE IF NOT EXISTS month_closes(day INTEGER PRIMARY KEY)');

  static Future<void> _seed(DatabaseExecutor db) async {
    for (final a in _defaultAccounts) {
      await db.insert('accounts', a.toMap());
    }
    var i = 0;
    for (final n in _defaultExpenseCategories) {
      await db.insert(
        'categories',
        Category(name: n, type: TxnType.expense, sort: i++).toMap(),
      );
    }
    i = 0;
    for (final n in _defaultIncomeCategories) {
      await db.insert(
        'categories',
        Category(name: n, type: TxnType.income, sort: i++).toMap(),
      );
    }
  }

  Future<void> close() => db.close();

  // ---- Accounts ----

  Future<List<Account>> accounts() async {
    final rows = await db.query('accounts', orderBy: 'sort, id');
    return rows.map(Account.fromMap).toList();
  }

  Future<int> saveAccount(Account a) async {
    if (a.id == null) {
      final map = a.toMap()..remove('id');
      return db.insert('accounts', map);
    }
    await db.update('accounts', a.toMap(), where: 'id = ?', whereArgs: [a.id]);
    return a.id!;
  }

  static const _accountTxns = '(account_id = ? OR to_account_id = ?)';

  /// How many of the account's transactions are dated before [from], and
  /// from [from] on. Used to explain what deleting the account will do.
  Future<({int kept, int removed})> accountTxnCounts(int id, DateTime from) async {
    final ms = from.millisecondsSinceEpoch;
    Future<int> count(String cmp) async {
      final r = await db.rawQuery('SELECT COUNT(*) AS n FROM txns WHERE $_accountTxns AND date $cmp ?', [id, id, ms]);
      return r.first['n'] as int;
    }

    return (kept: await count('<'), removed: await count('>='));
  }

  /// Deletes an account but keeps its history: its transactions dated from
  /// [from] (the start of the current month) are removed, older ones stay and
  /// show the account as deleted.
  Future<void> deleteAccount(int id, {required DateTime from}) => db.transaction((tx) async {
        await tx.delete('txns', where: '$_accountTxns AND date >= ?', whereArgs: [id, id, from.millisecondsSinceEpoch]);
        await tx.update('accounts', {'deleted': 1}, where: 'id = ?', whereArgs: [id]);
      });

  /// Brings back a deleted account. Transactions removed when it was
  /// deleted are not restored.
  Future<void> restoreAccount(int id) =>
      db.update('accounts', {'deleted': 0}, where: 'id = ?', whereArgs: [id]);

  Future<List<GoldHolding>> goldHoldings(int accountId) async {
    final rows = await db.query('gold_holdings', where: 'account_id = ?', whereArgs: [accountId], orderBy: 'date DESC, id DESC');
    return rows.map(GoldHolding.fromMap).toList();
  }

  Future<int> saveGoldHolding(GoldHolding h) async {
    if (h.id == null) return db.insert('gold_holdings', h.toMap()..remove('id'));
    await db.update('gold_holdings', h.toMap(), where: 'id = ?', whereArgs: [h.id]);
    return h.id!;
  }

  Future<void> deleteGoldHolding(int id) => db.delete('gold_holdings', where: 'id = ?', whereArgs: [id]);

  /// Tola of gold held in each gold account: gold already owned, plus
  /// bought (transfers in), minus sold (transfers out). Keyed by account id.
  Future<Map<int, double>> goldTola() async {
    final rows = await db.rawQuery('''
      SELECT a.id AS acc,
             COALESCE(SUM(CASE WHEN t.to_account_id = a.id THEN t.gold_tola
                               WHEN t.account_id = a.id THEN -t.gold_tola END), 0) AS tola
        FROM accounts a LEFT JOIN txns t
          ON t.type = 2 AND t.gold_tola IS NOT NULL AND (t.to_account_id = a.id OR t.account_id = a.id)
       WHERE a.gold = 1
       GROUP BY a.id
    ''');
    final result = {for (final r in rows) r['acc'] as int: (r['tola'] as num).toDouble()};
    for (final r in await db.rawQuery('SELECT account_id AS acc, SUM(tola) AS tola FROM gold_holdings GROUP BY account_id')) {
      final acc = r['acc'] as int;
      result[acc] = (result[acc] ?? 0) + (r['tola'] as num).toDouble();
    }
    return result;
  }

  /// Total cost of gold already owned, per gold account (paisa).
  Future<Map<int, int>> goldHoldingCosts() async {
    final rows = await db.rawQuery('SELECT account_id AS acc, SUM(cost) AS cost FROM gold_holdings GROUP BY account_id');
    return {for (final r in rows) r['acc'] as int: (r['cost'] as num).toInt()};
  }

  /// Current balance for every account, keyed by account id.
  Future<Map<int, int>> balances() async {
    final result = <int, int>{};
    for (final a in await accounts()) {
      result[a.id!] = a.initialBalance;
    }
    final rows = await db.rawQuery('''
      SELECT account_id AS acc, SUM(CASE type WHEN 0 THEN amount ELSE -amount END) AS s
        FROM txns GROUP BY account_id
      UNION ALL
      SELECT to_account_id AS acc, SUM(amount) AS s
        FROM txns WHERE type = 2 AND to_account_id IS NOT NULL GROUP BY to_account_id
    ''');
    for (final r in rows) {
      final acc = r['acc'] as int;
      result[acc] = (result[acc] ?? 0) + ((r['s'] as num?)?.toInt() ?? 0);
    }
    return result;
  }

  // ---- Categories ----

  Future<List<Category>> categories() async {
    final rows = await db.query('categories', orderBy: 'sort, id');
    return rows.map(Category.fromMap).toList();
  }

  Future<int> saveCategory(Category c) async {
    if (c.id == null) {
      final map = c.toMap()..remove('id');
      return db.insert('categories', map);
    }
    await db.update('categories', c.toMap(), where: 'id = ?', whereArgs: [c.id]);
    return c.id!;
  }

  /// Hides a category (and its subcategories) from pickers and lists while
  /// keeping it on existing transactions.
  /// Its budget ends from [from] (the start of the current month); earlier
  /// months keep showing it.
  Future<void> deleteCategory(int id, {required DateTime from}) => db.transaction((tx) async {
        await tx.update('categories', {'deleted': 1}, where: 'id = ? OR parent_id = ?', whereArgs: [id, id]);
        // Only end a budget that exists; categories that never had one stay without.
        await tx.execute('''
          INSERT OR REPLACE INTO budget_versions(category_id, start, amount)
          SELECT ?, ?, 0 WHERE EXISTS (SELECT 1 FROM budget_versions WHERE category_id = ?)
        ''', [id, from.millisecondsSinceEpoch, id]);
      });

  /// Brings back a deleted category, with its subcategories.
  Future<void> restoreCategory(int id) => db.update(
        'categories',
        {'deleted': 0},
        where: 'id = ? OR parent_id = ?',
        whereArgs: [id, id],
      );

  // ---- Transactions ----

  Future<List<Txn>> txnsBetween(DateTime start, DateTime end) async {
    final rows = await db.query(
      'txns',
      where: 'date >= ? AND date < ?',
      whereArgs: [start.millisecondsSinceEpoch, end.millisecondsSinceEpoch],
      orderBy: 'date DESC, id DESC',
    );
    return rows.map(Txn.fromMap).toList();
  }

  Future<List<Txn>> txnsForAccount(int accountId, DateTime start, DateTime end) async {
    final rows = await db.query(
      'txns',
      where: '(account_id = ? OR to_account_id = ?) AND date >= ? AND date < ?',
      whereArgs: [
        accountId,
        accountId,
        start.millisecondsSinceEpoch,
        end.millisecondsSinceEpoch,
      ],
      orderBy: 'date DESC, id DESC',
    );
    return rows.map(Txn.fromMap).toList();
  }

  Future<List<Txn>> allTxns() async {
    final rows = await db.query('txns', orderBy: 'date DESC, id DESC');
    return rows.map(Txn.fromMap).toList();
  }

  Future<List<Txn>> search(String query) async {
    final like = '%${query.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    final rows = await db.rawQuery(r'''
      SELECT t.* FROM txns t
        LEFT JOIN categories c ON c.id = t.category_id
       WHERE t.note LIKE ? ESCAPE '\' OR t.description LIKE ? ESCAPE '\'
          OR c.name LIKE ? ESCAPE '\'
       ORDER BY t.date DESC, t.id DESC
       LIMIT 500
    ''', [like, like, like]);
    return rows.map(Txn.fromMap).toList();
  }

  Future<DateTime?> earliestTxnDate() async {
    final r = await db.rawQuery('SELECT MIN(date) AS d FROM txns');
    final d = r.first['d'] as int?;
    return d == null ? null : DateTime.fromMillisecondsSinceEpoch(d);
  }

  Future<int> saveTxn(Txn t) async {
    if (t.id == null) {
      final map = t.toMap()..remove('id');
      return db.insert('txns', map);
    }
    await db.update('txns', t.toMap(), where: 'id = ?', whereArgs: [t.id]);
    return t.id!;
  }

  Future<void> deleteTxn(int id) =>
      db.delete('txns', where: 'id = ?', whereArgs: [id]);

  // ---- Budgets ----

  /// Budgets in force during [period]: for each category, the latest one set
  /// before the period ends.
  Future<Map<int, int>> budgets(Period period) async {
    final end = period.end.millisecondsSinceEpoch;
    final rows = await db.rawQuery('''
      SELECT v.category_id AS cat, v.amount AS amount FROM budget_versions v
       WHERE v.start = (SELECT MAX(start) FROM budget_versions
                         WHERE category_id = v.category_id AND start < ?)
         AND v.amount > 0
    ''', [end]);
    return {for (final r in rows) r['cat'] as int: r['amount'] as int};
  }

  /// Sets (or with null, removes) a category's budget from [from] onwards.
  /// Earlier months keep what they had.
  Future<void> setBudget(int categoryId, int? amount, {required DateTime from}) => db.insert(
        'budget_versions',
        {'category_id': categoryId, 'start': from.millisecondsSinceEpoch, 'amount': amount == null || amount <= 0 ? 0 : amount},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  // ---- Month closing ----

  Future<List<DateTime>> monthCloses() async {
    final rows = await db.query('month_closes', orderBy: 'day');
    return [for (final r in rows) DateTime.fromMillisecondsSinceEpoch(r['day'] as int)];
  }

  Future<void> addMonthClose(DateTime day) => db.insert(
        'month_closes',
        {'day': DateTime(day.year, day.month, day.day).millisecondsSinceEpoch},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );

  Future<void> removeMonthClose(DateTime day) => db.delete(
        'month_closes',
        where: 'day = ?',
        whereArgs: [DateTime(day.year, day.month, day.day).millisecondsSinceEpoch],
      );

  // ---- Backup ----

  /// Tables cleared by [wipe] (e.g. a "replace all" import). Month closing
  /// dates are kept there, but are part of backups.
  static const _tables = ['accounts', 'categories', 'txns', 'budget_versions', 'gold_holdings'];
  static const _backupTables = [..._tables, 'month_closes'];

  /// Dumps every table into a JSON-serialisable map.
  Future<Map<String, Object?>> exportData() async {
    final out = <String, Object?>{
      'app': 'cashbook',
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
    };
    for (final t in _backupTables) {
      out[t] = await db.query(t);
    }
    return out;
  }

  /// Replaces all data with the contents of a backup made by [exportData].
  Future<void> importData(Map<String, Object?> data) async {
    if (data['app'] != 'cashbook') {
      throw const FormatException('This is not a Cashbook backup file.');
    }
    await db.transaction((tx) async {
      // Children first, so foreign keys never dangle.
      for (final t in _backupTables.reversed) {
        await tx.delete(t);
      }
      final oldBudgetStart = await _currentMonthStart(
        tx,
        [for (final r in (data['month_closes'] as List? ?? const []).cast<Map>()) r['day'] as int],
      );
      // Parents before subcategories.
      final cats = List<Map<String, Object?>>.from(
        (data['categories'] as List? ?? const []).cast<Map>().map(Map<String, Object?>.from),
      )..sort((a, b) => (a['parent_id'] == null ? 0 : 1) - (b['parent_id'] == null ? 0 : 1));
      final rows = {
        'accounts': (data['accounts'] as List? ?? const []),
        'categories': cats,
        'txns': (data['txns'] as List? ?? const []),
        'budget_versions': (data['budget_versions'] as List?) ??
            [
              // Backups from before v9 had undated budgets: apply them from this month.
              for (final b in (data['budgets'] as List? ?? const []).cast<Map>())
                {'category_id': b['category_id'], 'start': oldBudgetStart, 'amount': b['amount']},
            ],
        'gold_holdings': (data['gold_holdings'] as List? ?? const []),
        'month_closes': (data['month_closes'] as List? ?? const []),
      };
      for (final t in _backupTables) {
        for (final r in rows[t]!) {
          await tx.insert(t, Map<String, Object?>.from(r as Map));
        }
      }
      // Backups from before v2 marked investments with a switch.
      await tx.execute("UPDATE accounts SET grp = 'Investments' WHERE is_investment = 1");
      // Backups from v6 kept gold accounts in their own group.
      await _moveGoldGroup(tx);
    });
  }

  /// Deletes every transaction, account, category and budget.
  Future<void> wipe({bool reseed = false}) async {
    await db.transaction((tx) async {
      for (final t in _tables.reversed) {
        await tx.delete(t);
      }
      if (reseed) await _seed(tx);
    });
  }
}
