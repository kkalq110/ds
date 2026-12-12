class WarningSpeech {
  static const _minimumInterval = Duration(seconds: 6);
  static const _clearInterval = Duration(seconds: 4);

  final _lastSeen = <Enum, Duration>{};
  Duration _nextSpeechAt = Duration.zero;

  void observe(Duration now, Iterable<Enum?> hazards) {
    _lastSeen.removeWhere((_, seenAt) => now - seenAt >= _clearInterval);
    for (final hazard in hazards.whereType<Enum>()) {
      if (_lastSeen.containsKey(hazard)) _lastSeen[hazard] = now;
    }
  }

  bool tryStart(Enum hazard, Duration now) {
    if (now < _nextSpeechAt || _lastSeen.containsKey(hazard)) return false;
    _lastSeen[hazard] = now;
    _nextSpeechAt = now + _minimumInterval;
    return true;
  }
}
