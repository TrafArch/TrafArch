part of 'gallery_app.dart';

const _photoLimitMiB = 20;

/// Re-encode the first frame at a bounded size. Neither the source path nor
/// EXIF data are kept by the card or wallpaper editor.
Future<({Uint8List bytes, Size size})?> _pickLocalPhoto(
  bool Function() active, {
  required int longestEdge,
}) async {
  const limit = _photoLimitMiB * 1024 * 1024;
  String? path;
  try {
    path = await pickQrImageFromGallery(maxBytes: limit);
    if (path == null || !active()) return null;
    final file = File(path);
    if (await file.length() > limit) {
      throw PlatformException(code: 'IMAGE_TOO_LARGE');
    }
    if (!active()) return null;
    final frame = await _decodeGalleryImage(file, longestEdge);
    try {
      if (!active()) return null;
      final image = frame.image;
      final data = await image.toByteData(format: ImageByteFormat.png);
      if (data == null) throw const FormatException('Invalid image');
      return (
        bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        size: Size(image.width.toDouble(), image.height.toDouble()),
      );
    } finally {
      frame.image.dispose();
    }
  } finally {
    await releasePickedImage(path);
  }
}

Future<ui.FrameInfo> _decodeGalleryImage(File file, int longestEdge) async {
  final buffer = await ImmutableBuffer.fromUint8List(await file.readAsBytes());
  try {
    final descriptor = await ImageDescriptor.encoded(buffer);
    try {
      final codec = await _scaledFaceCodec(descriptor, longestEdge);
      try {
        return await codec.getNextFrame();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
