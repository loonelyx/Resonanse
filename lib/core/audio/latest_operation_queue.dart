import 'dart:async';

/// Serialized playback command queue with staleness generations.
///
/// Each operation also runs under a hard [timeout] (default 20 s). A network
/// `setAudioSource` that never settles — dead link, VPN black hole, half-open
/// socket — would otherwise sit in the queue tail forever, and every later
/// command (stop, a local file, a downloaded cache hit) would queue behind it
/// with no way through. The timeout turns a hang into a normal failure the
/// queue already knows how to survive.
class LatestOperationQueue {
  LatestOperationQueue({this.timeout = const Duration(seconds: 20)});

  final Duration timeout;

  Future<void> _tail = Future<void>.value();
  int _generation = 0;

  int get generation => _generation;

  int supersede() => ++_generation;

  bool isCurrent(int generation) => generation == _generation;

  Future<void> enqueue(
    int generation,
    Future<void> Function() operation, {
    Future<void> Function()? onTimeout,
  }) {
    final Future<void> result = _tail.then<void>((_) async {
      if (!isCurrent(generation)) return;
      await operation().timeout(
        timeout,
        onTimeout: () async {
          await onTimeout?.call();
          throw TimeoutException('Playback operation timed out', timeout);
        },
      );
    });

    // A failed caller still receives its error, but later commands must not be
    // poisoned by a failed source load.
    _tail = result.catchError((Object _, StackTrace _) {});
    return result;
  }
}
