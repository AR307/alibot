import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/avatars.dart';

// Approved in docs/avatar-copy-review.md.
abstract final class AvatarCopy {
  static const upload = ('上传头像', 'Upload avatar');
  static const crop = ('裁剪头像', 'Crop avatar');
  static const zoom = ('缩放', 'Zoom');
  static const imageError = ('无法处理这张图片', 'Unable to process this image');
  static const loadError = ('头像加载失败', 'Unable to load avatar');
  static const saveError = ('头像保存失败，请重试', 'Unable to save avatar. Try again');
}

class AvatarScope extends InheritedWidget {
  final AvatarStore store;
  final String owner;
  final bool zh;
  const AvatarScope({
    super.key,
    required this.store,
    required this.owner,
    required this.zh,
    required super.child,
  });
  static AvatarScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AvatarScope>();
  @override
  bool updateShouldNotify(AvatarScope oldWidget) =>
      store != oldWidget.store ||
      owner != oldWidget.owner ||
      zh != oldWidget.zh;
}

/// Only the image is clipped; no face painter, decorative border or animation.
class AvatarImage extends StatelessWidget {
  final String? imageId;
  final Uint8List? bytes;
  final double size;
  const AvatarImage({super.key, this.imageId, this.bytes, required this.size});

  Widget _failure(BuildContext context) {
    final label = AvatarScope.maybeOf(context)?.zh == true
        ? AvatarCopy.loadError.$1
        : AvatarCopy.loadError.$2;
    return Tooltip(
      message: label,
      child: Icon(
        Icons.broken_image_outlined,
        size: size * .55,
        semanticLabel: label,
        color: Theme.of(context).colorScheme.error,
      ),
    );
  }

  Widget _image(BuildContext context, Uint8List value) => Image.memory(
    value,
    width: size,
    height: size,
    fit: BoxFit.cover,
    errorBuilder: (context, error, stack) => _failure(context),
  );
  @override
  Widget build(BuildContext context) {
    final scope = AvatarScope.maybeOf(context);
    return SizedBox.square(
      dimension: size,
      child: ClipOval(
        child: bytes != null
            ? _image(context, bytes!)
            : scope == null
            ? _failure(context)
            : FutureBuilder<Uint8List>(
                key: ValueKey(
                  '${scope.store.account.origin}/${scope.owner}/$imageId',
                ),
                future: scope.store.read(imageId!),
                builder: (context, snapshot) => snapshot.hasData
                    ? _image(context, snapshot.data!)
                    : snapshot.hasError
                    ? _failure(context)
                    : ColoredBox(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                      ),
              ),
      ),
    );
  }
}
