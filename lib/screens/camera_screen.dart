import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/floor_vision.dart';
import '../services/ground_distance.dart';
import '../services/obstacle_tracker.dart';
import '../services/voice_guide.dart';
import '../services/voice_questions.dart';
import '../services/walk_vision.dart';
import '../services/warning_speech.dart';
import '../services/warning_vibration.dart';
import '../settings.dart';

class CameraScreen extends StatefulWidget {
  const CameraScreen({
    super.key,
    required this.settings,
    required this.guide,
    required this.questions,
  });

  final WalkSettings settings;
  final VoiceGuide guide;
  final VoiceQuestions questions;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver {
  // 이전 화면이 카메라 해제를 끝낸 뒤 다음 화면이 열 수 있게 순서를 공유합니다.
  static Future<void>? _pendingCameraTask;

  final _vision = WalkVision();
  final _floorVision = FloorVision();
  final _groundDistance = GroundDistance();
  final _obstacles = ObstacleTracker();
  final _warningSpeech = WarningSpeech();
  final _clock = Stopwatch()..start();
  CameraController? _controller;
  Future<void>? _detectionTask;
  Future<void>? _floorScanTask;
  Future<String>? _reading;
  Timer? _freshnessTimer;
  bool _inBackground = false;
  bool _closing = false;
  int _session = 0;
  int _successfulFrames = 0;
  Duration _nextFrameAt = Duration.zero;
  Duration _nextDetectionAt = Duration.zero;
  Duration _nextFloorScanAt = Duration.zero;
  Duration _nextVibrationAt = Duration.zero;
  VisionFrame? _latestFrame;
  VisionFrame? _detectedFrame;
  WalkScene? _scene;
  ObstacleNotice? _obstacle;
  FloorNotice? _floorNotice;
  String? _cameraError;
  String? _detectionError;
  String? _questionStatus;
  String? _answer;

  bool get _active => mounted && !_inBackground && !_closing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updateCamera();
    _freshnessTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_detectedFrame?.isRecent == false ||
          (_scene == null && _obstacle?.phase == ObstaclePhase.held)) {
        _clearScene(floorViewLost: _latestFrame?.isRecent != true);
      } else if (_floorNotice != null) {
        _refreshFloorNotice();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closing) return;
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (_inBackground) return;
        _inBackground = true;
        _suspendVoice();
        _updateCamera(close: true);
      case AppLifecycleState.resumed:
        _inBackground = false;
        _updateCamera();
      case AppLifecycleState.inactive:
        // 시스템 권한 팝업이 떠 있는 동안에는 화면의 카메라를 유지합니다.
        break;
    }
  }

  Future<void> _updateCamera({bool close = false}) {
    final task = (_pendingCameraTask ?? Future<void>.value()).then((_) async {
      if (close || !_active) {
        final controller = _controller;
        controller?.removeListener(_handleCameraError);
        _controller = null;
        _latestFrame = null;
        _successfulFrames = 0;
        _nextDetectionAt = Duration.zero;
        _nextFloorScanAt = Duration.zero;
        _floorVision.reset();
        _clearScene();
        if (mounted && controller != null) setState(() {});
        await _groundDistance.stop();
        await _disposeCamera(controller);
      } else if (_controller == null && _cameraError == null) {
        await _openCamera();
      }
    });
    _pendingCameraTask = task;
    return task.whenComplete(() {
      if (identical(_pendingCameraTask, task)) _pendingCameraTask = null;
    });
  }

  Future<void> _openCamera() async {
    CameraController? opening;
    try {
      final cameras = await availableCameras();
      final rear = cameras
          .where((camera) => camera.lensDirection == CameraLensDirection.back)
          .firstOrNull;
      if (!_active) return;
      if (rear == null) {
        setState(() => _cameraError = '이 기기에서 후면 카메라를 찾을 수 없습니다.');
        return;
      }

      opening = CameraController(
        rear,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.nv21,
      );
      if (!opening.supportsImageStreaming()) {
        setState(() => _cameraError = '이 기기에서는 카메라 영상을 분석할 수 없습니다.');
        return;
      }
      await opening.initialize();
      if (!_active) return;

      final controller = opening;
      await _groundDistance.start(rear, widget.settings.cameraHeightCm);
      if (!_active) return;
      await controller.startImageStream((image) => _onFrame(image, controller));
      if (!_active) return;
      setState(() {
        _controller = controller;
        _detectionError = null;
      });
      opening = null;
      controller.addListener(_handleCameraError);
      _handleCameraError();
    } on CameraException catch (error) {
      if (!_active) return;
      setState(() {
        _cameraError = switch (error.code) {
          'CameraAccessDenied' ||
          'CameraAccessDeniedWithoutPrompt' ||
          'CameraAccessRestricted' => '기기 설정에서 바운딩 워커의 카메라 권한을 허용해 주세요.',
          _ => '카메라를 열 수 없습니다. 잠시 후 다시 시도해 주세요.',
        };
      });
    } catch (error) {
      debugPrint('카메라 시작 오류: $error');
      if (_active) setState(() => _cameraError = '이 환경에서는 카메라를 사용할 수 없습니다.');
    } finally {
      if (opening != null) await _groundDistance.stop();
      await _disposeCamera(opening);
    }
  }

  void _handleCameraError() {
    final error = _controller?.value.errorDescription;
    if (!_active || error == null || _cameraError != null) return;

    debugPrint('카메라 연결 오류: $error');
    setState(() => _cameraError = '카메라 연결이 끊겼습니다. 다시 시도해 주세요.');
    _suspendVoice();
    _updateCamera(close: true);
  }

  Future<void> _disposeCamera(CameraController? controller) async {
    if (controller == null) return;
    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (error) {
      debugPrint('영상 스트림 종료 오류: $error');
    }
    try {
      await controller.dispose();
    } catch (error) {
      debugPrint('카메라 해제 오류: $error');
    }
  }

  void _onFrame(CameraImage image, CameraController controller) {
    if (!_active ||
        _controller != controller ||
        _clock.elapsed < _nextFrameAt) {
      return;
    }
    _nextFrameAt = _clock.elapsed + const Duration(milliseconds: 180);
    final frame = VisionFrame.fromCamera(image, controller);
    if (frame == null) {
      _latestFrame = null;
      _clearScene(error: '이 카메라 영상은 감지에 사용할 수 없습니다.');
      return;
    }
    _latestFrame = frame;
    if (_detectedFrame != null &&
        _detectedFrame!.orientation != frame.orientation) {
      _clearScene();
    }

    // 계단과 턱의 영상 패턴은 객체 인식기가 준비되기 전에도 검사합니다.
    _floorVision.observeEdges(frame, _clock.elapsed);
    _refreshFloorNotice();
    if (_floorNotice != null) _warn();

    // 검사 중 새 프레임은 쌓아 두지 않고 가장 최근 영상만 기억합니다.
    if (_detectionTask != null || _reading != null) return;
    final session = _session;
    _startFloorScan(frame, session);
    if (_clock.elapsed < _nextDetectionAt) return;
    _detectionTask = _detect(
      frame,
      session,
    ).whenComplete(() => _detectionTask = null);
  }

  Future<void> _detect(VisionFrame frame, int session) async {
    try {
      // 감지 처리 이후의 기울기 대신 프레임을 받았을 때의 중력을 사용합니다.
      final gravity = _groundDistance.sample(frame);
      final sensitivity = widget.settings.distance;
      final detections = await _vision.detect(frame, sensitivity);
      final observation = await gravity;
      if (!_active || session != _session || !frame.isRecent) return;
      if (frame.orientation != _controller?.value.deviceOrientation) return;
      final scene = _groundDistance.apply(
        frame,
        detections,
        observation,
        sensitivity,
      );
      if (_latestFrame?.isDark == false) {
        _floorVision.observeObjects(frame, scene, _clock.elapsed);
      }
      final floor = _floorVision.current(_clock.elapsed);
      _successfulFrames++;
      // 스트림 모델이 처음 몇 프레임에서 내놓는 빈 결과는 준비 중으로 표시합니다.
      if (_successfulFrames < 3 && scene.objects.isEmpty && floor == null) {
        return;
      }
      setState(() {
        _scene = scene;
        _obstacle = _obstacles.update(scene, _clock.elapsed);
        _setFloorNotice(floor);
        _detectedFrame = frame;
        _detectionError = null;
      });
      _warn();
    } catch (error) {
      if (!_active || session != _session) return;
      if (_detectionError == null) debugPrint('객체 감지 오류: $error');
      _nextDetectionAt = _clock.elapsed + const Duration(seconds: 2);
      _successfulFrames = 0;
      _clearScene(error: '객체 감지 준비 중 · 모델 상태 확인 중', floorViewLost: false);
    }
  }

  void _startFloorScan(VisionFrame frame, int session) {
    final now = _clock.elapsed;
    if (frame.isDark || _floorScanTask != null || now < _nextFloorScanAt) {
      return;
    }
    _nextFloorScanAt = now + const Duration(milliseconds: 900);
    _floorScanTask = _scanFloor(
      frame,
      session,
      now,
    ).whenComplete(() => _floorScanTask = null);
  }

  Future<void> _scanFloor(
    VisionFrame frame,
    int session,
    Duration startedAt,
  ) async {
    try {
      final cue = await _floorVision.scanLowerImage(frame);
      if (!_active ||
          session != _session ||
          _latestFrame?.isDark != false ||
          frame.orientation != _controller?.value.deviceOrientation ||
          DateTime.now().difference(frame.time) >
              const Duration(milliseconds: 1500)) {
        return;
      }
      _floorVision.observeCrop(cue, startedAt);
      _refreshFloorNotice();
      _warn();
    } catch (error) {
      if (!_active || session != _session) return;
      // 하단 영상 분석 실패는 기존 카메라 감지에 영향을 주지 않습니다.
      debugPrint('발밑 물체 분석 오류: $error');
      _nextFloorScanAt = _clock.elapsed + const Duration(seconds: 3);
    }
  }

  void _refreshFloorNotice() {
    final next = _floorVision.current(_clock.elapsed);
    if (next?.cue == _floorNotice?.cue &&
        next?.visible == _floorNotice?.visible) {
      return;
    }
    if (mounted) setState(() => _setFloorNotice(next));
  }

  void _setFloorNotice(FloorNotice? next) {
    final newlyVisible = next?.visible == true && _floorNotice == null;
    _floorNotice = next;
    if (newlyVisible) _nextVibrationAt = Duration.zero;
  }

  void _clearScene({String? error, bool floorViewLost = true}) {
    if (floorViewLost) _floorVision.loseView();
    final floor = _floorVision.current(_clock.elapsed);
    final obstacle = _obstacles.update(null, _clock.elapsed);
    final changed =
        _scene != null ||
        obstacle?.phase != _obstacle?.phase ||
        floor?.cue != _floorNotice?.cue ||
        floor?.visible != _floorNotice?.visible ||
        (error != null && error != _detectionError);
    _scene = null;
    _detectedFrame = null;
    _obstacle = obstacle;
    _setFloorNotice(floor);
    if (error != null) _detectionError = error;
    if (mounted && changed) setState(() {});
    _warn();
  }

  void _warn() {
    if (!_active || _controller == null) return;
    final obstacle = _obstacle;
    final floor = _floorNotice;
    final now = _clock.elapsed;
    // 단차 표현이나 거리 문구가 바뀌어도 같은 위험으로 기억합니다.
    final floorKind = switch (floor?.cue.kind) {
      FloorKind.stairs || FloorKind.step => FloorKind.step,
      FloorKind.object => FloorKind.object,
      null => null,
    };
    final obstacleZone = obstacle?.phase == ObstaclePhase.rechecking
        ? null
        : obstacle?.zone;
    _warningSpeech.observe(now, [floorKind, obstacleZone]);
    // 진동은 TTS가 말하는 중에도 별도 간격으로 울립니다.
    if ((floor?.visible == true ||
            (obstacle != null && obstacle.phase != ObstaclePhase.rechecking)) &&
        widget.settings.vibrationEnabled &&
        now >= _nextVibrationAt) {
      _nextVibrationAt = now + const Duration(milliseconds: 2500);
      unawaited(WarningVibration.play());
    }
    if (!widget.settings.voiceEnabled ||
        _questionStatus != null ||
        widget.guide.isSpeaking) {
      return;
    }

    // 놓친 물체를 다시 확인하는 상태는 화면과 음성 질문에 남겨 둡니다.
    final Enum? hazard;
    if (floor != null) {
      hazard = floor.visible ? floorKind : null;
    } else {
      hazard =
          obstacle?.phase == ObstaclePhase.visible &&
              _detectedFrame?.isRecent == true
          ? obstacleZone
          : null;
    }
    if (hazard == null) return;
    final message = _obstacleMessage();
    if (message != null && _warningSpeech.tryStart(hazard, now)) {
      unawaited(widget.guide.speak(message));
    }
  }

  String? _obstacleMessage() {
    final floor = _floorNotice;
    if (floor != null) return floor.guidance;

    final obstacle = _obstacle;
    if (obstacle == null) return null;
    final frame = _detectedFrame;
    return obstacle.phase == ObstaclePhase.visible && frame?.isRecent == true
        ? _scene?.warning(
            obstacle.zone,
            isDark: frame!.isDark,
            allowDistance: frame.isFreshForDistance,
          )
        : obstacle.uncertainGuidance;
  }

  Future<void> _askQuestion() async {
    if (!_active || _controller == null || _questionStatus != null) return;
    final session = _session;
    setState(() {
      _questionStatus = '음성 질문 준비 중';
      _answer = null;
    });
    if (widget.settings.vibrationEnabled) {
      unawaited(HapticFeedback.mediumImpact());
    }

    try {
      // 앱이 말하던 음성을 마이크가 받아쓰지 않도록 먼저 멈춥니다.
      await widget.guide.stop();
      if (!_active || session != _session) return;
      final result = await widget.questions.listen(() {
        if (_active && session == _session) {
          setState(() => _questionStatus = '말씀하세요');
        }
      });
      if (!_active || session != _session) return;
      setState(() => _questionStatus = '답변 준비 중');
      final words = result.words;
      final answer = words == null
          ? result.message
          : await _answerQuestion(words);
      if (!_active || session != _session || answer == null) return;
      setState(() {
        _answer = answer;
        _questionStatus = '음성 답변 중';
      });
      // 직접 요청한 답변은 자동 경고 설정과 별도로 읽어 줍니다.
      final spoken = await widget.guide.speak(answer);
      if (!spoken && _active && session == _session) {
        setState(() => _answer = '한국어 음성을 사용할 수 없습니다. $answer');
      }
    } finally {
      if (_active && session == _session) {
        setState(() => _questionStatus = null);
      }
    }
  }

  Future<String> _answerQuestion(String words) async {
    switch (WalkQuestion.fromSpeech(words)) {
      case WalkQuestion.readText:
        final frame = _latestFrame;
        if (frame == null || !frame.isRecent) {
          return '읽을 카메라 영상이 준비되지 않았습니다. 잠시 후 다시 말씀해 주세요.';
        }
        try {
          // 버튼을 누르고 질문을 마친 시점의 최근 한 프레임을 읽습니다.
          final reading = _vision.readText(frame);
          _reading = reading;
          final text = await reading;
          return text.isEmpty ? '읽을 수 있는 글자가 감지되지 않았습니다.' : text;
        } catch (error) {
          debugPrint('글자 인식 오류: $error');
          return '글자를 읽는 중 문제가 발생했습니다.';
        } finally {
          _reading = null;
        }
      case WalkQuestion.describeScene:
        final frame = _latestFrame;
        final scene = _detectedFrame?.isRecent == true ? _scene : null;
        final light = frame == null || !frame.isRecent
            ? '영상 밝기를 확인할 수 없습니다.'
            : frame.isDark
            ? '카메라 영상이 어둡습니다.'
            : '카메라 영상이 어둡지 않습니다.';
        final distance = _detectedFrame?.isFreshForDistance == true
            ? scene?.frontDistanceBrief
            : null;
        final sides = scene != null && scene.objects.isNotEmpty
            ? scene.sideReport(isDark: frame?.isDark ?? true)
            : '';
        final guidance = _obstacleMessage() ?? [?distance, sides].join(' ');
        final summary = scene?.summary ?? '물체 감지 결과를 준비 중입니다.';
        return '$guidance $summary $light'.trim();
      case WalkQuestion.unknown:
        return '글자 읽어줘, 또는 지금 상황 알려줘라고 말씀해 주세요.';
    }
  }

  void _suspendVoice() {
    _session++;
    _questionStatus = null;
    _answer = null;
    unawaited(widget.questions.cancel());
    unawaited(widget.guide.stop());
  }

  Future<void> _closeVision() async {
    try {
      await _detectionTask;
      await _floorScanTask;
      await _reading;
    } catch (_) {
      // 처리 중이던 요청이 실패했더라도 인식기는 닫습니다.
    } finally {
      try {
        await Future.wait([_vision.close(), _floorVision.close()]);
      } catch (error) {
        debugPrint('인식기 종료 오류: $error');
      }
    }
  }

  void _closeScreen() {
    if (_closing) return;
    _closing = true;
    _freshnessTimer?.cancel();
    _suspendVoice();
    unawaited(_updateCamera(close: true).then((_) => _closeVision()));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closeScreen();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final floor = _floorNotice;
    final obstacle = _obstacle;
    final String status;
    final Color color;
    if (floor != null) {
      status = floor.banner;
      color = obstacle?.phase == ObstaclePhase.visible
          ? const Color(0xFF9E2028)
          : const Color(0xFF805400);
    } else if (obstacle != null) {
      status = obstacle.banner;
      color = obstacle.phase == ObstaclePhase.rechecking
          ? const Color(0xFF805400)
          : const Color(0xFF9E2028);
    } else if (_detectedFrame?.isDark == true) {
      status = '어두워 발밑을 확인하기 어려움';
      color = const Color(0xFF805400);
    } else if (_scene != null) {
      status = '근접 경고 없음';
      color = const Color(0xFF155B40);
    } else {
      status = _detectionError ?? '보행 감지 준비 중';
      color = const Color(0xFF333333);
    }

    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _closeScreen();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('후면 카메라')),
        body: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsets.only(bottom: _controller == null ? 84 : 0),
                child: Center(child: _buildPreview()),
              ),
              if (_controller != null)
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: _buildBanner(status, color),
                  ),
                ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: _buildControls(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControls(BuildContext context) {
    final style = FilledButton.styleFrom(minimumSize: const Size(0, 64));
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: FilledButton.icon(
            onPressed: _controller != null && _questionStatus == null
                ? _askQuestion
                : null,
            style: style,
            icon: const Icon(Icons.mic),
            label: const Text('음성으로 질문하기', textAlign: TextAlign.center),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: FilledButton.tonal(
            onPressed: () {
              if (widget.settings.vibrationEnabled) {
                unawaited(HapticFeedback.mediumImpact());
              }
              Navigator.of(context).pop();
            },
            style: style,
            child: const Text('종료'),
          ),
        ),
      ],
    );
  }

  Widget _buildBanner(String status, Color color) {
    final note = _questionStatus ?? _answer;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              status,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            if (note != null)
              Semantics(
                liveRegion:
                    _questionStatus != null || !widget.settings.voiceEnabled,
                child: Text(
                  note,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreview() {
    final controller = _controller;
    final scene = _scene;
    final frame = _detectedFrame ?? _latestFrame;
    final floor = _floorNotice;
    final floorBounds = floor != null && floor.visible
        ? floor.cue.bounds
        : null;
    if (controller != null) {
      return CameraPreview(
        controller,
        child: frame != null && (scene != null || floorBounds != null)
            ? ClipRect(
                child: CustomPaint(
                  painter: ObstaclePainter(
                    scene ?? WalkScene([]),
                    frame.size,
                    floorBounds: floorBounds,
                  ),
                ),
              )
            : null,
      );
    }
    final error = _cameraError;
    if (error == null) {
      return const CircularProgressIndicator(semanticsLabel: '카메라를 여는 중');
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(error, textAlign: TextAlign.center),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              setState(() => _cameraError = null);
              _updateCamera();
            },
            child: const Text('다시 시도'),
          ),
        ],
      ),
    );
  }
}
