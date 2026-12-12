import 'package:flutter/services.dart';

class WarningVibration {
  static const _device = MethodChannel('bounding_worker/audio');

  static Future<bool> play() async {
    try {
      return await _device.invokeMethod<bool>('warningVibration') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
