import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/shared/widgets/search_overlay.dart';

void main() {
  group('ArtworkPersistenceGate', () {
    test('allows one persistence attempt per artwork identity', () {
      final ArtworkPersistenceGate gate = ArtworkPersistenceGate();

      expect(gate.tryStart('track-1'), isTrue);
      expect(gate.tryStart('track-1'), isFalse);
      expect(gate.tryStart('track-1'), isFalse);
    });

    test('allows a new attempt when the artwork identity changes', () {
      final ArtworkPersistenceGate gate = ArtworkPersistenceGate();

      expect(gate.tryStart('track-1'), isTrue);
      expect(gate.tryStart('track-2'), isTrue);
      expect(gate.tryStart('track-1'), isTrue);
    });

    test('does not allow empty identities', () {
      final ArtworkPersistenceGate gate = ArtworkPersistenceGate();

      expect(gate.tryStart(''), isFalse);
      expect(gate.tryStart('  '), isFalse);
    });
  });
}
