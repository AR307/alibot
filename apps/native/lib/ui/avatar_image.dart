import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/avatars.dart';

// Copy is pending approval in docs/avatar-copy-review.md.
abstract final class AvatarCopy {
  static const upload = '…';
  static const crop = '…';
  static const zoom = '…';
  static const imageError = '…';
  static const loadError = '…';
  static const saveError = '…';
}

class AvatarScope extends InheritedWidget {
  final AvatarStore store;
  final String owner;
  const AvatarScope({
    super.key,
    required this.store,
    required this.owner,
    required super.child,
  });
  static AvatarScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AvatarScope>();
  @override
  bool updateShouldNotify(AvatarScope oldWidget) =>
      store != oldWidget.store || owner != oldWidget.owner;
}

/// Only the image is clipped; no face painter, decorative border or animation.
class AvatarImage extends StatelessWidget {
  final String? imageId;
  final Uint8List? bytes;
  final double size;
  const AvatarImage({super.key, this.imageId, this.bytes, required this.size});

  Widget _failure(BuildContext context) => Tooltip(
    message: AvatarCopy.loadError,
    child: Icon(
      Icons.broken_image_outlined,
      size: size * .55,
      semanticLabel: AvatarCopy.loadError,
      color: Theme.of(context).colorScheme.error,
    ),
  );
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
