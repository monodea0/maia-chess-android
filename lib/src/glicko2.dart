part of '../main.dart';

const double _glicko2Scale = 173.7178;
const double _glicko2DefaultRating = 1500.0;
const double _glicko2DefaultRd = 350.0;
const double _glicko2DefaultVolatility = 0.06;
const double _glicko2DefaultTau = 0.5;
const double _glicko2ConvergenceTolerance = 1e-6;

class Glicko2Rating {
  const Glicko2Rating({
    this.rating = _glicko2DefaultRating,
    this.rd = _glicko2DefaultRd,
    this.volatility = _glicko2DefaultVolatility,
  });

  final double rating;
  final double rd;
  final double volatility;

  Glicko2Rating copyWith({double? rating, double? rd, double? volatility}) {
    return Glicko2Rating(
      rating: rating ?? this.rating,
      rd: rd ?? this.rd,
      volatility: volatility ?? this.volatility,
    );
  }

  Map<String, Object?> toJson() => {
    'rating': rating,
    'rd': rd,
    'volatility': volatility,
  };

  factory Glicko2Rating.fromJson(Object? raw) {
    if (raw is! Map) return const Glicko2Rating();
    final r = raw['rating'];
    final d = raw['rd'];
    final v = raw['volatility'];
    return Glicko2Rating(
      rating: r is num && r.isFinite ? r.toDouble().clamp(100.0, 3500.0) : _glicko2DefaultRating,
      rd: d is num && d.isFinite ? d.toDouble().clamp(30.0, 350.0) : _glicko2DefaultRd,
      volatility: v is num && v.isFinite && v > 0 ? v.toDouble().clamp(0.01, 0.2) : _glicko2DefaultVolatility,
    );
  }
}

class Glicko2MatchResult {
  const Glicko2MatchResult({
    required this.opponentRating,
    required this.score, // 1.0 = win, 0.5 = draw, 0.0 = loss
    this.opponentRd = 60.0, // Maia's rating is well-established; lower RD stabilizes updates
  });

  final double opponentRating;
  final double score;
  final double opponentRd;
}

class Glicko2Engine {
  const Glicko2Engine({this.tau = _glicko2DefaultTau});

  final double tau;

  double _toMu(double rating) => (rating - _glicko2DefaultRating) / _glicko2Scale;
  double _fromMu(double mu) => mu * _glicko2Scale + _glicko2DefaultRating;
  double _toPhi(double rd) => rd / _glicko2Scale;
  double _fromPhi(double phi) => phi * _glicko2Scale;

  double _g(double phi) =>
      1.0 / sqrt(1.0 + (3.0 * phi * phi) / (pi * pi));

  double _e(double mu, double muJ, double phiJ) =>
      1.0 / (1.0 + exp(-_g(phiJ) * (mu - muJ)));

  /// Updates [current] across one or more [results] in a rating period.
  /// If [results] is empty, only RD increases over an inactive rating period.
  Glicko2Rating update(
    Glicko2Rating current,
    List<Glicko2MatchResult> results,
  ) {
    final mu = _toMu(current.rating);
    final phi = _toPhi(current.rd);
    var sigma = current.volatility;

    if (results.isEmpty) {
      final phiStar = sqrt(phi * phi + sigma * sigma);
      return Glicko2Rating(
        rating: _fromMu(mu),
        rd: _fromPhi(phiStar).clamp(30.0, 350.0),
        volatility: sigma,
      );
    }

    var vInv = 0.0;
    var deltaSum = 0.0;
    for (final match in results) {
      final muJ = _toMu(match.opponentRating);
      final phiJ = _toPhi(match.opponentRd);
      final gPhiJ = _g(phiJ);
      final eVal = _e(mu, muJ, phiJ);
      vInv += gPhiJ * gPhiJ * eVal * (1.0 - eVal);
      deltaSum += gPhiJ * (match.score - eVal);
    }
    final v = 1.0 / vInv;
    final delta = v * deltaSum;

    // Illinois algorithm to find new volatility sigma'
    final a = log(sigma * sigma);
    double f(double x) {
      final ex = exp(x);
      final phiSq = phi * phi;
      final num1 = ex * (delta * delta - phiSq - v - ex);
      final den1 = 2.0 * pow(phiSq + v + ex, 2);
      final num2 = x - a;
      final den2 = tau * tau;
      return num1 / den1 - num2 / den2;
    }

    var low = a;
    double high;
    if (delta * delta > phi * phi + v) {
      high = log(delta * delta - phi * phi - v);
    } else {
      var k = 1;
      while (f(a - k * tau) < 0) {
        k++;
      }
      high = a - k * tau;
    }

    var fLow = f(low);
    var fHigh = f(high);
    while ((high - low).abs() > _glicko2ConvergenceTolerance) {
      final mid = low + (low - high) * fLow / (fHigh - fLow);
      final fMid = f(mid);
      if (fMid * fHigh <= 0) {
        low = high;
        fLow = fHigh;
      } else {
        fLow = fLow / 2.0;
      }
      high = mid;
      fHigh = fMid;
    }

    final newSigma = exp(low / 2.0);
    final phiStar = sqrt(phi * phi + newSigma * newSigma);
    final newPhi = 1.0 / sqrt(1.0 / (phiStar * phiStar) + 1.0 / v);
    var newMu = mu;
    for (final match in results) {
      final muJ = _toMu(match.opponentRating);
      final phiJ = _toPhi(match.opponentRd);
      newMu += newPhi * newPhi * _g(phiJ) * (match.score - _e(mu, muJ, phiJ));
    }

    return Glicko2Rating(
      rating: _fromMu(newMu).clamp(100.0, 3500.0),
      rd: _fromPhi(newPhi).clamp(30.0, 350.0),
      volatility: newSigma.clamp(0.01, 0.2),
    );
  }
}
