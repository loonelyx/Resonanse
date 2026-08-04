class LatestOperationQueue {
  Future<void> _tail = Future<void>.value();
  int _generation = 0;

  int get generation => _generation;

  int supersede() => ++_generation;

  bool isCurrent(int generation) => generation == _generation;

  Future<void> enqueue(int generation, Future<void> Function() operation) {
    final Future<void> result = _tail.then<void>((_) async {
      if (!isCurrent(generation)) return;
      await operation();
    });

    // A failed caller still receives its error, but later commands must not be
    // poisoned by a failed source load.
    _tail = result.catchError((Object _, StackTrace _) {});
    return result;
  }
}
