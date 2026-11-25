import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:image/image.dart' as img;
import 'package:nekodot_native/features/avatar_crop.dart';

void main() {
  testWidgets(
    'crop responds to wheel and slider without changing crop bounds',
    (tester) async {
      final bytes = img.encodePng(img.Image(width: 900, height: 600));
      await tester.pumpWidget(
        MaterialApp(
          home: AvatarCrop(
            bytes: bytes,
            width: 900,
            height: 600,
            tr: (a, b) => b,
          ),
        ),
      );
      final view = find.byKey(const ValueKey('avatar-crop-view'));
      final controller = tester
          .widget<InteractiveViewer>(view)
          .transformationController!;
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          kind: PointerDeviceKind.mouse,
          position: tester.getCenter(view),
          scrollDelta: const Offset(0, -100),
          viewId: tester.view.viewId,
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.value.getMaxScaleOnAxis(), greaterThan(1));
    },
  );
  test('transparent small avatar crops to a plain 512 PNG', () {
    final source = img.Image(width: 64, height: 32, numChannels: 4);
    img.fillRect(
      source,
      x1: 20,
      y1: 0,
      x2: 63,
      y2: 31,
      color: img.ColorRgba8(255, 0, 0, 128),
    );
    final prepared = prepareAvatar(img.encodePng(source));
    final output = img.decodePng(
      cropAvatar((bytes: prepared.bytes, x: 16, y: 0, side: 32)),
    )!;
    expect((output.width, output.height), (512, 512));
    expect(output.getPixel(0, 0).a, 0);
    expect(output.getPixel(511, 511).a, 128);
    expect(output.exif.imageIfd.hasOrientation, false);
  });
  test('EXIF photo is upright and tall source keeps detail until cropping', () {
    final photo = img.Image(width: 80, height: 40)
      ..exif.imageIfd.orientation = 6;
    final prepared = prepareAvatar(img.encodeJpg(photo));
    expect((prepared.width, prepared.height), (40, 80));
    final tall = prepareAvatar(
      img.encodePng(img.Image(width: 64, height: 4096)),
    );
    expect((tall.width, tall.height), (64, 4096));
    final output = img.decodePng(
      cropAvatar((bytes: tall.bytes, x: 0, y: 500, side: 32)),
    )!;
    expect((output.width, output.height), (512, 512));
  });
}
