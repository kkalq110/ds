import 'package:bounding_worker/services/floor_frame.dart';
import 'package:bounding_worker/services/floor_vision.dart';
import 'package:bounding_worker/services/walk_vision.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('세 차례 이어지는 계단 모양을 경고하고 화면에서 사라져도 짧게 유지한다', () {
    final stairs = _frame((x, y) => y < 70 || (y >= 82 && y < 94) ? 150 : 77);
    final floor = FloorVision();

    floor.observeEdges(stairs, Duration.zero);
    expect(floor.current(Duration.zero), isNull);
    const second = Duration(milliseconds: 180);
    floor.observeEdges(stairs, second);
    expect(floor.current(second), isNull);
    const third = Duration(milliseconds: 360);
    floor.observeEdges(stairs, third);
    final notice = floor.current(third);
    expect(notice?.cue.kind, FloorKind.stairs);
    expect(notice?.guidance, contains('계단으로 보이는'));

    final plain = _frame((_, _) => 150);
    const fourth = Duration(milliseconds: 530);
    floor.observeEdges(plain, fourth);
    final held = floor.current(fourth);
    expect(held?.visible, isFalse);
    expect(held?.banner, contains('발밑 다시 확인'));
    expect(floor.current(const Duration(seconds: 3)), isNull);
  });

  test('턱처럼 두께가 보이는 경계와 얇은 줄을 구분한다', () {
    final riser = _frame((_, y) => y >= 76 && y < 87 ? 68 : 145);
    final stripe = _frame((_, y) => y == 81 ? 68 : 145);
    final vertical = _frame((x, _) => x % 16 < 6 ? 65 : 160);
    final dark = _frame((x, y) => y >= 76 && y < 87 ? 9 : 36);

    expect(findFloorEdge(FloorFrame.fromVision(riser)!)?.kind, FloorKind.step);
    expect(findFloorEdge(FloorFrame.fromVision(stripe)!), isNull);
    expect(findFloorEdge(FloorFrame.fromVision(vertical)!), isNull);
    expect(findFloorEdge(FloorFrame.fromVision(dark)!), isNull);
  });

  test('전체 화면에서 정면 하단에 반복해 보이는 작은 물체를 경고한다', () {
    final frame = _frame((_, _) => 150);
    final scene = WalkScene([
      const WalkObject(Rect.fromLTRB(0.43, 0.76, 0.55, 0.87), '작은 물체', false),
      const WalkObject(Rect.fromLTRB(0.04, 0.83, 0.16, 0.94), '옆 물체', false),
    ]);
    final floor = FloorVision();

    floor.observeObjects(frame, scene, Duration.zero);
    expect(floor.current(Duration.zero), isNull);
    const second = Duration(milliseconds: 190);
    floor.observeObjects(frame, scene, second);
    final notice = floor.current(second);
    expect(notice?.cue.kind, FloorKind.object);
    expect(notice?.cue.bounds, const Rect.fromLTRB(0.43, 0.76, 0.55, 0.87));
    expect(notice?.guidance, contains('발밑에 걸릴 수 있는 물체'));
  });

  test('회전된 하단 NV21의 박스를 전체 화면 좌표로 복원한다', () {
    final frame = _frame(
      (x, y) => (x + 2 * y) % 256,
      rotation: InputImageRotation.rotation90deg,
    );
    final crop = FloorFrame.fromVision(frame)!.cropFloor()!;
    final metadata = crop.image.metadata!;
    final bytes = crop.image.bytes!;
    final width = metadata.size.width.toInt();
    final height = metadata.size.height.toInt();
    final left = (crop.region.top * 160).round();
    final top = ((1 - crop.region.right) * 120).round();

    expect(width.isEven && height.isEven, isTrue);
    expect(bytes.length, width * height * 3 ~/ 2);
    expect(bytes.first, (left + 2 * top) % 256);
    expect(bytes[width * height], (160 * (top ~/ 2) + left) % 256);
    expect(crop.orientedSize, metadata.size.flipped);

    final w = crop.orientedSize.width;
    final h = crop.orientedSize.height;
    final bounds = crop.restoreBox(
      Rect.fromLTRB(w * 0.4, h * 0.65, w * 0.6, h * 0.82),
    )!;
    expect(bounds.center.dx, closeTo(0.5, 0.02));
    expect(bounds.bottom, greaterThan(0.80));
    expect(crop.restoreBox(Offset.zero & crop.orientedSize), isNull);
  });

  test('두 번의 실제 하단 분석에서 확인한 물체만 경고한다', () async {
    const channel = MethodChannel('google_mlkit_object_detector');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final frame = _frame((_, _) => 130);
    final crop = FloorFrame.fromVision(frame)!.cropFloor()!;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'vision#closeObjectDetector') return null;
      expect(call.method, 'vision#startObjectDetector');
      final options = call.arguments['options'] as Map;
      expect(options['mode'], DetectionMode.single.index);
      final w = crop.orientedSize.width;
      final h = crop.orientedSize.height;
      return [
        {
          'rect': {
            'left': 0.40 * w,
            'top': 0.58 * h,
            'right': 0.60 * w,
            'bottom': 0.81 * h,
          },
          'labels': [],
          'trackingId': null,
        },
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final floor = FloorVision();
    final first = await floor.scanLowerImage(frame);
    expect(first?.kind, FloorKind.object);
    floor.observeCrop(first, Duration.zero);
    expect(floor.current(const Duration(milliseconds: 600)), isNull);
    final second = await floor.scanLowerImage(frame);
    const next = Duration(milliseconds: 900);
    floor.observeCrop(second, next);
    expect(floor.current(next)?.visible, isTrue);
    await floor.close();
  });
}

VisionFrame _frame(
  int Function(int x, int y) luminance, {
  InputImageRotation rotation = InputImageRotation.rotation0deg,
}) {
  const width = 160;
  const height = 120;
  final bytes = Uint8List(width * height * 3 ~/ 2);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      bytes[y * width + x] = luminance(x, y);
    }
  }
  for (var index = 0; index < width * height ~/ 2; index++) {
    bytes[width * height + index] = index % 256;
  }
  const rawSize = Size(160, 120);
  final turned =
      rotation == InputImageRotation.rotation90deg ||
      rotation == InputImageRotation.rotation270deg;
  return VisionFrame(
    InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: rawSize,
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytesPerRow: width,
      ),
    ),
    turned ? rawSize.flipped : rawSize,
    DeviceOrientation.portraitUp,
    false,
  );
}
