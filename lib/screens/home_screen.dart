import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/voice_guide.dart';
import '../services/voice_questions.dart';
import '../settings.dart';
import 'camera_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.settings,
    required this.guide,
    required this.questions,
    required this.announceOnLaunch,
  });

  final WalkSettings settings;
  final VoiceGuide guide;
  final VoiceQuestions questions;
  final bool announceOnLaunch;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  void initState() {
    super.initState();
    if (widget.announceOnLaunch && widget.settings.voiceEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.guide.speak('바운딩 워커입니다. 화면 가운데를 누르면 보행 감지를 시작합니다.');
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Row(
          children: [
            Icon(Icons.health_and_safety_outlined, color: colors.primary),
            const SizedBox(width: 10),
            const Flexible(
              child: Text(
                '바운딩 워커',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton(
              tooltip: '설정',
              onPressed: () {
                widget.guide.stop();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SettingsScreen(
                      settings: widget.settings,
                      guide: widget.guide,
                    ),
                  ),
                );
              },
              style: IconButton.styleFrom(
                side: const BorderSide(color: Colors.white24),
              ),
              icon: const Icon(Icons.settings_outlined),
            ),
          ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: Colors.white24),
        ),
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // 화면 너비로 버튼의 폭을 정하고, 가로 화면에서는 높이를 줄입니다.
            final width = (constraints.maxWidth * 0.9).clamp(0.0, 460.0);
            final maxHeight = width.clamp(150.0, 420.0);
            final height = (constraints.maxHeight * 0.58).clamp(
              150.0,
              maxHeight,
            );

            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: SizedBox(
                      width: width,
                      child: FilledButton(
                        onPressed: () {
                          widget.guide.stop();
                          if (widget.settings.vibrationEnabled) {
                            HapticFeedback.mediumImpact();
                          }
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => CameraScreen(
                                settings: widget.settings,
                                guide: widget.guide,
                                questions: widget.questions,
                              ),
                            ),
                          );
                        },
                        style: FilledButton.styleFrom(
                          minimumSize: Size(0, height),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 20,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(24),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.directions_walk_rounded,
                              size: (height * 0.28).clamp(40.0, 88.0),
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              '보행 시작',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
