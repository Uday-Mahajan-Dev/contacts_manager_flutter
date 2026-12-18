/// Abstraction over wall-clock time to keep timestamps and retry scheduling
/// deterministic in tests.
abstract interface class Clock {
  DateTime nowUtc();
}

/// Production [Clock] backed by `DateTime.now().toUtc()`.
class SystemClock implements Clock {
  const SystemClock();

  @override
  DateTime nowUtc() => DateTime.now().toUtc();
}
