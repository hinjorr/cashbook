import 'dart:convert';
import 'dart:io';

import 'package:cashbook/data/database.dart';
import 'package:cashbook/data/models.dart';
import 'package:cashbook/logic/money.dart';
import 'package:cashbook/logic/period.dart';
import 'package:cashbook/logic/stats.dart';
import 'package:cashbook/services/money_manager_import.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<AppDatabase> memoryDb() {
  sqfliteFfiInit();
  return AppDatabase.open(path: inMemoryDatabasePath, factory: databaseFactoryFfiNoIsolate);
}

void main() {
  final fixture = File('test/fixtures/money_manager_export.xlsx').readAsBytesSync();

  group('Money Manager parser', () {
    test('reads the tab-separated export with Excel serial dates', () {
      final r = parseMoneyManagerExport(fixture);
      expect(r.warnings, isEmpty);
      expect(r.rows, hasLength(8));

      final first = r.rows.first;
      expect(first.date, DateTime(2026, 10, 18, 23, 24, 10));
      expect(first.account, 'Daily');
      expect(first.category, 'Transport🚕');
      expect(first.kind, MmKind.expense);
      expect(first.amount, 450000);

      final food = r.rows[1];
      expect(food.subcategory, 'Lunch');
      expect(food.note, 'burgers');
      expect(food.amount, 247050);

      expect(r.rows[2].kind, MmKind.transferOut);
      expect(r.rows[2].category, 'Stocks');
    });

    test('reads comma-separated text too', () {
      const csv = 'Date,Account,Category,Subcategory,Note,PKR,Income/Expense,Description,Amount,Currency,Account\n'
          '10/18/2026 09:30:00,Cash,"Food, drinks",,tea,"1,200.00",Exp.,,1200,PKR,1200\n';
      final r = parseMoneyManagerExport(utf8.encode(csv));
      expect(r.rows.single.date, DateTime(2026, 10, 18, 9, 30));
      expect(r.rows.single.category, 'Food, drinks');
      expect(r.rows.single.amount, 120000);
      expect(r.rows.single.kind, MmKind.expense);
    });

    test('rejects files without the Income/Expense column', () {
      expect(() => parseMoneyManagerExport(utf8.encode('a\tb\n1\t2\n')), throwsFormatException);
    });
  });

  group('import + investment stats', () {
    late AppDatabase db;

    setUp(() async {
      db = await memoryDb();
      await applyMoneyManagerImport(db, parseMoneyManagerExport(fixture), replaceExisting: true);
    });

    tearDown(() => db.close());

    test('creates accounts, flags investment accounts, keeps transfer direction', () async {
      final accounts = {for (final a in await db.accounts()) a.name: a};
      expect(accounts.keys, containsAll(['Daily', 'Salary', 'Stocks', 'Savings Fund']));
      expect(accounts['Stocks']!.isInvestment, isTrue);
      expect(accounts['Savings Fund']!.isInvestment, isTrue);
      expect(accounts['Daily']!.isInvestment, isFalse);

      final bal = await db.balances();
      // 237928 income - 2470.5 food - 25000 - 1400 - 70000 - 25000 out + 5000 back
      expect(bal[accounts['Salary']!.id], 11905750);
      expect(bal[accounts['Stocks']!.id], 4500000);
      expect(bal[accounts['Daily']!.id], 140000 - 450000);

      final cats = await db.categories();
      final lunch = cats.firstWhere((c) => c.name == 'Lunch');
      expect(cats.firstWhere((c) => c.id == lunch.parentId).name, 'Food🍔');
    });

    test('importing the same file again skips duplicates', () async {
      final again = await applyMoneyManagerImport(db, parseMoneyManagerExport(fixture));
      expect(again.imported, 0);
      expect(again.duplicates, 8);
    });

    test('monthly and yearly invested totals', () async {
      final accounts = {for (final a in await db.accounts()) a.id!: a};
      final oct = Period.of(PeriodKind.monthly, DateTime(2026, 10, 1));
      final s = investmentSummary(await db.txnsBetween(oct.start, oct.end), accounts, oct);
      expect(s.invested, 9500000);
      expect(s.withdrawn, 500000);
      expect(s.net, 9000000);

      final year = Period.of(PeriodKind.yearly, DateTime(2026));
      final y = investmentSummary(await db.txnsBetween(year.start, year.end), accounts, year);
      expect(y.invested, 12000000);

      // Transfers are not income or expense.
      final t = totalsOf(await db.txnsBetween(oct.start, oct.end));
      expect(t.income, 23792800);
      expect(t.expense, 450000 + 247050);
    });

    test('backup export/import round-trips everything', () async {
      final dump = jsonDecode(jsonEncode(await db.exportData())) as Map<String, Object?>;
      final other = await memoryDb();
      await other.importData(dump);
      expect((await other.allTxns()).length, 8);
      expect(await other.balances(), await db.balances());
      await other.close();
    });
  });

  test('upgrading from v1 moves switched-on accounts into the Investments group', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('cashbook');
    final path = '${dir.path}/v1.db';
    final v1 = await databaseFactoryFfiNoIsolate.openDatabase(path);
    await v1.execute(
        "CREATE TABLE accounts(id INTEGER PRIMARY KEY, name TEXT, grp TEXT, is_investment INTEGER, initial INTEGER, hidden INTEGER, sort INTEGER)");
    await v1.execute('CREATE TABLE categories(id INTEGER PRIMARY KEY, name TEXT, type INTEGER, parent_id INTEGER, sort INTEGER)');
    await v1.insert('accounts', {'name': 'Gold', 'grp': 'Savings', 'is_investment': 1, 'initial': 0, 'hidden': 0, 'sort': 0});
    await v1.insert('accounts', {'name': 'Cash', 'grp': 'Cash', 'is_investment': 0, 'initial': 0, 'hidden': 0, 'sort': 1});
    await v1.setVersion(1);
    await v1.close();

    final db = await AppDatabase.open(path: path, factory: databaseFactoryFfiNoIsolate);
    final accounts = {for (final a in await db.accounts()) a.name: a};
    expect(accounts['Gold']!.group, 'Investments');
    expect(accounts['Gold']!.isInvestment, isTrue);
    expect(accounts['Cash']!.isInvestment, isFalse);
    await db.close();
    await dir.delete(recursive: true);
  });

  group('manual month closing', () {
    setUp(() => monthCloses = [DateTime(2026, 10, 5), DateTime(2026, 10, 30)]);
    tearDown(() => monthCloses = const []);

    test('months run between closing dates and can differ in length', () {
      final oct = Period.of(PeriodKind.monthly, DateTime(2026, 10, 20));
      expect(oct.start, DateTime(2026, 10, 5));
      expect(oct.end, DateTime(2026, 10, 30));
      expect(oct.days, 25);
      expect(oct.label, 'Oct 2026');
      expect(oct.range, '5 Oct – 29 Oct · 25 days');
      expect(oct.isOpen, isFalse);
      expect(oct.hasNext, isTrue);
    });

    test('the month after the last close stays open', () {
      final open = Period.of(PeriodKind.monthly, DateTime(2026, 11, 20));
      expect(open.start, DateTime(2026, 10, 30));
      expect(open.isOpen, isTrue);
      expect(open.hasNext, isFalse);
      expect(open.label, 'Nov 2026'); // named after where most of it falls
      expect(open.contains(DateTime(2027, 1, 1)), isTrue);
      expect(open.step(1), open);
      expect(open.range, startsWith('Since 30 Oct'));
    });

    test('stepping walks closed months, then start-day months before them', () {
      var p = Period.of(PeriodKind.monthly, DateTime(2026, 11, 1));
      p = p.step(-1);
      expect(p.start, DateTime(2026, 10, 5));
      // 1-4 Oct is too short to stand alone, so it joins September.
      p = p.step(-1);
      expect(p.start, DateTime(2026, 9, 1));
      expect(p.end, DateTime(2026, 10, 5));
      expect(p.label, 'Sep 2026');
      p = p.step(-1);
      expect(p.start, DateTime(2026, 8, 1));
      expect(p.end, DateTime(2026, 9, 1));
      expect(p.step(2).start, DateTime(2026, 10, 5));
      expect(Period.of(PeriodKind.monthly, DateTime(2026, 10, 2)).start, DateTime(2026, 9, 1));
    });

    test('calendar months ignore closing dates', () {
      final cal = Period.of(PeriodKind.monthly, DateTime(2026, 10, 20), startDay: 1);
      expect(cal.start, DateTime(2026, 10, 1));
      expect(cal.end, DateTime(2026, 11, 1));
      expect(cal.step(1).start, DateTime(2026, 11, 1));
      expect(cal.range, isNull);
    });

    test('refreshed picks up a new close', () {
      final before = Period.of(PeriodKind.monthly, DateTime(2026, 11, 20));
      monthCloses = [...monthCloses, DateTime(2026, 11, 28)];
      final after = before.refreshed();
      expect(after.start, DateTime(2026, 10, 30));
      expect(after.end, DateTime(2026, 11, 28));
      expect(after.isOpen, isFalse);
    });
  });

  test('closing dates are stored, survive a replace-all import, and are in backups', () async {
    final db = await memoryDb();
    await db.addMonthClose(DateTime(2026, 10, 5, 13, 30));
    await db.addMonthClose(DateTime(2026, 11, 4));
    expect(await db.monthCloses(), [DateTime(2026, 10, 5), DateTime(2026, 11, 4)]);
    await db.removeMonthClose(DateTime(2026, 11, 4));
    expect(await db.monthCloses(), [DateTime(2026, 10, 5)]);

    await db.wipe();
    expect(await db.monthCloses(), [DateTime(2026, 10, 5)]);

    final dump = jsonDecode(jsonEncode(await db.exportData())) as Map<String, Object?>;
    final other = await memoryDb();
    await other.importData(dump);
    expect(await other.monthCloses(), [DateTime(2026, 10, 5)]);
    await other.close();
    await db.close();
  });

  test('deleting an account keeps earlier transactions and removes this month\'s', () async {
    final db = await memoryDb();
    await applyMoneyManagerImport(db, parseMoneyManagerExport(fixture), replaceExisting: true);
    final stocks = (await db.accounts()).firstWhere((a) => a.name == 'Stocks');
    // Stocks: 6 Sep in, 9 Oct out, 15 Oct in. Pretend this month began 10 Oct.
    final from = DateTime(2026, 10, 10);
    final counts = await db.accountTxnCounts(stocks.id!, from);
    expect(counts.kept, 2);
    expect(counts.removed, 1);

    await db.deleteAccount(stocks.id!, from: from);
    final after = (await db.accounts()).firstWhere((a) => a.id == stocks.id);
    expect(after.deleted, isTrue);
    final left = (await db.allTxns()).where((t) => t.accountId == stocks.id || t.toAccountId == stocks.id);
    expect(left.map((t) => t.date.day).toSet(), {6, 9});
    expect((await db.allTxns()).length, 7);

    // Kept in backups, and can be restored.
    final dump = jsonDecode(jsonEncode(await db.exportData())) as Map<String, Object?>;
    final saved = (dump['accounts'] as List).cast<Map>().firstWhere((a) => a['name'] == 'Stocks');
    expect(saved['deleted'], 1);

    await db.restoreAccount(stocks.id!);
    expect((await db.accounts()).firstWhere((a) => a.id == stocks.id).deleted, isFalse);
    await db.close();
  });

  test('a year\'s months follow closing dates', () {
    monthCloses = [DateTime(2026, 10, 5), DateTime(2026, 11, 4), DateTime(2026, 12, 4)];
    addTearDown(() => monthCloses = const []);
    final months = monthsOfYear(2026);
    expect(months.map((m) => m.label).toSet(), hasLength(12));
    expect(months.first.start, DateTime(2026, 12, 4)); // December, still open
    expect(months[1].start, DateTime(2026, 11, 4));
    expect(months[1].end, DateTime(2026, 12, 4)); // 1-3 Dec belong to November
    expect(months[2].start, DateTime(2026, 10, 5));
    expect(months[3].start, DateTime(2026, 9, 1)); // 1-4 Oct joined September
    expect(months.last.start, DateTime(2026, 1, 1));
    expect(monthsOfYear(2025).first.start, DateTime(2025, 12, 1));
  });

  test('deleting a category keeps it on its transactions', () async {
    final db = await memoryDb();
    await applyMoneyManagerImport(db, parseMoneyManagerExport(fixture), replaceExisting: true);
    final food = (await db.categories()).firstWhere((c) => c.name == 'Food🍔');
    final before = (await db.allTxns()).where((t) => t.categoryId != null).length;

    await db.deleteCategory(food.id!);
    final cats = {for (final c in await db.categories()) c.name: c};
    expect(cats['Food🍔']!.deleted, isTrue);
    expect(cats['Lunch']!.deleted, isTrue); // subcategory goes with it
    expect((await db.allTxns()).where((t) => t.categoryId != null).length, before);

    await db.restoreCategory(food.id!);
    expect((await db.categories()).where((c) => c.deleted), isEmpty);
    await db.close();
  });

  test('money shows paisa only when there are any', () {
    expect(formatMoney(7000000), 'Rs 70,000');
    expect(formatMoney(247050), 'Rs 2,470.50');
    expect(formatMoney(-500000, showSign: true), '-Rs 5,000');
    expect(formatMoney(0), 'Rs 0');
  });

  test('categoryTotals rolls subcategories into parents', () {
    const food = Category(id: 1, name: 'Food', type: TxnType.expense);
    const lunch = Category(id: 2, name: 'Lunch', type: TxnType.expense, parentId: 1);
    final txns = [
      Txn(type: TxnType.expense, date: DateTime(2026), amount: 100, accountId: 1, categoryId: 1),
      Txn(type: TxnType.expense, date: DateTime(2026), amount: 50, accountId: 1, categoryId: 2),
      Txn(type: TxnType.expense, date: DateTime(2026), amount: 30, accountId: 1),
    ];
    final r = categoryTotals(txns, TxnType.expense, {1: food, 2: lunch});
    expect(r.first.category?.name, 'Food');
    expect(r.first.amount, 150);
    expect(r.last.category, isNull);
  });

  test('period stepping', () {
    final p = Period.of(PeriodKind.monthly, DateTime(2026, 12, 15));
    expect(p.step(1).start, DateTime(2027, 1));
    expect(Period.of(PeriodKind.weekly, DateTime(2026, 10, 18)).start, DateTime(2026, 10, 12));
  });

  test('custom month start day', () {
    monthStartDay = 5;
    addTearDown(() => monthStartDay = 1);
    final p = Period.of(PeriodKind.monthly, DateTime(2026, 10, 3));
    expect(p.start, DateTime(2026, 9, 5));
    expect(p.end, DateTime(2026, 10, 5));
    expect(p.step(1).start, DateTime(2026, 10, 5));
    expect(p.step(-1).start, DateTime(2026, 8, 5));
    expect(p.label, 'Sep 2026');
    expect(p.range, '5 Sep – 4 Oct · 30 days');
    expect(Period.of(PeriodKind.monthly, DateTime(2026, 10, 3), startDay: 1).range, isNull);
    expect(Period.of(PeriodKind.monthly, DateTime(2026, 10, 3), startDay: 1).start, DateTime(2026, 10, 1));
  });
}
