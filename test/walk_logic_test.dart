import 'dart:async';

import 'package:bounding_worker/services/obstacle_tracker.dart';
import 'package:bounding_worker/services/voice_guide.dart';
import 'package:bounding_worker/services/voice_questions.dart';
import 'package:bounding_worker/services/walk_vision.dart';
import 'package:bounding_worker/services/warning_speech.dart';
import 'package:bounding_worker/services/warning_vibration.dart';
import 'package:bounding_worker/settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart'
    show TextRecognitionScript;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('로컬 한국어 음성을 선택하고 낭독 오류 뒤 다음 안내를 재생한다', () async {
    const channel = MethodChannel('flutter_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final failedSpeak = Completer<Object?>();
    final guide = VoiceGuide();
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getVoices':
          return [
            {'locale': 'ko-KR', 'name': 'online', 'network_required': '1'},
            {
              'locale': 'ko-KR',
              'name': 'basic',
              'network_required': '0',
              'quality': '300',
            },
            {
              'locale': 'ko-KR',
              'name': 'local',
              'network_required': '0',
              'quality': '500',
            },
          ];
        case 'setVoice':
          expect(call.arguments['name'], 'local');
        case 'speak':
          if (call.arguments == '앱 안내') {
            await messenger.handlePlatformMessage(
              channel.name,
              const StandardMethodCodec().encodeMethodCall(
                const MethodCall('speak.onError', '합성 오류'),
              ),
              (_) {},
            );
            return failedSpeak.future;
          }
        case 'stop':
          if (!failedSpeak.isCompleted) failedSpeak.complete(0);
      }
      return 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(await guide.speak('앱 안내'), isFalse);
    expect(guide.isSpeaking, isFalse);
    expect(await guide.speak('다음 안내'), isTrue);
  });

  test('진동 테스트가 Android 경고 패턴을 호출한다', () async {
    const channel = MethodChannel('bounding_worker/audio');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'warningVibration');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await WarningVibration.play(), isTrue);
  });

  test('같은 방향의 경고는 계속 보이거나 잠깐 사라져도 반복하지 않는다', () {
    final speech = WarningSpeech();
    const hazard = WalkZone.center;
    expect(speech.tryStart(hazard, Duration.zero), isTrue);

    for (var second = 1; second <= 12; second++) {
      final now = Duration(seconds: second);
      speech.observe(now, [hazard]);
      expect(speech.tryStart(hazard, now), isFalse);
    }
    const brieflyLost = Duration(seconds: 14);
    speech.observe(brieflyLost, []);
    speech.observe(const Duration(seconds: 15), [hazard]);
    expect(speech.tryStart(hazard, const Duration(seconds: 15)), isFalse);
    speech.observe(const Duration(seconds: 19), []);
    expect(speech.tryStart(hazard, const Duration(seconds: 20)), isTrue);
  });

  test('다른 위험도 직전 음성 경고 뒤 6초가 지나면 읽는다', () {
    final speech = WarningSpeech();
    expect(speech.tryStart(WalkZone.center, Duration.zero), isTrue);
    const tooSoon = Duration(seconds: 3);
    speech.observe(tooSoon, [WalkZone.center, WalkZone.right]);
    expect(speech.tryStart(WalkZone.right, tooSoon), isFalse);
    const ready = Duration(seconds: 6);
    speech.observe(ready, [WalkZone.center, WalkZone.right]);
    expect(speech.tryStart(WalkZone.right, ready), isTrue);
    expect(speech.tryStart(WalkZone.center, ready), isFalse);
  });

  test('정면에 걸친 근접 물체를 먼저 경고한다', () {
    final scene = WalkScene([
      const WalkObject(Rect.fromLTRB(0, .1, .58, .9), '생활용품', true),
    ]);

    expect(scene.dangerZone, WalkZone.center);
    expect(scene.warning(WalkZone.center), contains('오른쪽 통로를 먼저 확인'));
    expect(
      scene.warning(WalkZone.center, isDark: true),
      contains('좌우 통로를 확인하기 어렵습니다'),
    );
  });

  test('작은 물체도 방향 관찰에서 제외하지 않는다', () {
    final scene = WalkScene([
      const WalkObject(Rect.fromLTRB(0, .1, .58, .9), '생활용품', true),
      const WalkObject(Rect.fromLTRB(.8, .25, .9, .5), '식물', false),
    ]);

    expect(scene.warning(WalkZone.center), contains('오른쪽에도 물체'));
    expect(scene.warning(WalkZone.center), isNot(contains('오른쪽 통로를 먼저 확인')));
    expect(scene.summary, contains('식물 1개'));
    expect(
      DetectionDistance.near.areaThreshold,
      greaterThan(DetectionDistance.far.areaThreshold),
    );
  });

  test('가까운 물체가 잘리거나 사라지면 경고를 유지하고 이후 주의로 바뀐다', () {
    final tracker = ObstacleTracker();
    final closest = WalkScene([
      const WalkObject(
        Rect.fromLTRB(.08, .06, .79, .96),
        '물체',
        true,
        trackingId: 8,
      ),
    ]);
    final clipped = WalkScene([
      const WalkObject(
        Rect.fromLTRB(.41, .78, .66, 1),
        '물체',
        false,
        trackingId: 8,
      ),
    ]);
    expect(
      tracker.update(closest, Duration.zero)?.phase,
      ObstaclePhase.visible,
    );
    expect(closest.warning(WalkZone.center), contains('아주 가까운'));
    for (var frame = 1; frame <= 5; frame++) {
      expect(
        tracker.update(clipped, Duration(milliseconds: frame * 180))?.phase,
        ObstaclePhase.held,
      );
    }
    expect(
      tracker.update(WalkScene([]), const Duration(seconds: 3))?.phase,
      ObstaclePhase.rechecking,
    );
    expect(
      tracker.update(WalkScene([]), const Duration(seconds: 20))?.phase,
      ObstaclePhase.rechecking,
    );
  });

  test('같은 물체가 화면 안에서 멀어진 모습이 여러 번 확인되면 경고가 해제된다', () {
    final tracker = ObstacleTracker();
    tracker.update(
      WalkScene([
        const WalkObject(
          Rect.fromLTRB(.04, .05, .95, .91),
          '물체',
          true,
          trackingId: 2,
        ),
      ]),
      Duration.zero,
    );
    final farther = WalkScene([
      const WalkObject(
        Rect.fromLTRB(.32, .3, .63, .62),
        '물체',
        false,
        trackingId: 2,
      ),
    ]);
    for (var frame = 1; frame <= 3; frame++) {
      expect(
        tracker.update(farther, Duration(milliseconds: frame * 180)),
        isNotNull,
      );
    }
    expect(tracker.update(farther, const Duration(milliseconds: 720)), isNull);
  });

  test('거의 같은 위치에 여러 번 그려진 박스는 하나만 유지한다', () {
    final scene = WalkScene([
      const WalkObject(Rect.fromLTRB(.27, .12, .65, .95), '물체', true),
      const WalkObject(Rect.fromLTRB(.29, .14, .67, .93), '물체', false),
    ]);
    expect(scene.objects.single.isNear, isTrue);
  });

  test('한국어 질문 키워드를 읽기와 상황 안내로 분류한다', () {
    expect(WalkQuestion.fromSpeech('앞에 뭐 있어?'), WalkQuestion.describeScene);
    expect(WalkQuestion.fromSpeech('글자 읽어 줘'), WalkQuestion.readText);
    expect(WalkQuestion.fromSpeech('지금 상황 알려 줘'), WalkQuestion.describeScene);
    expect(WalkQuestion.fromSpeech('음악 재생'), WalkQuestion.unknown);
  });

  test('ML Kit 박스 면적과 한글 OCR 응답을 해석한다', () async {
    const detector = MethodChannel('google_mlkit_object_detector');
    const reader = MethodChannel('google_mlkit_text_recognizer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var rect = {'left': -10, 'top': 0, 'right': 60, 'bottom': 63};
    messenger.setMockMethodCallHandler(detector, (call) async {
      if (call.method == 'vision#closeObjectDetector') return null;
      expect(call.method, 'vision#startObjectDetector');
      return [
        {'rect': rect, 'labels': [], 'trackingId': 1},
      ];
    });
    messenger.setMockMethodCallHandler(reader, (call) async {
      if (call.method == 'vision#closeTextRecognizer') return null;
      expect(call.method, 'vision#startTextRecognizer');
      expect(call.arguments['script'], TextRecognitionScript.korean.index);
      return {'text': ' 출입구 ', 'blocks': []};
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(detector, null);
      messenger.setMockMethodCallHandler(reader, null);
    });
    final frame = VisionFrame(
      InputImage.fromBytes(
        bytes: Uint8List(15000),
        metadata: InputImageMetadata(
          size: const Size(100, 100),
          rotation: InputImageRotation.rotation0deg,
          format: InputImageFormat.nv21,
          bytesPerRow: 100,
        ),
      ),
      const Size(100, 100),
      DeviceOrientation.portraitUp,
      false,
    );
    final vision = WalkVision();
    final normal = await vision.detect(frame, DetectionDistance.normal);
    final near = await vision.detect(frame, DetectionDistance.near);
    expect(normal.objects.single.bounds.left, 0);
    expect(normal.dangerZone, WalkZone.center);
    expect(near.dangerZone, isNull);
    rect = {'left': 45, 'top': 6, 'right': 58, 'bottom': 89};
    final narrow = await vision.detect(frame, DetectionDistance.normal);
    expect(
      narrow.objects.single.area,
      lessThan(DetectionDistance.normal.areaThreshold),
    );
    expect(narrow.dangerZone, WalkZone.center);
    expect(await vision.readText(frame), '출입구');
    await vision.close();
  });
}
