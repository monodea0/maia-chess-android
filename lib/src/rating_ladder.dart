part of '../main.dart';

const String _ladderEnabledPrefKey = 'glicko2LadderEnabledV1';
const String _ladderStatePrefKey = 'glicko2LadderStateV1';
const int _maxLadderHistoryPoints = 120;

class RatingHistoryPoint {
  const RatingHistoryPoint({
    required this.timestampMs,
    required this.rating,
    required this.rd,
    required this.opponentElo,
    required this.outcomeChar, // 'W', 'D', 'L'
  });

  final int timestampMs;
  final double rating;
  final double rd;
  final int opponentElo;
  final String outcomeChar;

  Map<String, Object?> toJson() => {
    't': timestampMs,
    'r': rating,
    'd': rd,
    'o': opponentElo,
    'c': outcomeChar,
  };

  factory RatingHistoryPoint.fromJson(Object? raw) {
    if (raw is! Map) {
      return RatingHistoryPoint(
        timestampMs: 0,
        rating: _glicko2DefaultRating,
        rd: _glicko2DefaultRd,
        opponentElo: 1500,
        outcomeChar: 'D',
      );
    }
    final t = raw['t'];
    final r = raw['r'];
    final d = raw['d'];
    final o = raw['o'];
    final c = raw['c'];
    return RatingHistoryPoint(
      timestampMs: t is int ? t : 0,
      rating: r is num && r.isFinite ? r.toDouble() : _glicko2DefaultRating,
      rd: d is num && d.isFinite ? d.toDouble() : _glicko2DefaultRd,
      opponentElo: o is int ? o : 1500,
      outcomeChar: c is String && const {'W', 'D', 'L'}.contains(c) ? c : 'D',
    );
  }
}

class RatingLadderState {
  const RatingLadderState({
    required this.enabled,
    required this.current,
    required this.history,
    required this.recordedGameIds,
    this.lastDelta = 0.0,
  });

  final bool enabled;
  final Glicko2Rating current;
  final List<RatingHistoryPoint> history;
  final List<String> recordedGameIds;
  final double lastDelta;

  factory RatingLadderState.initial({bool enabled = false}) {
    const start = Glicko2Rating();
    final now = DateTime.now().millisecondsSinceEpoch;
    return RatingLadderState(
      enabled: enabled,
      current: start,
      history: [
        RatingHistoryPoint(
          timestampMs: now,
          rating: start.rating,
          rd: start.rd,
          opponentElo: 1500,
          outcomeChar: 'D',
        ),
      ],
      recordedGameIds: const [],
      lastDelta: 0.0,
    );
  }

  RatingLadderState copyWith({
    bool? enabled,
    Glicko2Rating? current,
    List<RatingHistoryPoint>? history,
    List<String>? recordedGameIds,
    double? lastDelta,
  }) {
    return RatingLadderState(
      enabled: enabled ?? this.enabled,
      current: current ?? this.current,
      history: history ?? this.history,
      recordedGameIds: recordedGameIds ?? this.recordedGameIds,
      lastDelta: lastDelta ?? this.lastDelta,
    );
  }
}

class RatingLadderStore extends ChangeNotifier {
  RatingLadderStore._();
  static final RatingLadderStore instance = RatingLadderStore._();

  final Glicko2Engine _engine = const Glicko2Engine();
  RatingLadderState _state = RatingLadderState.initial();
  bool _loaded = false;

  RatingLadderState get state => _state;
  bool get enabled => _state.enabled;
  bool get loaded => _loaded;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool(_ladderEnabledPrefKey) ?? false;
    final rawJson = prefs.getString(_ladderStatePrefKey);
    if (rawJson != null && rawJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          final current = Glicko2Rating.fromJson(decoded['current']);
          final rawHistory = decoded['history'];
          final history = rawHistory is List
              ? rawHistory.map(RatingHistoryPoint.fromJson).toList()
              : <RatingHistoryPoint>[];
          final rawIds = decoded['recordedIds'];
          final ids = rawIds is List
              ? rawIds.whereType<String>().toList()
              : <String>[];
          final delta = decoded['lastDelta'];
          _state = RatingLadderState(
            enabled: enabled,
            current: current,
            history: history.isEmpty
                ? RatingLadderState.initial(enabled: enabled).history
                : history,
            recordedGameIds: ids,
            lastDelta: delta is num && delta.isFinite ? delta.toDouble() : 0.0,
          );
          _loaded = true;
          notifyListeners();
          return;
        }
      } catch (_) {
        // Fall back to fresh state if malformed.
      }
    }
    _state = RatingLadderState.initial(enabled: enabled);
    _loaded = true;
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    await ensureLoaded();
    if (_state.enabled == value) return;
    _state = _state.copyWith(enabled: value);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_ladderEnabledPrefKey, value);
    await _persist(prefs);
  }

  /// Records a completed game if ladder mode is enabled and the game hasn't
  /// already been recorded. Returns the rating delta (e.g. +12.4 or -8.1), or
  /// null if skipped/already recorded.
  Future<double?> recordCompletedGame({
    required String gameId,
    required String result, // '1-0', '0-1', '1/2-1/2'
    required bool playerIsWhite,
    required int opponentElo,
  }) async {
    await ensureLoaded();
    if (!_state.enabled) return null;
    if (_state.recordedGameIds.contains(gameId)) return null;

    final double score;
    final String outcomeChar;
    if (result == '1/2-1/2') {
      score = 0.5;
      outcomeChar = 'D';
    } else {
      final won = (result == '1-0') == playerIsWhite;
      score = won ? 1.0 : 0.0;
      outcomeChar = won ? 'W' : 'L';
    }

    final before = _state.current.rating;
    final updated = _engine.update(
      _state.current,
      [
        Glicko2MatchResult(
          opponentRating: opponentElo.toDouble(),
          score: score,
        ),
      ],
    );
    final delta = updated.rating - before;
    final nextHistory = [
      ..._state.history,
      RatingHistoryPoint(
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        rating: updated.rating,
        rd: updated.rd,
        opponentElo: opponentElo,
        outcomeChar: outcomeChar,
      ),
    ];
    final trimmedHistory = nextHistory.length > _maxLadderHistoryPoints
        ? nextHistory.sublist(nextHistory.length - _maxLadderHistoryPoints)
        : nextHistory;
    final nextIds = [..._state.recordedGameIds, gameId];
    final trimmedIds = nextIds.length > 500
        ? nextIds.sublist(nextIds.length - 500)
        : nextIds;

    _state = _state.copyWith(
      current: updated,
      history: trimmedHistory,
      recordedGameIds: trimmedIds,
      lastDelta: delta,
    );
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await _persist(prefs);
    return delta;
  }

  Future<void> resetLadder() async {
    await ensureLoaded();
    final wasEnabled = _state.enabled;
    _state = RatingLadderState.initial(enabled: wasEnabled);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await _persist(prefs);
  }

  Future<void> _persist(SharedPreferences prefs) async {
    final payload = jsonEncode({
      'current': _state.current.toJson(),
      'history': [for (final p in _state.history) p.toJson()],
      'recordedIds': _state.recordedGameIds,
      'lastDelta': _state.lastDelta,
    });
    await prefs.setString(_ladderStatePrefKey, payload);
  }
}

class RatingGraphWidget extends StatelessWidget {
  const RatingGraphWidget({
    required this.points,
    this.height = 180,
    super.key,
  });

  final List<RatingHistoryPoint> points;
  final double height;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No rating history yet')),
      );
    }

    var minR = points.first.rating;
    var maxR = points.first.rating;
    for (final p in points) {
      if (p.rating < minR) minR = p.rating;
      if (p.rating > maxR) maxR = p.rating;
    }
    final pad = max(25.0, (maxR - minR) * 0.15);
    final lowBound = (minR - pad).floorToDouble();
    final highBound = (maxR + pad).ceilToDouble();

    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Peak: ${maxR.round()}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Text(
              '${points.length} ${points.length == 1 ? 'entry' : 'entries'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Text(
              'Low: ${minR.round()}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: height,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 14, 10, 14),
              child: CustomPaint(
                painter: _RatingLinePainter(
                  points: points,
                  lowBound: lowBound,
                  highBound: highBound,
                  lineColor: scheme.primary,
                  gridColor: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _RatingLinePainter extends CustomPainter {
  _RatingLinePainter({
    required this.points,
    required this.lowBound,
    required this.highBound,
    required this.lineColor,
    required this.gridColor,
  });

  final List<RatingHistoryPoint> points;
  final double lowBound;
  final double highBound;
  final Color lineColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final y = size.height * (i / 3.0);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final span = max(1.0, highBound - lowBound);
    Offset pointAt(int index) {
      final dx = points.length == 1
          ? size.width * 0.5
          : size.width * (index / (points.length - 1));
      final norm = ((points[index].rating - lowBound) / span).clamp(0.0, 1.0);
      final dy = size.height * (1.0 - norm);
      return Offset(dx, dy);
    }

    final linePaint = Paint()
      ..color = lineColor
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final dotPaint = Paint()
      ..color = lineColor
      ..style = PaintingStyle.fill;

    if (points.length == 1) {
      canvas.drawCircle(pointAt(0), 4.0, dotPaint);
      return;
    }

    final path = Path()..moveTo(pointAt(0).dx, pointAt(0).dy);
    for (var i = 1; i < points.length; i++) {
      final pt = pointAt(i);
      path.lineTo(pt.dx, pt.dy);
    }
    canvas.drawPath(path, linePaint);

    for (var i = 0; i < points.length; i++) {
      final pt = pointAt(i);
      canvas.drawCircle(
        pt,
        i == points.length - 1 ? 4.5 : 2.5,
        dotPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RatingLinePainter oldDelegate) {
    return oldDelegate.points != points ||
        oldDelegate.lowBound != lowBound ||
        oldDelegate.highBound != highBound ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.gridColor != gridColor;
  }
}

Future<void> showRatingLadderSheet(BuildContext context) async {
  await RatingLadderStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      return ListenableBuilder(
        listenable: RatingLadderStore.instance,
        builder: (context, _) {
          final st = RatingLadderStore.instance.state;
          final ratingInt = st.current.rating.round();
          final rdInt = st.current.rd.round();
          final delta = st.lastDelta;
          final deltaText = delta.abs() < 0.05
              ? '0.0'
              : '${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(1)}';
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Glicko-2 Ladder',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: l10n(context).close,
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Rating: $ratingInt (±$rdInt)',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        'Last: $deltaText',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  RatingGraphWidget(points: st.history),
                  const SizedBox(height: 14),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => RatingLadderStore.instance.resetLadder(),
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('Reset Rating'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}
