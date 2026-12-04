import 'package:flutter/material.dart' show ChangeNotifier, ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../logic/money.dart';
import '../logic/period.dart' as period;
import '../services/gold_price.dart';
import 'database.dart';
import 'models.dart';

/// Holds the database plus cached accounts/categories, and notifies listeners
/// whenever data changes so screens can reload.
class AppState extends ChangeNotifier {
  AppState(this.db, this.prefs);

  final AppDatabase db;
  final SharedPreferences prefs;

  List<Account> accounts = [];
  List<Category> categories = [];
  Map<int, Account> accountById = {};
  Map<int, Category> categoryById = {};

  /// Bumped on every change; screens use it as a reload key.
  int revision = 0;

  /// Light, dark, or follow the phone's setting (the default).
  ThemeMode get themeMode => ThemeMode.values.asNameMap()[prefs.getString('theme')] ?? ThemeMode.system;

  Future<void> setThemeMode(ThemeMode mode) async {
    await prefs.setString('theme', mode.name);
    notifyListeners();
  }

  String get currency => prefs.getString('currency') ?? 'Rs';

  Future<void> setCurrency(String v) async {
    await prefs.setString('currency', v.trim());
    notifyListeners();
  }

  int get monthStartDay => prefs.getInt('month_start') ?? 1;

  Future<void> setMonthStartDay(int day) async {
    await prefs.setInt('month_start', day);
    period.monthStartDay = day;
    await changed();
  }

  /// Ends the current month: a new month starts on [day].
  Future<void> closeMonth(DateTime day) async {
    await db.addMonthClose(day);
    await changed();
  }

  /// Removes a closing date, joining the month that started on [day] onto
  /// the month before it.
  Future<void> reopenMonth(DateTime day) async {
    await db.removeMonthClose(day);
    await changed();
  }

  /// Moves a closing date, e.g. when salary came a day later.
  Future<void> moveMonthClose(DateTime from, DateTime to) async {
    await db.removeMonthClose(from);
    await db.addMonthClose(to);
    await changed();
  }

  String money(int minor, {bool showSign = false}) =>
      formatMoney(minor, symbol: currency, showSign: showSign);

  Future<void> load() async {
    period.monthStartDay = monthStartDay;
    period.monthCloses = await db.monthCloses();
    accounts = await db.accounts();
    categories = await db.categories();
    accountById = {for (final a in accounts) a.id!: a};
    categoryById = {for (final c in categories) c.id!: c};
  }

  /// Call after any write so caches refresh and screens rebuild.
  Future<void> changed() async {
    await load();
    revision++;
    notifyListeners();
  }

  /// Top-level categories to pick or list; deleted ones only on request.
  List<Category> topCategories(TxnType type, {bool includeDeleted = false}) => categories
      .where((c) => c.type == type && c.parentId == null && (includeDeleted || !c.deleted))
      .toList();

  List<Category> subcategories(int parentId, {bool includeDeleted = false}) =>
      categories.where((c) => c.parentId == parentId && (includeDeleted || !c.deleted)).toList();

  bool isDeletedCategory(int? id) => categoryById[id]?.deleted ?? false;

  String categoryLabel(int? id) {
    final c = categoryById[id];
    if (c == null) return 'Uncategorized';
    final parent = categoryById[c.parentId];
    return parent == null ? c.name : '${parent.name} / ${c.name}';
  }

  String accountName(int? id) => accountById[id]?.name ?? '—';

  late final gold = GoldPrices(prefs);

  /// The gold rate in use (paisa per tola), or null if none is known yet.
  GoldRate? get goldRate => gold.rate;

  /// Fetches the world gold price ([force]: even if the stored one is fresh).
  Future<void> refreshGold({bool force = false}) async {
    if (force) {
      await gold.refresh();
    } else if (!await gold.refreshIfStale()) {
      return;
    }
    notifyListeners();
  }

  /// Sets the user's own rate per tola, or clears it with null.
  Future<void> setMyGoldRate(int? paisaPerTola) async {
    await gold.setMyRate(paisaPerTola);
    notifyListeners();
  }

  /// What an account is worth now: for gold accounts, the gold it holds at
  /// the current rate (or what was paid if no rate is known); otherwise its
  /// balance.
  int worth(Account a, Map<int, int> balances, Map<int, double> goldTola) {
    final rate = goldRate;
    // Whole rupees: the value is an estimate anyway.
    if (a.isGold && rate != null) return ((goldTola[a.id] ?? 0) * rate.perTola / 100).round() * 100;
    return balances[a.id] ?? 0;
  }

  /// Accounts that haven't been deleted: the ones to list, total and pick.
  List<Account> get activeAccounts => accounts.where((a) => !a.deleted).toList();

  bool isDeletedAccount(int? id) => accountById[id]?.deleted ?? false;
}
