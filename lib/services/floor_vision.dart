import 'package:flutter/services.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';

import 'floor_frame.dart';
import 'walk_vision.dart';

enum FloorKind { stairs, step, object }

class FloorCue {
  const FloorCue(this.kind, this.bounds);

  final FloorKind kind;
  final Rect bounds;

  bool matches(FloorCue other) =>
      kind == other.kind &&
      (bounds.center - other.bounds.center).distance < 0.13;
}

class FloorNotice {
  const FloorNotice(this.cue, {required this.visible});

  final FloorCue cue;
  final bool visible;

  String get banner {
    if (!visible) return '주의 · 발밑 다시 확인';
    return switch (cue.kind) {
      FloorKind.stairs => '주의 · 계단 의심',
      FloorKind.step => '주의 · 턱 또는 바닥 경계 의심',
      FloorKind.object => '주의 · 발밑 물체',
    };
  }

  String get guidance {
    if (!visible) return '직전에 발밑 위험이 보였습니다. 잠시 멈추고 발밑을 다시 확인하세요.';
    final cueText = switch (cue.kind) {
      FloorKind.stairs => '정면 바닥에 계단으로 보이는 부분이 있습니다.',
      FloorKind.step => '정면 바닥에 턱이나 높이 변화가 의심됩니다.',
      FloorKind.object => '정면 발밑에 걸릴 수 있는 물체가 감지됐습니다.',
    };
    return '$cueText 잠시 멈추고 발밑을 확인하세요.';
  }
}

class FloorVision {
  final _edges = _FloorTrack(
    requiredFrames: 3,
    frameGap: const Duration(milliseconds: 850),
  );
  final _objects = _FloorTrack(
    requiredFrames: 2,
    frameGap: const Duration(milliseconds: 850),
  );
  final _croppedObjects = _FloorTrack(
    requiredFrames: 2,
    frameGap: const Duration(seconds: 2),
  );
  ObjectDetector? _cropDetector;
  DeviceOrientation? _orientation;

  void observeEdges(VisionFrame frame, Duration now) {
    if (_orientation != frame.orientation) loseView();
    _orientation = frame.orientation;
    final floor = frame.isDark ? null : FloorFrame.fromVision(frame);
    if (floor == null) {
      loseView();
      return;
    }

    _edges.update(findFloorEdge(floor), now);
  }

  void observeObjects(VisionFrame frame, WalkScene scene, Duration now) {
    _objects.update(
      frame.isDark
          ? null
          : _floorObject(scene.objects.map((object) => object.bounds)),
      now,
    );
  }

  Future<FloorCue?> scanLowerImage(VisionFrame frame) async {
    if (frame.isDark) return null;
    final crop = FloorFrame.fromVision(frame)?.cropFloor();
    if (crop == null) return null;
    // 전체 영상에서 작게 지나가는 물체를 하단 영상에서도 한 번 더 탐색합니다.
    final detector = _cropDetector ??= ObjectDetector(
      options: ObjectDetectorOptions(
        mode: DetectionMode.single,
        classifyObjects: false,
        multipleObjects: true,
      ),
    );
    final objects = await detector.processImage(crop.image);
    return _floorObject(
      objects
          .map((object) => crop.restoreBox(object.boundingBox))
          .whereType<Rect>(),
    );
  }

  void observeCrop(FloorCue? cue, Duration frameTime) {
    _croppedObjects.update(cue, frameTime);
  }

  FloorNotice? current(Duration now) {
    final notices = [
      _edges.notice(now),
      _objects.notice(now),
      _croppedObjects.notice(now),
    ].whereType<FloorNotice>();
    return notices.where((notice) => notice.visible).firstOrNull ??
        notices.firstOrNull;
  }

  void loseView() {
    _edges.update(null, Duration.zero);
    _objects.update(null, Duration.zero);
    _croppedObjects.update(null, Duration.zero);
  }

  void reset() {
    _orientation = null;
    _edges.reset();
    _objects.reset();
    _croppedObjects.reset();
  }

  Future<void> close() async {
    await _cropDetector?.close();
  }
}

FloorCue? _floorObject(Iterable<Rect> boxes) {
  Rect? closest;
  for (final box in boxes) {
    final area = box.width * box.height;
    if (box.center.dx < 0.26 ||
        box.center.dx > 0.74 ||
        box.bottom < 0.70 ||
        box.bottom > 0.97 ||
        box.height > 0.31 ||
        box.width > 0.46 ||
        area < 0.004 ||
        area > 0.12) {
      continue;
    }
    if (closest == null || box.bottom > closest.bottom) closest = box;
  }
  return closest == null ? null : FloorCue(FloorKind.object, closest);
}

class _FloorTrack {
  _FloorTrack({required this.requiredFrames, required this.frameGap});

  final int requiredFrames;
  final Duration frameGap;
  FloorCue? _candidate;
  FloorCue? _confirmed;
  Duration _previousFrame = Duration.zero;
  Duration _lastSeen = Duration.zero;
  bool _visible = false;
  int _hits = 0;

  void update(FloorCue? cue, Duration now) {
    if (cue == null) {
      _candidate = null;
      _hits = 0;
      _visible = false;
      return;
    }

    final previous = _candidate;
    final consecutive =
        previous != null &&
        previous.matches(cue) &&
        now > _previousFrame &&
        now - _previousFrame <= frameGap;
    _hits = consecutive ? _hits + 1 : 1;
    _previousFrame = now;
    _candidate = cue;
    _visible = _hits >= requiredFrames;
    if (_visible) {
      _confirmed = cue;
      _lastSeen = now;
    }
  }

  FloorNotice? notice(Duration now) {
    final cue = _confirmed;
    final age = now - _lastSeen;
    if (cue == null || age > const Duration(milliseconds: 2400)) return null;
    return FloorNotice(cue, visible: _visible && age <= frameGap);
  }

  void reset() {
    _confirmed = null;
    update(null, Duration.zero);
  }
}

const _columns = 36;
const _rows = 44;

/// Repeated transverse edges can indicate steps. This is an image cue, not depth.
FloorCue? findFloorEdge(FloorFrame frame) {
  FloorCue? step;
  for (final slope in [0.0, -0.08, 0.08]) {
    final lines = _horizontalEdges(frame, slope);
    for (var index = 0; index < lines.length - 1; index++) {
      final first = lines[index];
      final second = lines[index + 1];
      final gap = second.row - first.row;
      if (gap < 4 || gap > 14 || first.sign == second.sign) continue;
      if (index + 2 < lines.length) {
        final third = lines[index + 2];
        final nextGap = third.row - second.row;
        if (third.row >= 16 &&
            nextGap >= 4 &&
            nextGap <= 16 &&
            second.sign != third.sign) {
          return FloorCue(
            FloorKind.stairs,
            _edgeBand(first.row, third.row, slope),
          );
        }
      }
      if (second.row >= 16 &&
          gap <= 10 &&
          first.support >= 28 &&
          second.support >= 28) {
        step ??= FloorCue(
          FloorKind.step,
          _edgeBand(first.row, second.row, slope),
        );
      }
    }
  }
  return step;
}

Rect _edgeBand(int top, int bottom, double slope) {
  final spread = slope.abs() * floorRegion.width / 2;
  return Rect.fromLTRB(
    floorRegion.left,
    floorRegion.top + (top - 1) * floorRegion.height / _rows - spread,
    floorRegion.right,
    floorRegion.top + (bottom + 2) * floorRegion.height / _rows + spread,
  );
}

typedef _FloorLine = ({int row, int sign, int support});

List<_FloorLine> _horizontalEdges(FloorFrame frame, double slope) {
  final grid = Uint8List(_columns * _rows);
  var luminance = 0;
  for (var row = 0; row < _rows; row++) {
    final y = floorRegion.top + (row + 0.5) * floorRegion.height / _rows;
    for (var column = 0; column < _columns; column++) {
      final x =
          floorRegion.left + (column + 0.5) * floorRegion.width / _columns;
      final value = frame.brightness(Offset(x, y + slope * (x - 0.5)));
      grid[row * _columns + column] = value;
      luminance += value;
    }
  }
  if (luminance < 46 * grid.length) return [];

  final lines = <_FloorLine>[];
  for (var row = 1; row < _rows - 1; row++) {
    var lightLeft = 0;
    var lightRight = 0;
    var darkLeft = 0;
    var darkRight = 0;
    for (var column = 0; column < _columns; column++) {
      final change =
          grid[(row + 1) * _columns + column] -
          grid[(row - 1) * _columns + column];
      if (column < _columns ~/ 2) {
        if (change >= 24) lightLeft++;
        if (change <= -24) darkLeft++;
      } else {
        if (change >= 24) lightRight++;
        if (change <= -24) darkRight++;
      }
    }
    final sign = lightLeft + lightRight >= darkLeft + darkRight ? 1 : -1;
    final left = sign == 1 ? lightLeft : darkLeft;
    final right = sign == 1 ? lightRight : darkRight;
    if (left < 9 || right < 9 || left + right < 24) continue;
    final edge = (row: row, sign: sign, support: left + right);
    if (lines.isNotEmpty && row - lines.last.row <= 3) {
      if (edge.support > lines.last.support) lines[lines.length - 1] = edge;
    } else {
      lines.add(edge);
    }
  }
  return lines;
}
