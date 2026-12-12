import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/home_screen.dart';
import 'services/voice_guide.dart';
import 'services/voice_questions.dart';
import 'settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = WalkSettings(await SharedPreferences.getInstance())..load();
  runApp(BoundingWalkerApp(settings: settings, announceOnLaunch: true));
}

class BoundingWalkerApp extends StatefulWidget {
  const BoundingWalkerApp({
    super.key,
    required this.settings,
    this.announceOnLaunch = false,
  });

  final WalkSettings settings;
  final bool announceOnLaunch;

  @override
  State<BoundingWalkerApp> createState() => _BoundingWalkerAppState();
}

class _BoundingWalkerAppState extends State<BoundingWalkerApp> {
  late final _guide = VoiceGuide(settings: widget.settings);
  final _questions = VoiceQuestions();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '바운딩 워커',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFFD500),
          onPrimary: Colors.black,
          surface: Colors.black,
        ),
        scaffoldBackgroundColor: Colors.black,
        appBarTheme: const AppBarThemeData(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          centerTitle: false,
          scrolledUnderElevation: 0,
        ),
      ),
      home: HomeScreen(
        settings: widget.settings,
        guide: _guide,
        questions: _questions,
        announceOnLaunch: widget.announceOnLaunch,
      ),
    );
  }
}
