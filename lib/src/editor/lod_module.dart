import 'package:flutter/material.dart';
import 'package:just_editor_core/just_editor_core.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

import '../hlod_build.dart';
import '../lod_kit.dart';
import '../lod_stats_layer.dart';

/// Levels of detail in the editor:
///
/// - installs meshoptimizer for cooking ([LodKit.install]), so a model's
///   workspace builds the levels its settings name (Generate LODs);
/// - on the Level Designer's status bar, the scene's LOD view: every model
///   at the level its size picks or at one level forced, coloured by level
///   (green, yellow, orange, red, purple: finest first), and the renderer's
///   numbers over the game ([LodStatsLayer]); Build HLOD;
/// - on an HLOD entity's card: Build HLOD, and what its clusters stand for
///   (how many in use, how many out of date).
///
/// Design-time only: import `package:just_lod_kit/editor.dart` from the
/// game's debug entry point.
class LodModule extends EditorModule {
  LodModule() {
    LodKit.install();
  }

  @override
  String get id => 'just_lod_kit';

  @override
  String get name => 'Levels of Detail';

  @override
  IconData? get icon => Icons.filter_tilt_shift;

  @override
  List<StatusBarControl> get statusControls => [
    StatusBarControl(id: 'lod.view', order: 140, build: (context, session) => _LodView(scope: session.scope)),
  ];

  @override
  List<ComponentEditorExtras> get componentExtras => [
    ComponentEditorExtras(
      type: 'Hlod3DComponent',
      summary: (c) => HlodBuilder.summaryOf(c as Hlod3DComponent),
      actions: [
        InspectorAction(
          id: 'lod.buildHlod',
          label: 'Build HLOD',
          icon: Icons.grid_view_rounded,
          run: (context, c) async {
            final scope = EditorScopeProvider.maybeOf(context);
            if (scope != null) await HlodBuilder.build(scope);
          },
        ),
      ],
    ),
  ];
}

/// Builds the open scene's HLOD from the editor (the menu and the HLOD
/// card share it): the proxies written beside the project's other assets
/// (`assets/hlod/<scene>.hlod.jmodel`), the clusters into the scene's
/// `Hlod3DComponent` (an "HLOD" entity made for it when there is none), the
/// scene marked unsaved.
abstract final class HlodBuilder {
  /// Whether a build is under way, and what the last one said.
  static final ValueNotifier<bool> building = ValueNotifier(false);
  static final ValueNotifier<String?> lastResult = ValueNotifier(null);

  /// A few words for the HLOD card's header.
  static String summaryOf(Hlod3DComponent c) {
    if (building.value) return 'building…';
    if (c.clusters.isEmpty) return 'not built';
    final stale = c.clustersStale > 0 ? ' · ${c.clustersStale} out of date' : '';
    return '${c.clustersInUse} of ${c.clusters.length} in use$stale';
  }

  /// Builds it; what came of it (also in [lastResult]).
  static Future<String> build(EditorScope scope) async {
    if (building.value) return 'already building';
    final graphics = scope.engine?.graphics3D;
    if (graphics == null || !graphics.isStarted) return lastResult.value = 'No 3-D renderer in this scene.';
    building.value = true;
    try {
      final scene = scope.sceneState.activeScene.value?.name ?? 'scene';
      final name = scene.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
      final bake = await HlodBuild.build(
        graphics,
        scope.world,
        projectRoot: scope.projectRoot,
        path: 'assets/hlod/$name.hlod.jmodel',
      );
      scope.sceneState.markDirty();
      return lastResult.value = 'HLOD built: $bake';
    } on Object catch (error) {
      return lastResult.value = 'HLOD build failed: $error';
    } finally {
      building.value = false;
    }
  }
}

/// The status bar's LOD menu: the level every model is drawn at, colours by
/// level, the stats over the game.
class _LodView extends StatefulWidget {
  const _LodView({required this.scope});

  final EditorScope scope;

  @override
  State<_LodView> createState() => _LodViewState();
}

class _LodViewState extends State<_LodView> {
  LodSettings3D? get _lod {
    final graphics = widget.scope.engine?.graphics3D;
    return graphics != null && graphics.isStarted ? graphics.renderer.lod : null;
  }

  /// The renderer's occlusion settings, when a culler is installed.
  OcclusionSettings3D? get _occlusion {
    final graphics = widget.scope.engine?.graphics3D;
    if (graphics == null || !graphics.isStarted || graphics.renderer.occlusion == null) return null;
    return graphics.renderer.occlusionSettings;
  }

  void _registerStats() {
    final engine = widget.scope.engine;
    if (engine != null && engine.layers.byId('lod_stats') == null) LodStatsLayer.install(engine);
  }

  @override
  Widget build(BuildContext context) {
    final lod = _lod;
    if (lod == null) return const SizedBox.shrink();
    final label = [
      lod.forceLevel < 0 ? 'LOD auto' : 'LOD ${lod.forceLevel}',
      if (lod.debugView) 'coloured',
    ].join(' · ');
    final text = TextStyle(color: EditorTheme.textSecondary, fontSize: 11);
    return PopupMenuButton<String>(
      tooltip: 'Levels of detail: the level models are drawn at, colours, stats',
      color: EditorTheme.menuBg,
      onSelected: (v) => setState(() {
        switch (v) {
          case 'auto':
            lod.forceLevel = -1;
          case 'colour':
            lod.debugView = !lod.debugView;
          case 'stats':
            _registerStats();
            LodStatsLayer.visible.value = !LodStatsLayer.visible.value;
          case 'occlusion':
            final o = _occlusion;
            if (o != null) o.enabled = !o.enabled;
          case 'hidden':
            final o = _occlusion;
            if (o != null) o.showHidden = !o.showHidden;
          case 'hlod':
            final messenger = ScaffoldMessenger.maybeOf(context);
            HlodBuilder.build(widget.scope).then((text) {
              messenger?.showSnackBar(SnackBar(content: Text(text)));
            });
          case 'depth':
            _registerStats();
            LodStatsLayer.showOcclusion.value = !LodStatsLayer.showOcclusion.value;
            if (LodStatsLayer.showOcclusion.value) LodStatsLayer.visible.value = true;
          default:
            lod.forceLevel = int.parse(v);
        }
      }),
      itemBuilder: (context) => [
        CheckedPopupMenuItem(value: 'auto', checked: lod.forceLevel < 0, child: Text('By size', style: text)),
        for (var i = 0; i < 5; i++)
          CheckedPopupMenuItem(value: '$i', checked: lod.forceLevel == i, child: Text('Level $i', style: text)),
        const PopupMenuDivider(),
        CheckedPopupMenuItem(value: 'colour', checked: lod.debugView, child: Text('Colour by level', style: text)),
        CheckedPopupMenuItem(
          value: 'stats',
          checked: LodStatsLayer.visible.value,
          child: Text('Stats over the game', style: text),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'hlod', child: Text('Build HLOD for this scene', style: text)),
        if (_occlusion case final o?) ...[
          const PopupMenuDivider(),
          CheckedPopupMenuItem(value: 'occlusion', checked: o.enabled, child: Text('Occlusion culling', style: text)),
          CheckedPopupMenuItem(
            value: 'hidden',
            checked: o.showHidden,
            child: Text('Show what it hides (red)', style: text),
          ),
          CheckedPopupMenuItem(
            value: 'depth',
            checked: LodStatsLayer.showOcclusion.value,
            child: Text('Show its depth image', style: text),
          ),
        ],
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.filter_tilt_shift, size: 13, color: EditorTheme.textMuted),
            const SizedBox(width: 4),
            Text(label, style: text),
          ],
        ),
      ),
    );
  }
}
