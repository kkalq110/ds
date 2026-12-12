import 'walk_vision.dart';

enum ObstaclePhase { visible, held, rechecking }

class ObstacleNotice {
  const ObstacleNotice(this.zone, this.phase, {required this.veryNear});

  final WalkZone zone;
  final ObstaclePhase phase;
  final bool veryNear;

  String get banner {
    return switch (phase) {
      ObstaclePhase.visible =>
        '위험! ${zone.label} 장애물 · ${veryNear ? '매우 가까움' : '가까움'}',
      ObstaclePhase.held => '${zone.label} 장애물 · 위치 다시 확인',
      ObstaclePhase.rechecking => '주의 · 가까운 장애물 위치 확인 필요',
    };
  }

  String get uncertainGuidance =>
      '직전에 ${zone.label}에서 가까운 장애물이 감지됐습니다. '
      '카메라에서 위치를 놓쳤습니다. 잠시 멈추고 주변을 확인하세요.';
}

class ObstacleTracker {
  WalkObject? _lastNear;
  WalkZone? _lastZone;
  Duration _lastSeen = Duration.zero;
  int _recedingFrames = 0;

  ObstacleNotice? update(WalkScene? scene, Duration now) {
    final near = scene?.closestObstacle;
    if (near != null) {
      _lastNear = near.object;
      _lastZone = near.zone;
      _lastSeen = now;
      _recedingFrames = 0;
      return ObstacleNotice(
        near.zone,
        ObstaclePhase.visible,
        veryNear: near.object.isVeryNear,
      );
    }

    final last = _lastNear;
    final zone = _lastZone;
    if (last == null || zone == null) return null;

    final id = last.trackingId;
    final sameObject = id == null
        ? null
        : scene?.objects.where((object) => object.trackingId == id).firstOrNull;
    // 화면 가장자리에 잘렸거나 통째로 사라진 물체는 멀어진 것으로 보지 않습니다.
    final receding =
        sameObject != null &&
        !sameObject.touchesEdge &&
        sameObject.area < last.area * 0.72 &&
        sameObject.bounds.height < last.bounds.height * 0.86;
    _recedingFrames = receding ? _recedingFrames + 1 : 0;
    if (_recedingFrames >= 4) {
      _lastNear = null;
      _lastZone = null;
      return null;
    }

    final phase = now - _lastSeen < const Duration(milliseconds: 2500)
        ? ObstaclePhase.held
        : ObstaclePhase.rechecking;
    return ObstacleNotice(zone, phase, veryNear: last.isVeryNear);
  }
}
