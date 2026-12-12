import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart'
    show TextRecognitionScript, TextRecognizer;

import '../settings.dart';

class VisionFrame {
  VisionFrame(this.image, this.size, this.orientation, this.isDark);

  final InputImage image;
  final Size size;
  final DeviceOrientation orientation;
  final bool isDark;
  final time = DateTime.now();

  bool get isRecent =>
      DateTime.now().difference(time) < const Duration(seconds: 3);
  bool get isFreshForDistance =>
      DateTime.now().difference(time) < const Duration(milliseconds: 650);
  Size? get rawSize => image.metadata?.size;
  int? get rotationDegrees => image.metadata?.rotation.rawValue;

  static VisionFrame? fromCamera(CameraImage frame, CameraController camera) {
    // ML Kit에는 NV21 한 평면과 회전 보정값을 넘깁니다.
    if (frame.format.group != ImageFormatGroup.nv21 ||
        frame.planes.length != 1) {
      return null;
    }
    final plane = frame.planes.single;
    final lumaCount = frame.width * frame.height;
    if (lumaCount == 0 || plane.bytes.length < lumaCount * 3 ~/ 2) return null;

    final orientation = camera.value.deviceOrientation;
    final rotation = InputImageRotationValue.fromRawValue(
      (camera.description.sensorOrientation - 90 * orientation.index + 360) %
          360,
    );
    if (rotation == null) return null;
    final rawSize = Size(frame.width.toDouble(), frame.height.toDouble());
    final rotated =
        rotation == InputImageRotation.rotation90deg ||
        rotation == InputImageRotation.rotation270deg;

    // NV21의 앞쪽은 밝기(Y)입니다. 일부 픽셀만 샘플링합니다.
    var sum = 0;
    var samples = 0;
    for (var index = 0; index < lumaCount; index += 97) {
      sum += plane.bytes[index];
      samples++;
    }
    return VisionFrame(
      InputImage.fromBytes(
        bytes: plane.bytes,
        metadata: InputImageMetadata(
          size: rawSize,
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: plane.bytesPerRow,
        ),
      ),
      rotated ? rawSize.flipped : rawSize,
      orientation,
      sum / samples < 55,
    );
  }
}

class WalkVision {
  final _detector = ObjectDetector(
    options: ObjectDetectorOptions(
      mode: DetectionMode.stream,
      classifyObjects: true,
      multipleObjects: true,
    ),
  );
  final _reader = TextRecognizer(script: TextRecognitionScript.korean);

  Future<WalkScene> detect(
    VisionFrame frame,
    DetectionDistance distance,
  ) async {
    final detections = await _detector.processImage(frame.image);
    final objects = <WalkObject>[];
    for (final detection in detections) {
      final bounds = detection.boundingBox.intersect(Offset.zero & frame.size);
      if (bounds.isEmpty) continue;
      final normalized = Rect.fromLTRB(
        bounds.left / frame.size.width,
        bounds.top / frame.size.height,
        bounds.right / frame.size.width,
        bounds.bottom / frame.size.height,
      );
      objects.add(
        WalkObject(
          normalized,
          _category(detection.labels.firstOrNull?.text ?? ''),
          normalized.width * normalized.height >= distance.areaThreshold ||
              (normalized.width >= 0.07 &&
                  normalized.height >= distance.heightThreshold),
          trackingId: detection.trackingId,
        ),
      );
    }
    return WalkScene(objects);
  }

  Future<String> readText(VisionFrame frame) async {
    final result = await _reader.processImage(frame.image);
    return result.text.trim();
  }

  Future<void> close() async {
    await Future.wait([_detector.close(), _reader.close()]);
  }

  String _category(String label) {
    return switch (label.toLowerCase()) {
      'food' => '음식',
      'fashion good' || 'fashion goods' => '의류·잡화',
      'home good' || 'home goods' => '생활용품',
      'place' || 'places' => '장소',
      'plant' || 'plants' => '식물',
      _ => '분류되지 않은 물체',
    };
  }
}

class WalkObject {
  const WalkObject(
    this.bounds,
    this.name,
    this.isNear, {
    this.trackingId,
    this.distanceMeters,
  });

  final Rect bounds;
  final String name;
  final bool isNear;
  final int? trackingId;
  final double? distanceMeters;

  double get area => bounds.width * bounds.height;
  bool get isVeryNear => isNear && (area >= 0.55 || bounds.height >= 0.94);

  bool get touchesEdge =>
      bounds.left < 0.025 ||
      bounds.top < 0.025 ||
      bounds.right > 0.975 ||
      bounds.bottom > 0.975;

  String? get spokenMeters {
    final meters = distanceMeters;
    if (meters == null) return null;
    final rounded = (meters * 2).round();
    return rounded.isEven ? '${rounded ~/ 2}' : '${rounded ~/ 2}.5';
  }
}

enum WalkZone {
  left('왼쪽'),
  center('정면'),
  right('오른쪽');

  const WalkZone(this.label);
  final String label;

  bool overlaps(Rect bounds) =>
      bounds.left < (index + 1) / 3 && bounds.right > index / 3;
}

class WalkScene {
  WalkScene(List<WalkObject> detections)
    : objects = _removeOverlaps(detections);

  final List<WalkObject> objects;

  ({WalkZone zone, WalkObject object})? get closestObstacle {
    for (final zone in [WalkZone.center, WalkZone.left, WalkZone.right]) {
      final candidates = objects.where(
        (object) => object.isNear && zone.overlaps(object.bounds),
      );
      final urgent = candidates.where((object) => object.isVeryNear);
      final group = urgent.isEmpty ? candidates : urgent;
      final obstacle = _nearestMeasured(group) ?? group.firstOrNull;
      if (obstacle != null) return (zone: zone, object: obstacle);
    }
    return null;
  }

  WalkZone? get dangerZone => closestObstacle?.zone;

  WalkScene withGroundDistances(
    Map<int, double> metersById,
    double alertMeters,
  ) {
    if (metersById.isEmpty) return this;
    return WalkScene(
      objects.map((object) {
        final meters = metersById[object.trackingId];
        if (meters == null) return object;
        return WalkObject(
          object.bounds,
          object.name,
          object.isNear || meters <= alertMeters,
          trackingId: object.trackingId,
          distanceMeters: meters,
        );
      }).toList(),
    );
  }

  static WalkObject? _nearestMeasured(Iterable<WalkObject> objects) {
    WalkObject? nearest;
    for (final object in objects) {
      final meters = object.distanceMeters;
      if (meters != null &&
          (nearest == null || meters < nearest.distanceMeters!)) {
        nearest = object;
      }
    }
    return nearest;
  }

  static String _frontDistance(String meters) => '정면 약 $meters미터 앞에 장애물이 있습니다.';

  String? get frontDistanceBrief {
    final meters = _nearestMeasured(objects)?.spokenMeters;
    return meters == null ? null : _frontDistance(meters);
  }

  static List<WalkObject> _removeOverlaps(List<WalkObject> detections) {
    final ordered = [...detections]
      ..sort((a, b) {
        if (a.isNear != b.isNear) return a.isNear ? -1 : 1;
        return b.area.compareTo(a.area);
      });
    final selected = <WalkObject>[];
    for (final object in ordered) {
      final duplicate = selected.any((other) {
        final overlap = object.bounds.intersect(other.bounds);
        if (overlap.isEmpty) return false;
        final shared = overlap.width * overlap.height;
        return shared / (object.area + other.area - shared) >= 0.65;
      });
      if (!duplicate) selected.add(object);
    }
    return selected;
  }

  String sideReport({required bool isDark}) {
    if (isDark) return '화면이 어두워 좌우 통로를 확인하기 어렵습니다.';
    final sides = [WalkZone.left, WalkZone.right]
        .where((side) => !objects.any((object) => side.overlaps(object.bounds)))
        .toList();
    if (sides.isEmpty) return '왼쪽과 오른쪽에도 물체가 감지됩니다. 잠시 멈춰 주변을 확인하세요.';
    if (sides.length == 2) {
      return '좌우 카메라 시야에 감지된 물체가 없습니다. 통로를 먼저 확인해 주세요.';
    }
    final open = sides.single.label;
    final covered = sides.single == WalkZone.left ? '오른쪽' : '왼쪽';
    return '$covered 시야에 물체가 있습니다. $open 시야에는 감지된 물체가 없습니다. '
        '$open 통로를 먼저 확인해 주세요.';
  }

  String warning(
    WalkZone zone, {
    bool isDark = false,
    bool allowDistance = true,
  }) {
    final obstacle = closestObstacle?.object;
    final meters = allowDistance && !isDark && zone == WalkZone.center
        ? obstacle?.spokenMeters
        : null;
    if (meters != null) {
      return '${_frontDistance(meters)} ${sideReport(isDark: isDark)}';
    }

    final veryNear = obstacle?.isVeryNear ?? false;
    final distance = veryNear ? '아주 가까운' : '가까운';
    return '${zone.label}에 $distance 장애물이 있습니다. ${sideReport(isDark: isDark)}';
  }

  String get summary {
    if (objects.isEmpty) return '카메라에서 감지된 물체가 없습니다.';
    final counts = <String, int>{};
    for (final object in objects) {
      counts.update(object.name, (count) => count + 1, ifAbsent: () => 1);
    }
    final list = counts.entries.map((entry) => '${entry.key} ${entry.value}개');
    return '카메라에서 ${list.join(', ')}가 감지됐습니다.';
  }
}

class ObstaclePainter extends CustomPainter {
  ObstaclePainter(this.scene, this.imageSize, {this.floorBounds});

  final WalkScene scene;
  final Size imageSize;
  final Rect? floorBounds;

  @override
  void paint(Canvas canvas, Size size) {
    // CameraPreview가 차지하는 크기에 맞춰 인식 좌표를 확대합니다.
    final fitted = applyBoxFit(BoxFit.cover, imageSize, size);
    final scale = fitted.destination.width / fitted.source.width;
    final frame = Alignment.center.inscribe(
      imageSize * scale,
      Offset.zero & size,
    );
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    for (final object in scene.objects) {
      // 작은 박스도 좌우 관찰에는 사용하되 미리보기에는 큰 박스부터 표시합니다.
      if (!object.isNear && object.area < 0.025) continue;
      final rect = object.bounds;
      outline.color = object.isNear
          ? const Color(0xFFFF5555)
          : const Color(0xFF42EEA0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            frame.left + rect.left * frame.width,
            frame.top + rect.top * frame.height,
            frame.left + rect.right * frame.width,
            frame.top + rect.bottom * frame.height,
          ),
          const Radius.circular(6),
        ),
        outline,
      );
    }
    final floor = floorBounds;
    if (floor != null) {
      outline.color = const Color(0xFFFFCB45);
      outline.strokeWidth = 4;
      canvas.drawRect(
        Rect.fromLTRB(
          frame.left + floor.left * frame.width,
          frame.top + floor.top * frame.height,
          frame.left + floor.right * frame.width,
          frame.top + floor.bottom * frame.height,
        ),
        outline,
      );
    }
  }

  @override
  bool shouldRepaint(ObstaclePainter oldDelegate) =>
      oldDelegate.scene != scene ||
      oldDelegate.imageSize != imageSize ||
      oldDelegate.floorBounds != floorBounds;
}
