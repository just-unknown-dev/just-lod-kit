import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

/// What the 3-D renderer drew last, over the game: triangles, draws and
/// shadow draws, instances, and models at each level of detail, culled,
/// fading, their parts and shadows dropped; what occlusion culling drew and
/// hid. Shown while [visible] is on; read four times a second. With
/// [showOcclusion], the occlusion culler's depth image beside it (brighter
/// for nearer blockers).
class LodStatsLayer extends GameLayer {
  const LodStatsLayer();

  /// Whether it is shown (one switch for every engine's).
  static final ValueNotifier<bool> visible = ValueNotifier(false);

  /// Whether the occlusion culler's depth image is shown with it.
  static final ValueNotifier<bool> showOcclusion = ValueNotifier(false);

  /// Registers it on [engine].
  static void install(Engine engine) => engine.layers.register(const LodStatsLayer());

  @override
  String get id => 'lod_stats';

  @override
  int get order => 50;

  @override
  GameLayerController createController(Engine engine) => _StatsView(engine);
}

class _StatsView extends GameLayerController {
  _StatsView(this.engine);

  final Engine engine;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: LodStatsLayer.visible,
    builder: (context, on, _) => on ? _StatsPanel(engine: engine) : const SizedBox.shrink(),
  );
}

class _StatsPanel extends StatefulWidget {
  const _StatsPanel({required this.engine});

  final Engine engine;

  @override
  State<_StatsPanel> createState() => _StatsPanelState();
}

class _StatsPanelState extends State<_StatsPanel> {
  Timer? _tick;
  String _text = '';
  ui.Image? _depth;
  Uint8List _grey = Uint8List(0);
  bool _decoding = false;

  @override
  void initState() {
    super.initState();
    _read();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => _read());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _depth?.dispose();
    super.dispose();
  }

  /// The culler's depth image as a picture (grey), when asked for.
  void _readDepth(OcclusionCuller? culler) {
    if (!LodStatsLayer.showOcclusion.value || culler == null || _decoding) {
      if (!LodStatsLayer.showOcclusion.value && _depth != null) {
        setState(() {
          _depth?.dispose();
          _depth = null;
        });
      }
      return;
    }
    final w = culler.width, h = culler.height;
    if (_grey.length != w * h) _grey = Uint8List(w * h);
    culler.readDepth(_grey);
    final rgba = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      final v = _grey[i];
      rgba
        ..[i * 4] = v
        ..[i * 4 + 1] = v
        ..[i * 4 + 2] = v
        ..[i * 4 + 3] = 255;
    }
    _decoding = true;
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, (image) {
      _decoding = false;
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() {
        _depth?.dispose();
        _depth = image;
      });
    });
  }

  void _read() {
    final graphics = widget.engine.graphics3D;
    if (graphics == null || !graphics.isStarted) return;
    final s = graphics.renderer.stats;
    final lod = graphics.renderer.lod;
    String k(int n) => n >= 10000 ? '${(n / 1000).toStringAsFixed(0)}k' : '$n';
    final levels = [
      for (var i = 0; i < s.lodLevels.length; i++)
        if (s.lodLevels[i] > 0) 'L$i ${s.lodLevels[i]}',
    ];
    final text = [
      '${k(s.triangles)} triangles · ${s.drawCalls} draws (${s.shadowDrawCalls} shadow)',
      '${s.instances} instances (${s.skinnedInstances} skinned) · ${s.shadowCasters} casters',
      'models: ${levels.isEmpty ? 'none' : levels.join(' · ')}',
      '${s.lodCulled} culled · ${s.lodFading} fading · ${s.lodPartsDropped} parts and '
          '${s.lodShadowsDropped} shadows dropped',
      if (s.impostors > 0 || s.lodBatchesSplit > 0)
        'scattered: ${s.impostors} impostors · ${s.lodBatchesSplit} batches a piece at a time',
      if (graphics.renderer.occlusion != null)
        graphics.renderer.occlusionSettings.enabled
            ? 'occlusion: ${s.occluders} blockers (${k(s.occluderTriangles)} triangles) hid '
                  '${s.occluded} · ${(s.occlusionMicros / 1000).toStringAsFixed(2)} ms'
            : 'occlusion: off',
      'bias ${lod.bias}${lod.forceLevel >= 0 ? ' · level ${lod.forceLevel} forced' : ''}'
          '${lod.debugView ? ' · coloured' : ''}',
    ].join('\n');
    if (text != _text && mounted) setState(() => _text = text);
    _readDepth(graphics.renderer.occlusion);
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topRight,
    child: Padding(
      padding: const EdgeInsets.only(top: 56, right: 12),
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xCC07070F),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0x33F2F2F2)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: DefaultTextStyle(
              style: const TextStyle(
                color: Color(0xFFF2F2F2),
                fontSize: 11,
                height: 1.45,
                decoration: TextDecoration.none,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_text),
                  if (_depth case final image?)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: RawImage(
                        image: image,
                        width: image.width * 1.5,
                        height: image.height * 1.5,
                        filterQuality: FilterQuality.none,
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
}
