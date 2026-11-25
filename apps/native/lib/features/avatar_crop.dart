import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../ui/avatar_image.dart';
import '../ui/design.dart';

/// Decode and orient off the UI thread; keep source detail until the final crop.
({Uint8List bytes, int width, int height}) prepareAvatar(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null || decoded.numFrames != 1) throw const FormatException();
  final image = img.bakeOrientation(decoded);
  return (
    bytes: img.encodePng(image),
    width: image.width,
    height: image.height,
  );
}

Uint8List cropAvatar(({Uint8List bytes, int x, int y, int side}) input) {
  final image = img.decodePng(input.bytes)!;
  final cropped = img.copyCrop(
    image,
    x: input.x,
    y: input.y,
    width: input.side,
    height: input.side,
  );
  final resized = img.copyResize(
    cropped,
    width: 512,
    height: 512,
    interpolation: img.Interpolation.cubic,
  );
  // Construct a fresh bitmap so EXIF/location metadata is not uploaded.
  final output = img.Image.fromBytes(
    width: 512,
    height: 512,
    bytes: resized.getBytes(order: img.ChannelOrder.rgba).buffer,
    numChannels: 4,
  );
  return img.encodePng(output);
}

Future<Uint8List?> showAvatarCrop(
  BuildContext context,
  Uint8List bytes,
  String Function(String, String) tr,
) async {
  final image = await compute(prepareAvatar, bytes);
  if (!context.mounted) return null;
  final page = AvatarCrop(
    bytes: image.bytes,
    width: image.width,
    height: image.height,
    tr: tr,
  );
  if (defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS) {
    return pushPage<Uint8List>(context, page);
  }
  return showDialog<Uint8List>(
    context: context,
    barrierDismissible: false,
    builder: (_) => Dialog(
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 480,
        height: math.min(600, MediaQuery.sizeOf(context).height - 64),
        child: page,
      ),
    ),
  );
}

class AvatarCrop extends StatefulWidget {
  final Uint8List bytes;
  final int width, height;
  final String Function(String, String) tr;
  const AvatarCrop({
    super.key,
    required this.bytes,
    required this.width,
    required this.height,
    required this.tr,
  });
  @override
  State<AvatarCrop> createState() => _AvatarCropState();
}

class _AvatarCropState extends State<AvatarCrop> {
  final transform = TransformationController();
  double viewport = 0, zoom = 1;
  bool busy = false;
  String error = '';
  Size get imageSize {
    final fit = viewport / math.min(widget.width, widget.height);
    return Size(widget.width * fit, widget.height * fit);
  }

  void resize(double side) {
    if (viewport == side) return;
    viewport = side;
    zoom = 1;
    transform.value = Matrix4.identity()
      ..setTranslationRaw(
        (side - imageSize.width) / 2,
        (side - imageSize.height) / 2,
        0,
      );
  }

  void setZoom(double value) {
    final center = transform.toScene(Offset(viewport / 2, viewport / 2));
    final dx = (viewport / 2 - center.dx * value).clamp(
      viewport - imageSize.width * value,
      0.0,
    );
    final dy = (viewport / 2 - center.dy * value).clamp(
      viewport - imageSize.height * value,
      0.0,
    );
    transform.value = Matrix4.diagonal3Values(value, value, 1)
      ..setTranslationRaw(dx, dy, 0);
    setState(() => zoom = value);
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final start = transform.toScene(Offset.zero);
      final factor = math.min(widget.width, widget.height) / viewport;
      final scale = transform.value.getMaxScaleOnAxis();
      final side = (viewport * factor / scale)
          .round()
          .clamp(1, math.min(widget.width, widget.height))
          .toInt();
      final result = await compute(cropAvatar, (
        bytes: widget.bytes,
        x: (start.dx * factor).round().clamp(0, widget.width - side).toInt(),
        y: (start.dy * factor).round().clamp(0, widget.height - side).toInt(),
        side: side,
      ));
      if (mounted) Navigator.pop(context, result);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = widget.tr(AvatarCopy.imageError.$1, AvatarCopy.imageError.$2);
        });
      }
    }
  }

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      automaticallyImplyLeading: false,
      title: Text(widget.tr(AvatarCopy.crop.$1, AvatarCopy.crop.$2)),
      leading: IconButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        tooltip: widget.tr('取消', 'Cancel'),
        icon: const Icon(Icons.close),
      ),
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final side = math.min(
                    380.0,
                    math.min(box.maxWidth, box.maxHeight),
                  );
                  resize(side);
                  return Center(
                    child: SizedBox.square(
                      dimension: side,
                      child: Stack(
                        children: [
                          InteractiveViewer(
                            key: const ValueKey('avatar-crop-view'),
                            transformationController: transform,
                            constrained: false,
                            alignment: Alignment.topLeft,
                            minScale: 1,
                            maxScale: 8,
                            onInteractionUpdate: (_) => setState(
                              () => zoom = transform.value
                                  .getMaxScaleOnAxis()
                                  .clamp(1, 8),
                            ),
                            child: Image.memory(
                              widget.bytes,
                              width: imageSize.width,
                              height: imageSize.height,
                              fit: BoxFit.fill,
                            ),
                          ),
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(painter: _CropMask()),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 16),
            Semantics(
              label: widget.tr(AvatarCopy.zoom.$1, AvatarCopy.zoom.$2),
              child: Slider(
                key: const ValueKey('avatar-zoom'),
                value: zoom,
                min: 1,
                max: 8,
                onChanged: busy ? null : setZoom,
              ),
            ),
            if (error.isNotEmpty) ErrorNotice(error),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('avatar-crop-save'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: busy ? null : save,
                child: Text(widget.tr('保存', 'Save')),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _CropMask extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(bounds)
        ..addOval(bounds),
      Paint()..color = Colors.black.withValues(alpha: .55),
    );
  }

  @override
  bool shouldRepaint(_CropMask oldDelegate) => false;
}
