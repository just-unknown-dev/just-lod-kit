// HLOD in a streamed level, on the null GPU: a level of shapes over 3 × 3
// HLOD cells, its HLOD baked and then the level built for streaming; a
// fresh game loads the always-loaded part (the HLOD with it) and streams.
// Seen from far off, no cell is loaded and the region's proxy stands for
// all of it (clusters in use, not out of date); near, the cells load and
// their shapes are drawn, the clusters still in use.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_editor_core/just_editor_core.dart' show SceneCodec;
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_graphics_engine/just_graphics_engine.dart' show NullGpuDevice, rendererNullShaders;
import 'package:just_lod_kit/just_lod_kit.dart';
import 'package:just_streaming_kit/editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('far off, the proxies stand for cells not loaded; near, the cells load', () async {
    final root = Directory.systemTemp.createTempSync('hlod_streaming');
    addTearDown(() => root.deleteSync(recursive: true));

    Future<(Engine, Graphics3D)> start() async {
      final g = Graphics3D(device: NullGpuDevice(shaders: rendererNullShaders));
      final e = Engine(config: EngineConfig(services: [g]));
      await e.initialize();
      g.sceneRenderer.models.readOverride = (path) async {
        final f = File('${root.path}/$path');
        return f.existsSync() ? f.readAsBytesSync() : null;
      };
      g.renderer.lod.crossFade = false;
      return (e, g);
    }

    FrameView viewFrom(Vector3 eye) {
      final camera = Render3DView()..lookAt(eye, Vector3(48, 0, 48));
      final view = FrameView()
        ..viewportSize = const Size(640, 360)
        ..isPlanar = false;
      view.view.setFrom(camera.view);
      view.projection.setPerspectiveYDown(math.pi / 3, 16 / 9, 0.1, 10000);
      view.viewProjection.setProduct(view.projection, view.view);
      view.cameraPosition.setFrom(eye);
      return view;
    }

    Future<void> draw(Graphics3D g, FrameView view) async {
      g.sceneRenderer.update(view);
      final recorder = ui.PictureRecorder();
      g.sceneRenderer.render(ui.Canvas(recorder), view);
      recorder.endRecording();
      await g.sceneRenderer.lastFrame;
    }

    // The level, its HLOD, its streaming.
    final (editor, graphics) = await start();
    final r = math.Random(3);
    for (var i = 0; i < 90; i++) {
      editor.world.createEntityWithComponents([
        TransformComponent(position: Vector3(r.nextDouble() * 96, 0, r.nextDouble() * 96)),
        if (i.isEven)
          Sphere3DComponent(radius: 1 + r.nextDouble(), color: const Color(0xFF8D6E63))
        else
          Cube3DComponent(width: 1, height: 4, depth: 1, color: const Color(0xFF90A4AE)),
      ], name: 'Piece $i');
    }
    await draw(graphics, viewFrom(Vector3(48, -10, -20)));
    final bake = await HlodBuild.build(
      graphics,
      editor.world,
      projectRoot: root.path,
      path: 'assets/hlod/level.hlod.jmodel',
      baker: HlodBaker(minCellTriangles: 0),
    );
    await draw(graphics, viewFrom(Vector3(48, -10, -20)));
    final cut = await StreamingBuilder.build(
      world: editor.world,
      codec: SceneCodec(editor.world.context.definitions),
      scene: 'level',
      projectRoot: root.path,
      spatial: graphics.sceneRenderer.spatial,
    );
    // ignore: avoid_print
    print('HLOD $bake\nSTREAMING $cut');
    expect(cut.alwaysLoaded, 2, reason: 'the HLOD entity and the streaming one');
    editor.dispose();

    // A fresh game.
    final (game, g) = await start();
    final eye = Vector3(48, -10, -3000);
    game.world.addSystem(WorldStreamingSystem(read: (path) => File('${root.path}/$path').readAsString(), camera: () => eye));
    SceneLoader.loadString(game.world, File('${root.path}/${StreamingBuild.worldPathFor('level')}').readAsStringSync());
    final hlod = game.world.query([Hlod3DComponent]).single.getComponent<Hlod3DComponent>()!;
    await g.models.load(hlod.model);
    Future<void> frames(int n) async {
      for (var i = 0; i < n; i++) {
        game.world.update(1 / 60);
        await Future<void>.delayed(const Duration(milliseconds: 1));
        await draw(g, viewFrom(eye));
      }
    }

    await frames(5);
    final stats = g.renderer.stats;
    expect(game.world.findEntityByName('Piece 0'), isNull, reason: 'far off: nothing loaded');
    expect(hlod.clustersStale, 0, reason: 'cells not loaded count as baked');
    expect(hlod.clustersInUse, hlod.clusters.length);
    expect(stats.instances, 1, reason: 'the region\'s proxy');
    expect(stats.hlodProxies, 1);

    eye.setValues(48, -10, -20);
    await frames(40);
    expect(game.world.findEntityByName('Piece 0'), isNotNull, reason: 'near: loaded');
    expect(hlod.clustersStale, 0, reason: 'all loaded, as baked');
    expect(hlod.clustersInUse, hlod.clusters.length);
    expect(stats.instances, greaterThan(10), reason: 'the shapes themselves');
    game.dispose();
  });
}
