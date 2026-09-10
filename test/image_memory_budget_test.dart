import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/device_performance_service.dart';
import 'package:resonanse/shared/widgets/artwork_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('image cache budget', () {
    const int mib = 1024 * 1024;

    test('scales with the Android memory class', () {
      // Flutter's default is 100 MiB — fine for a flagship, a third of the
      // heap on a 256 MB-class mid-range phone.
      expect(DevicePerformanceService.imageCacheBudgetBytes(128), 24 * mib);
      expect(DevicePerformanceService.imageCacheBudgetBytes(192), 24 * mib);
      expect(DevicePerformanceService.imageCacheBudgetBytes(256), 40 * mib);
      expect(DevicePerformanceService.imageCacheBudgetBytes(384), 64 * mib);
      expect(DevicePerformanceService.imageCacheBudgetBytes(512), 100 * mib);
      expect(DevicePerformanceService.imageCacheBudgetBytes(1024), 100 * mib);
    });

    test('keeps the framework default when the class is unknown', () {
      expect(DevicePerformanceService.imageCacheBudgetBytes(null), 100 * mib);
    });

    test('applies the budget to the live image cache', () {
      final int before = PaintingBinding.instance.imageCache.maximumSizeBytes;
      addTearDown(() {
        PaintingBinding.instance.imageCache.maximumSizeBytes = before;
      });
      DevicePerformanceService.applyImageCacheBudget(memoryClassMb: 256);
      expect(PaintingBinding.instance.imageCache.maximumSizeBytes, 40 * mib);
    });
  });

  group('artwork decode dimension', () {
    test('follows the physical pixel size of the box', () {
      expect(ArtworkImage.decodeDimension(50, 2.75), 138);
      expect(ArtworkImage.decodeDimension(340, 3), 1020);
    });

    test('is capped for the large full-player cover', () {
      // A 340 dp cover on a 3x panel would decode at 1020 px (4 MB RGBA) for
      // artwork that is rarely larger than 500 px at the source.
      expect(ArtworkImage.decodeDimension(340, 3, maxDecodePixels: 768), 768);
      expect(ArtworkImage.decodeDimension(220, 2, maxDecodePixels: 768), 440);
      expect(
        ArtworkImage.fullPlayerMaxDecodePixels,
        inInclusiveRange(512, 768),
      );
    });

    test('degenerate boxes fall back to full-resolution decoding', () {
      expect(ArtworkImage.decodeDimension(0, 3), isNull);
      expect(ArtworkImage.decodeDimension(double.infinity, 3), isNull);
    });
  });
}
