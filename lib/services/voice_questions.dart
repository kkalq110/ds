import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_to_text.dart';

enum WalkQuestion {
  readText,
  describeScene,
  unknown;

  static WalkQuestion fromSpeech(String words) {
    final text = words.replaceAll(RegExp(r'\s+'), '');
    if (text.contains('글자') || text.contains('읽어')) return readText;
    if (text.contains('상황') ||
        (text.contains('앞에') && (text.contains('뭐') || text.contains('무엇')))) {
      return describeScene;
    }
    return unknown;
  }
}

typedef VoiceQuestionResult = ({String? words, String? message});

class VoiceQuestions {
  static const _audio = MethodChannel('bounding_worker/audio');
  final _recognizer = SpeechToText();
  Completer<VoiceQuestionResult>? _pending;

  Future<VoiceQuestionResult> listen(VoidCallback onListening) async {
    if (_pending != null) return (words: null, message: '음성 질문을 처리 중입니다.');
    final pending = Completer<VoiceQuestionResult>();
    _pending = pending;

    try {
      // Android에서 로컬 인식기를 확인하고 서버로 대체되는 경로를 막습니다.
      if (await _audio.invokeMethod<bool>('hasLocalRecognizer') != true) {
        return (words: null, message: '이 기기에서 오프라인 음성 인식을 사용할 수 없습니다.');
      }
      if (pending.isCompleted) return await pending.future;

      final available = await _recognizer.initialize(
        options: [SpeechToText.androidNoBluetooth],
        onError: (error) => _finish(message: _errorMessage(error.errorMsg)),
        onStatus: (status) {
          if (status == SpeechToText.doneStatus) {
            _finish(message: '질문을 듣지 못했습니다. 다시 말씀해 주세요.');
          }
        },
      );
      if (pending.isCompleted) return await pending.future;
      if (!available) {
        return (words: null, message: '마이크 권한과 기기의 음성 인식 설정을 확인해 주세요.');
      }

      await _audio.invokeMethod<void>('listenTone');
      if (pending.isCompleted) return await pending.future;
      onListening();
      await _recognizer.listen(
        listenOptions: SpeechListenOptions(
          localeId: 'ko_KR',
          onDevice: true,
          partialResults: false,
          listenFor: const Duration(seconds: 8),
          pauseFor: const Duration(seconds: 2),
        ),
        onResult: (result) {
          if (result.finalResult && identical(_pending, pending)) {
            final words = result.recognizedWords.trim();
            if (words.isNotEmpty) _finish(words: words);
          }
        },
      );
      return await pending.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => (words: null, message: '질문을 듣지 못했습니다. 다시 말씀해 주세요.'),
      );
    } catch (error) {
      debugPrint('음성 인식 오류: $error');
      return (words: null, message: '오프라인 음성 인식을 시작할 수 없습니다.');
    } finally {
      await _stopRecognizer();
      _pending = null;
    }
  }

  Future<void> cancel() async {
    if (_pending == null) return;
    _finish();
    await _stopRecognizer();
  }

  Future<void> _stopRecognizer() async {
    try {
      if (_recognizer.isAvailable) await _recognizer.cancel();
    } catch (error) {
      debugPrint('음성 인식 종료 오류: $error');
    }
  }

  void _finish({String? words, String? message}) {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.complete((words: words, message: message));
    }
  }

  String _errorMessage(String code) {
    return switch (code) {
      'error_language_not_supported' ||
      'error_language_unavailable' => '기기에 한국어 오프라인 음성 인식 언어를 설치해 주세요.',
      'error_permission' => '바운딩 워커의 마이크 권한을 허용해 주세요.',
      'error_no_match' || 'error_speech_timeout' => '질문을 듣지 못했습니다. 다시 말씀해 주세요.',
      _ => '음성 인식에 실패했습니다. 오프라인 한국어 음성 인식 설정을 확인해 주세요.',
    };
  }
}
