import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../settings.dart';

class GuideVoice {
  const GuideVoice(this.name, this.locale, this.quality, this.latency);

  final String name;
  final String locale;
  final int quality;
  final int latency;
}

class VoiceGuide {
  VoiceGuide({WalkSettings? settings}) : _settings = settings {
    _tts.setErrorHandler((_) {
      final failure = _failure;
      if (failure != null && !failure.isCompleted) failure.complete(false);
    });
  }

  final FlutterTts _tts = FlutterTts();
  final WalkSettings? _settings;
  ({String? voice, double rate})? _readyFor;
  bool _speaking = false;
  int _request = 0;
  Completer<bool>? _failure;

  bool get isSpeaking => _speaking;

  Future<bool> speak(String message) async {
    if (_speaking) return false;
    final request = ++_request;
    _speaking = true;

    try {
      final config = (
        voice: _settings?.voiceName,
        rate: (_settings?.voiceSpeed ?? GuideSpeed.normal).rate,
      );
      if (_readyFor != config) {
        final ready = await _prepareVoice(
          config.voice,
          config.rate,
        ).timeout(const Duration(seconds: 8), onTimeout: () => false);
        _readyFor = ready ? config : null;
      }
      if (_readyFor == null || request != _request) return false;

      // 문서처럼 긴 OCR 결과는 Android 음성 엔진의 입력 길이에 맞춰 나눕니다.
      for (final part in RegExp(
        r'.{1,1000}',
        dotAll: true,
        unicode: true,
      ).allMatches(message)) {
        if (request != _request || !await _speakPart(part.group(0)!)) {
          return false;
        }
      }
      return request == _request;
    } catch (error) {
      debugPrint('음성 출력 오류: $error');
      return false;
    } finally {
      if (request == _request) {
        _speaking = false;
        _failure = null;
      }
    }
  }

  Future<bool> _speakPart(String text) async {
    final failure = _failure = Completer<bool>();
    final spoken = await Future.any(
      [_tts.speak(text).then((value) => value == 1), failure.future],
    ).timeout(Duration(seconds: 12 + text.length ~/ 5), onTimeout: () => false);
    // 일부 Android 엔진은 오류가 나면 원래 speak 호출에 응답하지 않습니다.
    if (!spoken && identical(_failure, failure)) await _tts.stop();
    return spoken;
  }

  Future<List<GuideVoice>> availableVoices() async {
    final List<dynamic> voices;
    try {
      final result = await _tts.getVoices.timeout(const Duration(seconds: 8));
      if (result is! List) return [];
      voices = result;
    } catch (_) {
      return [];
    }

    // 설치된 한국어 음성을 품질 순으로 나열합니다.
    final korean = voices
        .whereType<Map>()
        .where((voice) {
          final locale = voice['locale']?.toString().toLowerCase() ?? '';
          final features = voice['features'].toString();
          return (locale == 'ko' ||
                  locale.startsWith('ko-') ||
                  locale.startsWith('ko_')) &&
              voice['name'] is String &&
              voice['network_required'].toString() == '0' &&
              !features.contains('notInstalled');
        })
        .map(
          (voice) => GuideVoice(
            voice['name'] as String,
            voice['locale'] as String,
            int.tryParse(voice['quality'].toString()) ?? 0,
            int.tryParse(voice['latency'].toString()) ?? 999,
          ),
        )
        .toList();
    korean.sort((a, b) {
      final quality = b.quality.compareTo(a.quality);
      if (quality != 0) return quality;
      final latency = a.latency.compareTo(b.latency);
      return latency == 0 ? a.name.compareTo(b.name) : latency;
    });
    final names = <String>{};
    return korean.where((voice) => names.add(voice.name)).toList();
  }

  Future<bool> _prepareVoice(String? preferredName, double rate) async {
    final voices = await availableVoices();
    if (voices.isEmpty) return false;
    final korean =
        voices.where((voice) => voice.name == preferredName).firstOrNull ??
        voices.first;

    await _tts.setLanguage('ko-KR');
    final selected = await _tts.setVoice({
      'name': korean.name,
      'locale': korean.locale,
    });
    if (selected != 1) return false;
    await _tts.setSpeechRate(rate);
    await _tts.setPitch(1.0);
    await _tts.awaitSpeakCompletion(true);
    return true;
  }

  Future<void> stop() async {
    if (!_speaking) return;
    ++_request;
    final failure = _failure;
    _failure = null;
    if (failure != null && !failure.isCompleted) failure.complete(false);
    try {
      await _tts.stop();
    } catch (error) {
      debugPrint('음성 정지 오류: $error');
    } finally {
      _speaking = false;
    }
  }
}
