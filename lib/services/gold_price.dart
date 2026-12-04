import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const gramsPerTola = 11.6638038;
const gramsPerTroyOunce = 31.1034768;

/// Rupees per tola of 24k gold (in paisa, rounded to whole rupees), from a
/// USD-per-troy-ounce price and a PKR-per-USD exchange rate.
int tolaPriceFromWorld(double usdPerOunce, double pkrPerUsd) =>
    (usdPerOunce * pkrPerUsd / gramsPerTroyOunce * gramsPerTola).round() * 100;

/// The gold rate in use, per tola, and where it came from.
class GoldRate {
  /// Paisa per tola.
  final int perTola;

  /// True when the user typed it in; false for the world price.
  final bool mine;
  final DateTime at;

  const GoldRate(this.perTola, this.mine, this.at);
}

/// Fetches and remembers the gold rate. The user's own rate, when set, is
/// used instead of the world price until they clear it.
class GoldPrices {
  GoldPrices(this.prefs, {http.Client? client}) : _client = client ?? http.Client();

  final SharedPreferences prefs;
  final http.Client _client;

  static const _staleAfter = Duration(hours: 6);

  GoldRate? get rate {
    final mine = prefs.getInt('gold_my_rate');
    if (mine != null) {
      return GoldRate(mine, true, DateTime.fromMillisecondsSinceEpoch(prefs.getInt('gold_my_at') ?? 0));
    }
    final world = prefs.getInt('gold_world_rate');
    if (world == null) return null;
    return GoldRate(world, false, DateTime.fromMillisecondsSinceEpoch(prefs.getInt('gold_world_at') ?? 0));
  }

  /// The last world price fetched, even while the user's own rate is in use.
  int? get worldRate => prefs.getInt('gold_world_rate');

  Future<void> setMyRate(int? paisaPerTola) async {
    if (paisaPerTola == null) {
      await prefs.remove('gold_my_rate');
      await prefs.remove('gold_my_at');
    } else {
      await prefs.setInt('gold_my_rate', paisaPerTola);
      await prefs.setInt('gold_my_at', DateTime.now().millisecondsSinceEpoch);
    }
  }

  bool get isStale {
    final at = prefs.getInt('gold_world_at');
    return at == null || DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at)) > _staleAfter;
  }

  /// Fetches the world gold price (USD per troy ounce, from gold-api.com) and
  /// the USD to PKR rate (from open.er-api.com), and stores the price per
  /// tola. Throws if either can't be fetched.
  Future<int> refresh() async {
    Future<Map<String, Object?>> get(String url) async {
      final r = await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw Exception('$url returned ${r.statusCode}');
      return jsonDecode(r.body) as Map<String, Object?>;
    }

    final gold = await get('https://api.gold-api.com/price/XAU');
    final fx = await get('https://open.er-api.com/v6/latest/USD');
    final usdPerOunce = (gold['price'] as num?)?.toDouble();
    final pkr = ((fx['rates'] as Map?)?['PKR'] as num?)?.toDouble();
    if (gold['currency'] != 'USD' || usdPerOunce == null || pkr == null) {
      throw const FormatException('Unexpected gold price or exchange rate response');
    }
    final perTola = tolaPriceFromWorld(usdPerOunce, pkr);
    await prefs.setInt('gold_world_rate', perTola);
    await prefs.setInt('gold_world_at', DateTime.now().millisecondsSinceEpoch);
    return perTola;
  }

  /// Refreshes in the background when the stored price is old. Failures are
  /// ignored; the last known price stays in use.
  Future<bool> refreshIfStale() async {
    if (!isStale) return false;
    try {
      await refresh();
      return true;
    } catch (_) {
      return false;
    }
  }
}
