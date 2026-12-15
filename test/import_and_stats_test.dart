import 'dart:convert';
import 'dart:io';

import 'package:cashbook/data/app_state.dart';
import 'package:cashbook/services/gold_price.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
    await v1.execute(
        "CREATE TABLE txns(id INTEGER PRIMARY KEY, type INTEGER, date INTEGER, amount INTEGER, account_id INTEGER, to_account_id INTEGER, category_id INTEGER, note TEXT, description TEXT)");
    await v1.execute('CREATE TABLE budgets(category_id INTEGER PRIMARY KEY, amount INTEGER NOT NULL)');
    await v1.insert('categories', {'id': 1, 'name': 'Food', 'type': 1, 'sort': 0});
    await v1.insert('budgets', {'category_id': 1, 'amount': 1000000});
    await v1.insert('accounts', {'name': 'Gold', 'grp': 'Savings', 'is_investment': 1, 'initial': 0, 'hidden': 0, 'sort': 0});
    await v1.insert('accounts', {'name': 'Cash', 'grp': 'Cash', 'is_investment': 0, 'initial': 0, 'hidden': 0, 'sort': 1});
    await v1.setVersion(1);
    await v1.close();

    final db = await AppDatabase.open(path: path, factory: databaseFactoryFfiNoIsolate);
    final accounts = {for (final a in await db.accounts()) a.name: a};
    expect(accounts['Gold']!.group, 'Investments');
    expect(accounts['Gold']!.isInvestment, isTrue);
    expect(accounts['Cash']!.isInvestment, isFalse);
    // The old, undated budget applies from this month on, not before.
    final thisMonth = Period.of(PeriodKind.monthly, DateTime.now());
    expect(await db.budgets(thisMonth), {1: 1000000});
    expect(await db.budgets(thisMonth.step(-1)), isEmpty);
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

    await db.deleteCategory(food.id!, from: DateTime(2026, 12, 4));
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

  group('gold', () {
    test('world price converts to rupees per tola', () {
      // Prices seen on 4 Dec 2026: USD 3655.57 per troy ounce, PKR 276.32 per USD.
      expect(tolaPriceFromWorld(3655.570068, 276.32362), 37879500);
    });

    test('fetches and stores the world price; my rate overrides it', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final client = MockClient((req) async {
        if (req.url.host == 'api.gold-api.com') {
          return http.Response('{"currency":"USD","name":"Gold","price":3655.570068,"symbol":"XAU"}', 200);
        }
        return http.Response('{"result":"success","base_code":"USD","rates":{"PKR":276.32362}}', 200);
      });
      final gold = GoldPrices(prefs, client: client);
      expect(gold.rate, isNull);
      await gold.refresh();
      expect(gold.rate!.perTola, 37879500);
      expect(gold.rate!.mine, isFalse);
      expect(gold.isStale, isFalse);

      await gold.setMyRate(40000000);
      expect(gold.rate!.perTola, 40000000);
      expect(gold.rate!.mine, isTrue);
      await gold.setMyRate(null);
      expect(gold.rate!.mine, isFalse);
    });

    test('a bad response is rejected and keeps the old price', () async {
      SharedPreferences.setMockInitialValues({'gold_world_rate': 123, 'gold_world_at': 0});
      final prefs = await SharedPreferences.getInstance();
      final gold = GoldPrices(prefs, client: MockClient((_) async => http.Response('oops', 500)));
      expect(await gold.refreshIfStale(), isFalse);
      expect(gold.rate!.perTola, 123);
    });

    test('tola held = bought minus sold, valued at the rate', () async {
      final db = await memoryDb();
      final cash = await db.saveAccount(const Account(name: 'Main'));
      final goldId = await db.saveAccount(const Account(name: 'My gold', group: 'Investments', holdsGold: true));
      await db.saveTxn(Txn(type: TxnType.transfer, date: DateTime(2026, 12, 1), amount: 90000000,
          accountId: cash, toAccountId: goldId, goldTola: 2.5));
      await db.saveTxn(Txn(type: TxnType.transfer, date: DateTime(2026, 12, 2), amount: 20000000,
          accountId: goldId, toAccountId: cash, goldTola: 0.5));
      final tola = await db.goldTola();
      expect(tola[goldId], closeTo(2.0, 1e-9));
      final acc = (await db.accounts()).firstWhere((a) => a.id == goldId);
      expect(acc.isGold && acc.isInvestment, isTrue);

      SharedPreferences.setMockInitialValues({'gold_my_rate': 40000000, 'gold_my_at': 0});
      final state = AppState(db, await SharedPreferences.getInstance());
      expect(state.worth(acc, await db.balances(), tola), 80000000); // 2 tola x Rs 400,000
      await db.close();
    });
  });

  test('accounts in the old Gold group move into Investments when a v6 backup is restored', () async {
    final db = await memoryDb();
    final dump = jsonDecode(jsonEncode(await db.exportData())) as Map<String, Object?>;
    (dump['accounts'] as List).add({'id': 99, 'name': 'Gold', 'grp': 'Gold', 'initial': 0, 'hidden': 0, 'sort': 9, 'deleted': 0});
    await db.importData(dump);
    final gold = (await db.accounts()).firstWhere((a) => a.id == 99);
    expect(gold.group, 'Investments');
    expect(gold.isGold, isTrue);
    await db.close();
  });

  test('gold already owned adds to tola and cost, and is backed up', () async {
    final db = await memoryDb();
    final cash = await db.saveAccount(const Account(name: 'Main'));
    final g = await db.saveAccount(const Account(name: 'Gold', group: 'Investments', holdsGold: true));
    await db.saveTxn(Txn(type: TxnType.transfer, date: DateTime(2026, 12, 2), amount: 38000000,
        accountId: cash, toAccountId: g, goldTola: 1));
    await db.saveGoldHolding(GoldHolding(accountId: g, date: DateTime(2026, 12, 4), tola: 3, cost: 113600000, estimated: true, note: 'jewellery'));
    expect((await db.goldTola())[g], closeTo(4, 1e-9));
    expect((await db.goldHoldingCosts())[g], 113600000);
    // No money moved: other balances are untouched.
    expect((await db.balances())[cash], -38000000);

    final dump = jsonDecode(jsonEncode(await db.exportData())) as Map<String, Object?>;
    expect((dump['gold_holdings'] as List).single['note'], 'jewellery');
    await db.deleteGoldHolding((await db.goldHoldings(g)).single.id!);
    expect((await db.goldTola())[g], closeTo(1, 1e-9));
    await db.close();
  });

  test('net invested: money into investments minus money taken out', () async {
    final db = await memoryDb();
    await applyMoneyManagerImport(db, parseMoneyManagerExport(fixture), replaceExisting: true);
    final accounts = {for (final a in await db.accounts()) a.id!: a};
    final oct = await db.txnsBetween(DateTime(2026, 10, 1), DateTime(2026, 11, 1));
    expect(netInvested(oct, accounts), 9000000);
    await db.close();
  });

  test('a budget applies from the month it is set, onwards', () async {
    final db = await memoryDb();
    final food = (await db.categories()).firstWhere((c) => c.name == 'Food').id!;
    final nov = Period.custom(DateTime(2026, 11, 5), DateTime(2026, 12, 3));
    final dec = Period.custom(DateTime(2026, 12, 4), DateTime(2027, 1, 3));
    final jan = Period.custom(DateTime(2027, 1, 4), DateTime(2027, 2, 3));
    final mar = Period.custom(DateTime(2027, 3, 4), DateTime(2027, 4, 3));

    await db.setBudget(food, 1000000, from: dec.start);
    expect(await db.budgets(nov), isEmpty);
    expect(await db.budgets(dec), {food: 1000000});
    expect(await db.budgets(mar), {food: 1000000});

    await db.setBudget(food, 1500000, from: jan.start); // changed in January
    expect(await db.budgets(dec), {food: 1000000});
    expect(await db.budgets(jan), {food: 1500000});

    await db.setBudget(food, null, from: mar.start); // removed in March
    expect(await db.budgets(jan), {food: 1500000});
    expect(await db.budgets(mar), isEmpty);
    await db.close();
  });

  test('budgets in a backup from before dated budgets apply from the current month', () async {
    final db = await memoryDb();
    final food = (await db.categories()).firstWhere((c) => c.name == 'Food').id!;
    final dump = jsonDecode(jsonEncode(await db.exportData())) as Map<String, Object?>;
    dump.remove('budget_versions');
    final close = DateTime.now().subtract(const Duration(days: 3));
    final closeDay = DateTime(close.year, close.month, close.day);
    dump['budgets'] = [
      {'category_id': food, 'amount': 500000},
    ];
    dump['month_closes'] = [
      {'day': closeDay.millisecondsSinceEpoch},
    ];
    await db.importData(dump);
    final rows = (jsonDecode(jsonEncode(await db.exportData())) as Map)['budget_versions'] as List;
    expect(rows.single['start'], closeDay.millisecondsSinceEpoch);
    expect(rows.single['amount'], 500000);
    await db.close();
  });

  test('deleting a category in January keeps its December budget', () async {
    final db = await memoryDb();
    final cats = {for (final c in await db.categories()) c.name: c.id!};
    final dec = Period.custom(DateTime(2026, 12, 4), DateTime(2027, 1, 3));
    final jan = Period.custom(DateTime(2027, 1, 4), DateTime(2027, 2, 3));
    await db.setBudget(cats['Food']!, 1000000, from: dec.start);
    await db.deleteCategory(cats['Food']!, from: jan.start);
    expect(await db.budgets(dec), {cats['Food']!: 1000000});
    expect(await db.budgets(jan), isEmpty);
    // A category that never had a budget doesn't get one.
    await db.deleteCategory(cats['Bills']!, from: jan.start);
    expect((jsonDecode(jsonEncode(await db.exportData())) as Map)['budget_versions'], hasLength(2));
    await db.close();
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
