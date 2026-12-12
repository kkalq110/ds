import 'dart:math' as math;

import 'package:bounding_worker/services/ground_distance.dart';
import 'package:bounding_worker/services/walk_vision.dart';
import 'package:bounding_worker/settings.dart';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const rawSize = Size(400, 300);
  const projection = GroundProjection(
    sensorSize: rawSize,
    focal: Offset(320, 320),
    center: Offset(200, 150),
    sensorRotation: 90,
  );
  final slope = math.atan(1.2);
  final gravity = (
    x: 0.0,
    y: math.cos(slope) * 9.81,
    z: math.sin(slope) * 9.81,
  );

  test('카메라 높이와 기울기로 1미터 앞 바닥 지점을 계산한다', () {
    final meters = projection.distance(
      groundPoint: const Offset(0.5, 0.5),
      rawFrame: rawSize,
      imageRotation: 90,
      gravity: gravity,
      cameraHeight: 1.2,
    );
    expect(meters, closeTo(1, 0.001));
  });

  test('원본과 90도 회전 영상에서 같은 지점의 추정 거리가 일치한다', () {
    double? at(Offset point, int rotation) => projection.distance(
      groundPoint: point,
      rawFrame: rawSize,
      imageRotation: rotation,
      gravity: gravity,
      cameraHeight: 1.2,
    );

    final raw = at(const Offset(0.56, 0.52), 0);
    expect(raw, isNotNull);
    expect(at(const Offset(0.48, 0.56), 90), closeTo(raw!, 0.001));
    expect(at(const Offset(0.44, 0.48), 180), closeTo(raw, 0.001));
    expect(at(const Offset(0.52, 0.44), 270), closeTo(raw, 0.001));
  });

  test('바닥을 향하지 않는 시선에는 거리 값을 생성하지 않는다', () {
    expect(
      projection.distance(
        groundPoint: const Offset(0.5, 0.04),
        rawFrame: rawSize,
        imageRotation: 90,
        gravity: (x: 0.0, y: 9.75, z: 0.75),
        cameraHeight: 1.2,
      ),
      isNull,
    );
  });

  test('연속 세 프레임 이후 거리로 경고하며 잘리거나 어두운 영상은 수치를 지운다', () async {
    const channel = MethodChannel('bounding_worker/ground_distance');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'start' => {
          'width': 400,
          'height': 300,
          'fx': 320,
          'fy': 320,
          'cx': 200,
          'cy': 150,
        },
        'gravity' => [gravity.x, gravity.y, gravity.z],
        'stop' => null,
        _ => throw StateError(call.method),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = GroundDistance();
    await service.start(
      const CameraDescription(
        name: 'rear',
        lensDirection: CameraLensDirection.back,
        sensorOrientation: 90,
      ),
      120,
    );

    VisionFrame frame({bool dark = false}) => VisionFrame(
      InputImage.fromBytes(
        bytes: Uint8List(400 * 300 * 3 ~/ 2),
        metadata: InputImageMetadata(
          size: rawSize,
          rotation: InputImageRotation.rotation90deg,
          format: InputImageFormat.nv21,
          bytesPerRow: 400,
        ),
      ),
      rawSize.flipped,
      DeviceOrientation.portraitUp,
      dark,
    );
    final scene = WalkScene([
      const WalkObject(
        Rect.fromLTRB(0.3, 0.1, 0.7, 0.5),
        '물체',
        false,
        trackingId: 1,
      ),
    ]);
    const sensitivity = DetectionDistance.normal;

    final first = frame();
    expect(
      service
          .apply(first, scene, await service.sample(first), sensitivity)
          .dangerZone,
      isNull,
    );
    expect(
      service.apply(frame(), scene, gravity, sensitivity).dangerZone,
      isNull,
    );
    final stable = service.apply(frame(), scene, gravity, sensitivity);
    expect(stable.dangerZone, WalkZone.center);
    expect(
      stable.warning(WalkZone.center),
      startsWith('정면 약 1미터 앞에 장애물이 있습니다.'),
    );
    expect(
      stable.warning(WalkZone.center, allowDistance: false),
      isNot(contains('미터')),
    );
    expect(stable.frontDistanceBrief, '정면 약 1미터 앞에 장애물이 있습니다.');

    final clipped = WalkScene([
      const WalkObject(
        Rect.fromLTRB(0.3, 0.1, 0.7, 0.98),
        '물체',
        true,
        trackingId: 1,
      ),
    ]);
    expect(
      service.apply(frame(), clipped, gravity, sensitivity).frontDistanceBrief,
      isNull,
    );
    final dark = frame(dark: true);
    expect(await service.sample(dark), isNull);
    expect(
      service.apply(dark, scene, null, sensitivity).frontDistanceBrief,
      isNull,
    );
    await service.stop();
  });
}
