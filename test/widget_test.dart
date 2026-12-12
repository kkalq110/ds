import 'dart:async';

import 'package:bounding_worker/main.dart';
import 'package:bounding_worker/settings.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('작은 화면과 가로 화면에서 시작 버튼이 표시된다', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      BoundingWalkerApp(
        settings: WalkSettings(await SharedPreferences.getInstance()),
      ),
    );

    for (final size in [const Size(320, 568), const Size(720, 320)]) {
      tester.view.physicalSize = size;
      await tester.pump();

      final startButton = find.widgetWithText(FilledButton, '보행 시작');
      expect(startButton.hitTestable(), findsOneWidget);
      expect(tester.getSize(startButton).width, lessThan(size.width));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('시작 버튼이 카메라 화면을 열고 닫기 버튼이 홈으로 돌아간다', (tester) async {
    const cameraChannel = MethodChannel('plugins.flutter.io/camera');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(cameraChannel, (call) async {
      expect(call.method, 'availableCameras');
      return <Object>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(cameraChannel, null));

    await tester.pumpWidget(
      BoundingWalkerApp(
        settings: WalkSettings(await SharedPreferences.getInstance()),
      ),
    );
    expect(find.text('바운딩 워커'), findsOneWidget);
    final settings = find.widgetWithIcon(IconButton, Icons.settings_outlined);
    expect(tester.widget<IconButton>(settings).onPressed, isNotNull);

    await tester.tap(find.text('보행 시작'));
    await tester.pumpAndSettle();
    expect(find.text('후면 카메라'), findsOneWidget);
    expect(find.text('이 기기에서 후면 카메라를 찾을 수 없습니다.'), findsOneWidget);

    await tester.tap(find.text('종료'));
    await tester.pumpAndSettle();
    expect(find.text('보행 시작'), findsOneWidget);
  });

  testWidgets('톱니바퀴를 누르면 감지 민감도와 안내 설정이 표시된다', (tester) async {
    const tts = MethodChannel('flutter_tts');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(tts, (call) async {
      expect(call.method, 'getVoices');
      return [
        {'locale': 'ko-KR', 'name': 'local', 'network_required': '0'},
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(tts, null));
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      BoundingWalkerApp(settings: WalkSettings(preferences)),
    );
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    final normal = find.widgetWithText(ChoiceChip, '보통');
    expect(tester.widget<ChoiceChip>(normal).selected, isTrue);
    expect(find.text('가까움'), findsOneWidget);
    expect(find.text('멀리'), findsOneWidget);
    expect(find.text('자동 음성 안내'), findsOneWidget);
    expect(find.text('진동'), findsOneWidget);
    expect(find.text('진동 테스트'), findsOneWidget);
    await tester.tap(find.text('멀리'));
    await tester.pumpAndSettle();
    expect((WalkSettings(preferences)..load()).distance, DetectionDistance.far);

    await tester.scrollUntilVisible(find.text('빠르게'), 100);
    await tester.tap(find.text('빠르게'));
    await tester.pumpAndSettle();
    expect((WalkSettings(preferences)..load()).voiceSpeed, GuideSpeed.fast);

    final heightSelector = find.text('거리 추정 끄기');
    await tester.scrollUntilVisible(heightSelector, 100);
    await tester.tap(heightSelector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('카메라 높이 120 cm').last);
    await tester.pumpAndSettle();
    expect((WalkSettings(preferences)..load()).cameraHeightCm, 120);
  });

  testWidgets('카메라 연결이 끊기면 오류를 표시하고 다시 연결할 수 있다', (tester) async {
    final camera = _CameraStub.install();
    await _openCameraScreen(tester);

    camera.disconnect();
    await tester.pumpAndSettle();

    expect(find.text('카메라 연결이 끊겼습니다. 다시 시도해 주세요.'), findsOneWidget);
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();
    expect(find.text('보행 감지 준비 중'), findsOneWidget);
    await tester.tap(find.text('종료'));
    await tester.pumpAndSettle();
  });

  testWidgets('뒤로 간 직후 재시작하면 이전 카메라가 해제된 뒤 연결한다', (tester) async {
    final release = Completer<void>();
    final camera = _CameraStub.install(release: release.future);
    await _openCameraScreen(tester);

    try {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('보행 시작'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(camera.opens, 1);
    } finally {
      release.complete();
    }
    await tester.pumpAndSettle();
    expect(camera.opens, 2);
    expect(find.text('보행 감지 준비 중'), findsOneWidget);
    await tester.tap(find.text('종료'));
    await tester.pumpAndSettle();
  });
}

Future<void> _openCameraScreen(WidgetTester tester) async {
  await tester.pumpWidget(
    BoundingWalkerApp(
      settings: WalkSettings(await SharedPreferences.getInstance()),
    ),
  );
  await tester.tap(find.text('보행 시작'));
  await tester.pumpAndSettle();
  expect(find.text('보행 감지 준비 중'), findsOneWidget);
}

class _CameraStub extends CameraPlatform {
  _CameraStub(this.release);

  final Future<void>? release;
  final _errors = <int, Completer<CameraErrorEvent>>{};
  final _frames = <int, StreamController<CameraImageData>>{};
  int opens = 0;

  static _CameraStub install({Future<void>? release}) {
    final previous = CameraPlatform.instance;
    final camera = _CameraStub(release);
    CameraPlatform.instance = camera;
    addTearDown(() => CameraPlatform.instance = previous);
    return camera;
  }

  void disconnect() =>
      _errors[opens]!.complete(CameraErrorEvent(opens, 'disconnected'));

  @override
  Future<List<CameraDescription>> availableCameras() async => [
    const CameraDescription(
      name: 'rear',
      lensDirection: CameraLensDirection.back,
      sensorOrientation: 90,
    ),
  ];

  @override
  Future<int> createCameraWithSettings(
    CameraDescription camera,
    MediaSettings settings,
  ) async => ++opens;

  @override
  Future<void> initializeCamera(
    int cameraId, {
    ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown,
  }) async {}

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(
        CameraInitializedEvent(
          cameraId,
          640,
          480,
          ExposureMode.auto,
          true,
          FocusMode.auto,
          true,
        ),
      );

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => Stream.fromFuture(
    (_errors[cameraId] = Completer<CameraErrorEvent>()).future,
  );

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      const Stream.empty();

  @override
  bool supportsImageStreaming() => true;

  @override
  Stream<CameraImageData> onStreamedFrameAvailable(
    int cameraId, {
    CameraImageStreamOptions? options,
  }) => (_frames[cameraId] = StreamController<CameraImageData>(
    onCancel: () async {},
  )).stream;

  @override
  Widget buildPreview(int cameraId) => const SizedBox.expand();

  @override
  Future<void> dispose(int cameraId) async {
    final error = _errors.remove(cameraId);
    if (error != null && !error.isCompleted) {
      error.complete(CameraErrorEvent(cameraId, 'disposed'));
    }
    unawaited(_frames.remove(cameraId)?.close());
    if (release != null) await release;
  }
}
