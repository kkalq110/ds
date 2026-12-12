import 'package:flutter/material.dart';

import '../services/voice_guide.dart';
import '../services/warning_vibration.dart';
import '../settings.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.settings,
    required this.guide,
  });

  final WalkSettings settings;
  final VoiceGuide guide;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _voices = widget.guide.availableVoices();
  bool _previewing = false;

  Future<void> _previewVoice() async {
    setState(() => _previewing = true);
    await widget.guide.stop();
    if (!mounted) return;
    final spoken = await widget.guide.speak(
      '정면에 가까운 장애물이 있습니다. 잠시 멈추고 주변을 확인하세요.',
    );
    if (!mounted) return;
    setState(() => _previewing = false);
    if (!spoken) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('기기의 텍스트 음성 변환 설정에서 한국어 음성을 확인해 주세요.')),
      );
    }
  }

  Future<void> _playVibration() async {
    final sent = await WarningVibration.play();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(sent ? '경고 진동을 보냈습니다.' : '기기의 진동 기능을 사용할 수 없습니다.'),
      ),
    );
  }

  @override
  void dispose() {
    if (_previewing) widget.guide.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('설정')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('감지 거리', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final distance in DetectionDistance.values)
                    ChoiceChip(
                      label: Text(distance.label),
                      selected: settings.distance == distance,
                      onSelected: (selected) {
                        if (selected) settings.setDistance(distance);
                      },
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              const Text('영상 속 물체의 면적과 높이로 근접 경고 민감도를 조절합니다.'),
              const SizedBox(height: 24),
              SwitchListTile(
                title: const Text('자동 음성 안내'),
                value: settings.voiceEnabled,
                onChanged: settings.setVoiceEnabled,
              ),
              SwitchListTile(
                title: const Text('진동'),
                value: settings.vibrationEnabled,
                onChanged: settings.setVibrationEnabled,
              ),
              OutlinedButton.icon(
                onPressed: _playVibration,
                icon: const Icon(Icons.vibration),
                label: const Text('진동 테스트'),
              ),
              const SizedBox(height: 24),
              Text('한국어 목소리', style: Theme.of(context).textTheme.titleLarge),
              FutureBuilder<List<GuideVoice>>(
                future: _voices,
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const Text('목소리 목록을 확인하는 중입니다.');
                  }
                  final voices = snapshot.data!;
                  if (voices.isEmpty) {
                    return const Text(
                      '기기의 텍스트 음성 변환 설정에서 한국어 오프라인 음성을 설치해 주세요.',
                    );
                  }
                  final selected =
                      voices.any((voice) => voice.name == settings.voiceName)
                      ? settings.voiceName
                      : '';
                  return DropdownButton<String>(
                    value: selected,
                    isExpanded: true,
                    onChanged: _previewing
                        ? null
                        : (name) => settings.setVoice(name == '' ? null : name),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('자동 선택')),
                      for (final (index, voice) in voices.indexed)
                        DropdownMenuItem(
                          value: voice.name,
                          child: Text('한국어 목소리 ${index + 1}'),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final speed in GuideSpeed.values)
                    ChoiceChip(
                      label: Text(speed.label),
                      selected: settings.voiceSpeed == speed,
                      onSelected: _previewing
                          ? null
                          : (selected) {
                              if (selected) settings.setVoiceSpeed(speed);
                            },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _previewing ? null : _previewVoice,
                icon: const Icon(Icons.volume_up_outlined),
                label: Text(_previewing ? '재생 중' : '목소리 들어보기'),
              ),
              const SizedBox(height: 24),
              Text(
                '미터 단위 거리 안내',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const Text(
                '평평한 바닥에서 물체의 바닥 쪽이 보일 때 거리를 추정합니다. 평소 들고 있는 후면 카메라의 높이를 맞춰 주세요.',
              ),
              DropdownButton<int>(
                value: settings.cameraHeightCm ?? 0,
                isExpanded: true,
                onChanged: (height) =>
                    settings.setCameraHeight(height == 0 ? null : height),
                items: [
                  const DropdownMenuItem(value: 0, child: Text('거리 추정 끄기')),
                  for (final height in WalkSettings.cameraHeightsCm)
                    DropdownMenuItem(
                      value: height,
                      child: Text('카메라 높이 $height cm'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
