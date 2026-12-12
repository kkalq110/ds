import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';

import 'walk_vision.dart';

const floorRegion = Rect.fromLTRB(0.16, 0.46, 0.84, 0.98);

/// Reads the camera's NV21 frame using the same orientation as ML Kit's boxes.
class FloorFrame {
  FloorFrame._(this.bytes, this.width, this.height, this.rotation);

  final Uint8List bytes;
  final int width;
  final int height;
  final InputImageRotation rotation;

  static FloorFrame? fromVision(VisionFrame frame) {
    final info = frame.image.metadata;
    final bytes = frame.image.bytes;
    if (info == null || bytes == null || info.format != InputImageFormat.nv21) {
      return null;
    }
    final width = info.size.width.toInt();
    final height = info.size.height.toInt();
    if (width <= 0 ||
        height <= 0 ||
        width.isOdd ||
        height.isOdd ||
        info.bytesPerRow != width ||
        bytes.length < width * height * 3 ~/ 2) {
      return null;
    }
    return FloorFrame._(bytes, width, height, info.rotation);
  }

  int brightness(Offset point) {
    final raw = _toRaw(point);
    final x = (raw.dx * width).floor().clamp(0, width - 1);
    final y = (raw.dy * height).floor().clamp(0, height - 1);
    return bytes[y * width + x];
  }

  FloorCrop? cropFloor() {
    final raw = Rect.fromPoints(
      _toRaw(floorRegion.topLeft),
      _toRaw(floorRegion.bottomRight),
    );
    // NV21 크로마의 2x2 픽셀 경계에 맞춰 잘라냅니다.
    final left = (raw.left * width).floor() & ~1;
    final top = (raw.top * height).floor() & ~1;
    final right = math.min(width, ((raw.right * width).ceil() + 1) & ~1);
    final bottom = math.min(height, ((raw.bottom * height).ceil() + 1) & ~1);
    final cropWidth = right - left;
    final cropHeight = bottom - top;
    if (cropWidth < 48 || cropHeight < 48) return null;

    final cropped = Uint8List(cropWidth * cropHeight * 3 ~/ 2);
    for (var row = 0; row < cropHeight; row++) {
      final target = row * cropWidth;
      cropped.setRange(
        target,
        target + cropWidth,
        bytes,
        (top + row) * width + left,
      );
    }
    for (var row = 0; row < cropHeight ~/ 2; row++) {
      final target = cropWidth * cropHeight + row * cropWidth;
      cropped.setRange(
        target,
        target + cropWidth,
        bytes,
        width * height + (top ~/ 2 + row) * width + left,
      );
    }

    final rawSize = Size(cropWidth.toDouble(), cropHeight.toDouble());
    final rotated =
        rotation == InputImageRotation.rotation90deg ||
        rotation == InputImageRotation.rotation270deg;
    final region = Rect.fromPoints(
      _toOriented(Offset(left / width, top / height)),
      _toOriented(Offset(right / width, bottom / height)),
    );
    return FloorCrop(
      image: InputImage.fromBytes(
        bytes: cropped,
        metadata: InputImageMetadata(
          size: rawSize,
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: cropWidth,
        ),
      ),
      orientedSize: rotated ? rawSize.flipped : rawSize,
      region: region,
    );
  }

  Offset _toRaw(Offset point) => switch (rotation) {
    InputImageRotation.rotation90deg => Offset(point.dy, 1 - point.dx),
    InputImageRotation.rotation180deg => Offset(1 - point.dx, 1 - point.dy),
    InputImageRotation.rotation270deg => Offset(1 - point.dy, point.dx),
    _ => point,
  };

  Offset _toOriented(Offset point) => switch (rotation) {
    InputImageRotation.rotation90deg => Offset(1 - point.dy, point.dx),
    InputImageRotation.rotation180deg => Offset(1 - point.dx, 1 - point.dy),
    InputImageRotation.rotation270deg => Offset(point.dy, 1 - point.dx),
    _ => point,
  };
}

class FloorCrop {
  const FloorCrop({
    required this.image,
    required this.orientedSize,
    required this.region,
  });

  final InputImage image;
  final Size orientedSize;
  final Rect region;

  Rect? restoreBox(Rect box) {
    final l = box.left / orientedSize.width;
    final t = box.top / orientedSize.height;
    final r = box.right / orientedSize.width;
    final b = box.bottom / orientedSize.height;
    if (box.isEmpty || l < 0.02 || t < 0.02 || r > 0.98 || b > 0.98) {
      return null;
    }
    return Rect.fromLTRB(
      region.left + l * region.width,
      region.top + t * region.height,
      region.left + r * region.width,
      region.top + b * region.height,
    );
  }
}
