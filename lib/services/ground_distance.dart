import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../settings.dart';
import 'walk_vision.dart';

typedef GravityVector = ({double x, double y, double z});

class GroundProjection {
  const GroundProjection({
    required this.sensorSize,
    required this.focal,
    required this.center,
    required this.sensorRotation,
    this.skew = 0,
  });

  final Size sensorSize;
  final Offset focal;
  final Offset center;
  final int sensorRotation;
  final double skew;

  double? distance({
    required Offset groundPoint,
    required Size rawFrame,
    required int imageRotation,
    required GravityVector gravity,
    required double cameraHeight,
  }) {
    // ML Kit이 회전한 좌표를 카메라 센서의 원본 방향으로 되돌립니다.
    final raw = switch (imageRotation) {
      90 => Offset(groundPoint.dy, 1 - groundPoint.dx),
      180 => Offset(1 - groundPoint.dx, 1 - groundPoint.dy),
      270 => Offset(1 - groundPoint.dy, groundPoint.dx),
      _ => groundPoint,
    };
    final aspect = rawFrame.width / rawFrame.height;
    final crop = Size(
      math.min(sensorSize.width, sensorSize.height * aspect),
      math.min(sensorSize.height, sensorSize.width / aspect),
    );
    final pixelX = sensorSize.width / 2 + (raw.dx - 0.5) * crop.width;
    final pixelY = sensorSize.height / 2 + (raw.dy - 0.5) * crop.height;
    final y = (pixelY - center.dy) / focal.dy;
    final x = (pixelX - center.dx - skew * y) / focal.dx;
    final ray = switch (sensorRotation) {
      90 => Offset(-y, x),
      180 => Offset(-x, -y),
      270 => Offset(y, -x),
      _ => Offset(x, y),
    };

    // 후면 카메라의 시선과 중력으로 평평한 바닥까지의 수평 거리를 구합니다.
    final gravityLength = math.sqrt(
      gravity.x * gravity.x + gravity.y * gravity.y + gravity.z * gravity.z,
    );
    if (!gravityLength.isFinite || gravityLength < 8 || gravityLength > 12) {
      return null;
    }
    final pitch = gravity.z / gravityLength;
    if (pitch < 0.05 || pitch > 0.90) return null;
    final down =
        (-ray.dx * gravity.x + ray.dy * gravity.y + gravity.z) / gravityLength;
    if (!down.isFinite || down <= 0) return null;
    final raySquared = ray.distanceSquared + 1;
    final ratio = raySquared / (down * down) - 1;
    if (ratio <= 0) return null;

    final meters = cameraHeight * math.sqrt(ratio);
    return meters.isFinite && meters >= 0.6 && meters <= 3 ? meters : null;
  }
}

class GroundDistance {
  static const _channel = MethodChannel('bounding_worker/ground_distance');
  GroundProjection? _projection;
  double? _height;
  bool _started = false;
  DateTime? _previousFrame;
  int? _previousRotation;
  Map<int, List<double>> _samples = {};

  Future<void> start(CameraDescription camera, int? heightCm) async {
    if (heightCm == null) return;
    _started = true;
    try {
      final data = await _channel
          .invokeMapMethod<String, num>('start', {'cameraId': camera.name})
          .timeout(const Duration(milliseconds: 500));
      if (data == null) return;
      final width = data['width']?.toDouble() ?? 0;
      final height = data['height']?.toDouble() ?? 0;
      final fx = data['fx']?.toDouble() ?? 0;
      final fy = data['fy']?.toDouble() ?? 0;
      final cx = data['cx']?.toDouble() ?? double.nan;
      final cy = data['cy']?.toDouble() ?? double.nan;
      final skew = data['skew']?.toDouble() ?? 0;
      if ([
            width,
            height,
            fx,
            fy,
          ].any((value) => !value.isFinite || value <= 0) ||
          !cx.isFinite ||
          !cy.isFinite ||
          !skew.isFinite ||
          cx < 0 ||
          cy < 0 ||
          cx > width ||
          cy > height) {
        return;
      }
      _projection = GroundProjection(
        sensorSize: Size(width, height),
        focal: Offset(fx, fy),
        center: Offset(cx, cy),
        sensorRotation: camera.sensorOrientation,
        skew: skew,
      );
      _height = heightCm / 100;
    } on MissingPluginException {
      // 거리 센서를 사용할 수 없으면 카메라 경고는 그대로 동작합니다.
    } on PlatformException {
      // 제조사별 카메라 보정 정보가 없을 수 있습니다.
    } on TimeoutException {
      // 카메라 시작을 거리 센서 응답 때문에 지연시키지 않습니다.
    }
  }

  Future<GravityVector?> sample(VisionFrame frame) async {
    if (_projection == null || frame.isDark) return null;
    try {
      final values = await _channel
          .invokeListMethod<num>('gravity')
          .timeout(const Duration(milliseconds: 150));
      if (values == null || values.length != 3) return null;
      return (
        x: values[0].toDouble(),
        y: values[1].toDouble(),
        z: values[2].toDouble(),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  WalkScene apply(
    VisionFrame frame,
    WalkScene scene,
    GravityVector? gravity,
    DetectionDistance sensitivity,
  ) {
    final projection = _projection;
    final height = _height;
    final rawSize = frame.rawSize;
    final rotation = frame.rotationDegrees;
    if (projection == null ||
        height == null ||
        rawSize == null ||
        rotation == null ||
        gravity == null ||
        !frame.isFreshForDistance) {
      _samples.clear();
      return scene;
    }
    final previous = _previousFrame;
    if (_previousRotation != rotation ||
        (previous != null &&
            frame.time.difference(previous) >
                const Duration(milliseconds: 850))) {
      _samples.clear();
    }
    _previousFrame = frame.time;
    _previousRotation = rotation;

    final current = <int, List<double>>{};
    final stable = <int, double>{};
    for (final object in scene.objects) {
      final id = object.trackingId;
      final bounds = object.bounds;
      if (id == null ||
          object.area < 0.025 ||
          bounds.left < 0.04 ||
          bounds.right > 0.96 ||
          bounds.bottom > 0.94 ||
          bounds.center.dx < 1 / 3 ||
          bounds.center.dx > 2 / 3) {
        continue;
      }
      final meters = projection.distance(
        groundPoint: Offset(bounds.center.dx, bounds.bottom),
        rawFrame: rawSize,
        imageRotation: rotation,
        gravity: gravity,
        cameraHeight: height,
      );
      // 화면을 크게 가린 물체에 상대적으로 먼 수치가 나오면 근접 경고를 우선합니다.
      if (meters == null || (object.isVeryNear && meters > 1.5)) continue;

      // 같은 물체의 최근 세 프레임이 비슷할 때만 숫자를 읽습니다.
      final samples = [...?_samples[id], meters];
      if (samples.length > 3) samples.removeAt(0);
      current[id] = samples;
      if (samples.length < 3) continue;
      final ordered = [...samples]..sort();
      if (ordered.last - ordered.first <= math.max(0.25, ordered[1] * 0.2)) {
        stable[id] = ordered[1];
      }
    }
    _samples = current;
    return scene.withGroundDistances(stable, sensitivity.alertMeters);
  }

  Future<void> stop() async {
    _projection = null;
    _height = null;
    _samples.clear();
    _previousFrame = null;
    _previousRotation = null;
    if (!_started) return;
    _started = false;
    try {
      await _channel
          .invokeMethod<void>('stop')
          .timeout(const Duration(milliseconds: 300));
    } on MissingPluginException {
      // 플랫폼이 종료된 경우 센서에도 연결돼 있지 않습니다.
    } on PlatformException {
      // 센서가 먼저 해제된 경우에도 카메라 종료를 계속합니다.
    } on TimeoutException {
      // 센서 응답과 관계없이 카메라 종료를 계속합니다.
    }
  }
}
