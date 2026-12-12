import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum DetectionDistance {
  near('가까움', 0.40, 0.86, 1.0),
  normal('보통', 0.375, 0.80, 1.5),
  far('멀리', 0.35, 0.74, 2.0);

  const DetectionDistance(
    this.label,
    this.areaThreshold,
    this.heightThreshold,
    this.alertMeters,
  );
  final String label;
  final double areaThreshold;
  final double heightThreshold;
  final double alertMeters;
}

enum GuideSpeed {
  slow('느리게', 0.45),
  normal('보통 속도', 0.53),
  fast('빠르게', 0.62);

  const GuideSpeed(this.label, this.rate);
  final String label;
  final double rate;
}

class WalkSettings extends ChangeNotifier {
  WalkSettings(this._preferences);

  final SharedPreferences _preferences;
  static const cameraHeightsCm = [
    70,
    80,
    90,
    100,
    110,
    120,
    130,
    140,
    150,
    160,
    170,
    180,
  ];
  DetectionDistance _distance = DetectionDistance.normal;
  bool _voiceEnabled = true;
  bool _vibrationEnabled = true;
  String? _voiceName;
  GuideSpeed _voiceSpeed = GuideSpeed.normal;
  int? _cameraHeightCm;

  DetectionDistance get distance => _distance;
  bool get voiceEnabled => _voiceEnabled;
  bool get vibrationEnabled => _vibrationEnabled;
  String? get voiceName => _voiceName;
  GuideSpeed get voiceSpeed => _voiceSpeed;
  int? get cameraHeightCm => _cameraHeightCm;

  void load() {
    final name = _preferences.getString('detectionDistance');
    _distance =
        DetectionDistance.values
            .where((distance) => distance.name == name)
            .firstOrNull ??
        DetectionDistance.normal;
    _voiceEnabled = _preferences.getBool('voiceEnabled') ?? true;
    _vibrationEnabled = _preferences.getBool('vibrationEnabled') ?? true;
    _voiceName = _preferences.getString('guideVoiceName');
    final speed = _preferences.getString('guideVoiceSpeed');
    _voiceSpeed =
        GuideSpeed.values.where((value) => value.name == speed).firstOrNull ??
        GuideSpeed.normal;
    final height = _preferences.getInt('cameraHeightCm');
    _cameraHeightCm = cameraHeightsCm.contains(height) ? height : null;
  }

  Future<void> setDistance(DetectionDistance value) async {
    _distance = value;
    notifyListeners();
    await _save(() => _preferences.setString('detectionDistance', value.name));
  }

  Future<void> setVoiceEnabled(bool value) async {
    _voiceEnabled = value;
    notifyListeners();
    await _save(() => _preferences.setBool('voiceEnabled', value));
  }

  Future<void> setVibrationEnabled(bool value) async {
    _vibrationEnabled = value;
    notifyListeners();
    await _save(() => _preferences.setBool('vibrationEnabled', value));
  }

  Future<void> setVoice(String? value) async {
    _voiceName = value;
    notifyListeners();
    await _save(
      () => value == null
          ? _preferences.remove('guideVoiceName')
          : _preferences.setString('guideVoiceName', value),
    );
  }

  Future<void> setVoiceSpeed(GuideSpeed value) async {
    _voiceSpeed = value;
    notifyListeners();
    await _save(() => _preferences.setString('guideVoiceSpeed', value.name));
  }

  Future<void> setCameraHeight(int? value) async {
    _cameraHeightCm = value;
    notifyListeners();
    await _save(
      () => value == null
          ? _preferences.remove('cameraHeightCm')
          : _preferences.setInt('cameraHeightCm', value),
    );
  }

  Future<void> _save(Future<bool> Function() write) async {
    try {
      await write();
    } catch (error) {
      debugPrint('설정 저장 오류: $error');
    }
  }
}
