import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/device_performance_service.dart';

void main() {
  const Duration idle = Duration(seconds: 4);

  test('the first touch switches to the interactive (fastest) mode once', () {
    final RefreshRateInteractionPolicy policy = RefreshRateInteractionPolicy(
      idleTimeout: idle,
    );
    expect(policy.interactive, isFalse);

    expect(policy.noteInteraction(const Duration(seconds: 10)), isTrue);
    expect(policy.interactive, isTrue);
    // A scroll delivers dozens of pointer events per second; none of them
    // may turn into another platform call.
    expect(
      policy.noteInteraction(const Duration(seconds: 10, milliseconds: 16)),
      isFalse,
    );
    expect(policy.noteInteraction(const Duration(seconds: 12)), isFalse);
    expect(policy.interactive, isTrue);
  });

  test('idle mode returns only after the timeout since the last touch', () {
    final RefreshRateInteractionPolicy policy = RefreshRateInteractionPolicy(
      idleTimeout: idle,
    );
    policy.noteInteraction(const Duration(seconds: 10));
    policy.noteInteraction(const Duration(seconds: 12));

    // Measured from the *last* interaction, not the first.
    expect(policy.noteIdleCheck(const Duration(seconds: 14)), isFalse);
    expect(policy.interactive, isTrue);
    expect(
      policy.nextIdleCheckDelay(const Duration(seconds: 14)),
      const Duration(seconds: 2),
    );

    expect(policy.noteIdleCheck(const Duration(seconds: 16)), isTrue);
    expect(policy.interactive, isFalse);
    // Already idle: nothing to switch, nothing to schedule.
    expect(policy.noteIdleCheck(const Duration(seconds: 20)), isFalse);
    expect(policy.nextIdleCheckDelay(const Duration(seconds: 20)), isNull);

    // The next touch raises the rate again.
    expect(policy.noteInteraction(const Duration(seconds: 21)), isTrue);
  });

  test('a check that fires late still reports the switch exactly once', () {
    final RefreshRateInteractionPolicy policy = RefreshRateInteractionPolicy(
      idleTimeout: idle,
    );
    policy.noteInteraction(Duration.zero);
    expect(policy.noteIdleCheck(const Duration(minutes: 5)), isTrue);
    expect(policy.noteIdleCheck(const Duration(minutes: 6)), isFalse);
  });
}
