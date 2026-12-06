part of '../main.dart';

/// Standard Mark Glickman Glicko-2 rating system implementation.
class Glicko2Rating {
  const Glicko2Rating({
    this.rating = 1500.0,
    this.rd = 350.0,
    this.volatility = 0.06,
    this.gamesPlayed = 0,
    this.wins = 0,
    this.losses = 0,
    this.draws = 0,
    this.lastDelta = 0.0,
    this.history = const [1500],
  });

  static const double _scale = 173.7178;
  static const double _tau = 0.5; // System constant constraining volatility changes.
  static const double _epsilon = 1e-6;
  static const int maxHistoryLength = 50;

  final double rating;
  final double rd;
  final double volatility;
  final int gamesPlayed;
  final int wins;
  final int losses;
  final int draws;
  final double lastDelta;
  final List<int> history;

  int get displayRating => rating.round();
  int get displayRd => rd.round();
  int get lastDeltaRounded => lastDelta.round();
  int get peakRating =>
      history.isEmpty ? displayRating : history.reduce(max);

  /// Matched Maia Elo clamped to the app's supported rating bounds.
  int get matchedMaiaElo => normalizeMaiaRating(displayRating);

  Map<String, Object> toJson() => {
    'version': 1,
    'rating': rating,
    'rd': rd,
    'volatility': volatility,
    'gamesPlayed': gamesPlayed,
    'wins': wins,
    'losses': losses,
    'draws': draws,
    'lastDelta': lastDelta,
    'history': history,
  };

  static Glicko2Rating? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final r = raw['rating'];
    final rdVal = raw['rd'];
    final vol = raw['volatility'];
    if (r is! num || !r.isFinite || r < 100 || r > 4000) return null;
    if (rdVal is! num || !rdVal.isFinite || rdVal < 30 || rdVal > 500) {
      return null;
    }
    if (vol is! num || !vol.isFinite || vol <= 0 || vol > 1.0) return null;

    int nonNegInt(Object? v, int fallback) =>
        v is int && v >= 0 ? v : fallback;

    final delta = raw['lastDelta'];
    final ratingRounded = r.round();
    final rawHistory = raw['history'];
    final parsedHistory = <int>[];
    if (rawHistory is List) {
      for (final item in rawHistory) {
        if (item is int && item >= 100 && item <= 4000) {
          parsedHistory.add(item);
        }
      }
    }
    if (parsedHistory.isEmpty) {
      parsedHistory.addAll(ratingRounded == 1500 ? [1500] : [1500, ratingRounded]);
    }
    final trimmedHistory = parsedHistory.length > maxHistoryLength
        ? parsedHistory.sublist(parsedHistory.length - maxHistoryLength)
        : parsedHistory;

    return Glicko2Rating(
      rating: r.toDouble(),
      rd: rdVal.toDouble(),
      volatility: vol.toDouble(),
      gamesPlayed: nonNegInt(raw['gamesPlayed'], 0),
      wins: nonNegInt(raw['wins'], 0),
      losses: nonNegInt(raw['losses'], 0),
      draws: nonNegInt(raw['draws'], 0),
      lastDelta: delta is num && delta.isFinite ? delta.toDouble() : 0.0,
      history: List.unmodifiable(trimmedHistory),
    );
  }

  /// Updates this rating against one or more rated opponents in a rating period.
  /// [outcomes] maps each opponent's rating to score: 1.0 = win, 0.5 = draw, 0.0 = loss.
  Glicko2Rating updatePeriod(List<({double rating, double rd, double score})> games) {
    final mu = (rating - 1500.0) / _scale;
    final phi = max(30.0 / _scale, rd / _scale);
    final sigma = volatility;

    if (games.isEmpty) {
      // Inactive period: RD increases to sqrt(phi^2 + sigma^2).
      final phiStar = sqrt(phi * phi + sigma * sigma);
      return copyWith(
        rd: (phiStar * _scale).clamp(30.0, 350.0),
        lastDelta: 0.0,
      );
    }

    double g(double oppPhi) =>
        1.0 / sqrt(1.0 + (3.0 * oppPhi * oppPhi) / (pi * pi));

    double e(double oppMu, double oppPhi) =>
        1.0 / (1.0 + exp(-g(oppPhi) * (mu - oppMu)));

    var vInv = 0.0;
    var deltaSum = 0.0;
    for (final opp in games) {
      final oppMu = (opp.rating - 1500.0) / _scale;
      final oppPhi = max(30.0 / _scale, opp.rd / _scale);
      final gVal = g(oppPhi);
      final eVal = e(oppMu, oppPhi);
      vInv += gVal * gVal * eVal * (1.0 - eVal);
      deltaSum += gVal * (opp.score - eVal);
    }

    final v = 1.0 / vInv;
    final delta = v * deltaSum;

    // Illinois algorithm to solve for new volatility sigma'.
    double f(double x) {
      final ex = exp(x);
      final phiSq = phi * phi;
      final numPart = ex * (delta * delta - phiSq - v - ex);
      final denPart = 2.0 * pow(phiSq + v + ex, 2);
      return (numPart / denPart) - ((x - log(sigma * sigma)) / (_tau * _tau));
    }

    var a = log(sigma * sigma);
    double b;
    if (delta * delta > phi * phi + v) {
      b = log(delta * delta - phi * phi - v);
    } else {
      var k = 1.0;
      while (f(a - k * _tau) < 0) {
        k += 1.0;
      }
      b = a - k * _tau;
    }

    var fA = f(a);
    var fB = f(b);
    while ((b - a).abs() > _epsilon) {
      final c = a + (a - b) * fA / (fB - fA);
      final fC = f(c);
      if (fC * fB <= 0) {
        a = b;
        fA = fB;
      } else {
        fA = fA / 2.0;
      }
      b = c;
      fB = fC;
    }

    final newSigma = exp(a / 2.0);
    final phiStar = sqrt(phi * phi + newSigma * newSigma);
    final newPhi = 1.0 / sqrt((1.0 / (phiStar * phiStar)) + (1.0 / v));

    var muDeltaSum = 0.0;
    for (final opp in games) {
      final oppMu = (opp.rating - 1500.0) / _scale;
      final oppPhi = max(30.0 / _scale, opp.rd / _scale);
      muDeltaSum += g(oppPhi) * (opp.score - e(oppMu, oppPhi));
    }

    final newMu = mu + newPhi * newPhi * muDeltaSum;
    final newRating = (1500.0 + _scale * newMu).clamp(100.0, 4000.0);
    final newRd = (_scale * newPhi).clamp(30.0, 350.0);

    var w = wins;
    var l = losses;
    var d = draws;
    final nextHistory = List<int>.of(history);
    for (final opp in games) {
      if (opp.score >= 0.99) {
        w++;
      } else if (opp.score <= 0.01) {
        l++;
      } else {
        d++;
      }
    }
    nextHistory.add(newRating.round());
    final trimmedHistory = nextHistory.length > maxHistoryLength
        ? nextHistory.sublist(nextHistory.length - maxHistoryLength)
        : nextHistory;

    return Glicko2Rating(
      rating: newRating,
      rd: newRd,
      volatility: newSigma,
      gamesPlayed: gamesPlayed + games.length,
      wins: w,
      losses: l,
      draws: d,
      lastDelta: newRating - rating,
      history: List.unmodifiable(trimmedHistory),
    );
  }

  Glicko2Rating copyWith({
    double? rating,
    double? rd,
    double? volatility,
    int? gamesPlayed,
    int? wins,
    int? losses,
    int? draws,
    double? lastDelta,
    List<int>? history,
  }) => Glicko2Rating(
    rating: rating ?? this.rating,
    rd: rd ?? this.rd,
    volatility: volatility ?? this.volatility,
    gamesPlayed: gamesPlayed ?? this.gamesPlayed,
    wins: wins ?? this.wins,
    losses: losses ?? this.losses,
    draws: draws ?? this.draws,
    lastDelta: lastDelta ?? this.lastDelta,
    history: history ?? this.history,
  );
}

class Glicko2LadderStore {
  static const _ratingKey = 'glicko2_ladder_rating_v1';
  static const _ladderModeKey = 'glicko2_ladder_mode_v1';

  static Future<bool> isLadderModeEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_ladderModeKey) ?? false;
  }

  static Future<void> setLadderModeEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_ladderModeKey, enabled);
  }

  static Future<Glicko2Rating> loadRating() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_ratingKey);
    if (raw == null || raw.isEmpty) return const Glicko2Rating();
    try {
      final decoded = jsonDecode(raw);
      return Glicko2Rating.fromJson(decoded) ?? const Glicko2Rating();
    } catch (error, stack) {
      unawaited(AppDiagnostics.record('glicko2-load', error, stack));
      return const Glicko2Rating();
    }
  }

  static Future<void> saveRating(Glicko2Rating rating) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_ratingKey, jsonEncode(rating.toJson()));
  }

  /// Records a completed game against Maia.
  /// [score]: 1.0 for player win, 0.5 for draw, 0.0 for player loss.
  /// [opponentElo]: Maia's rating in that match (treated with a fixed bot RD of 50).
  static Future<Glicko2Rating> recordMatchResult({
    required int opponentElo,
    required double score,
  }) async {
    final current = await loadRating();
    final updated = current.updatePeriod([
      (rating: opponentElo.toDouble(), rd: 50.0, score: score),
    ]);
    await saveRating(updated);
    return updated;
  }
}
