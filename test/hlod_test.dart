// HLOD, baked and played: a level of shapes over 3 × 3 cells baked into a
// proxy a cell and one for the region; saved and read back; each proxy drawn
// where its shapes are; far away the proxies stand for the shapes, near the
// shapes are drawn; a shape moved leaves its cell (and its region) out until
// the next bake; a cell of a few light pieces gets no proxy of its own; a
// texture moves onto the atlas; a plain colour, and a palette texture's
// colours, go into the vertices on a white swatch.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_graphics_engine/just_graphics_engine.dart' show NullGpuDevice, rendererNullShaders;
import 'package:just_lod_kit/just_lod_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Engine engine;
  late Graphics3D service;
  late Directory root;

  setUp(() async {
    service = Graphics3D(device: NullGpuDevice(shaders: rendererNullShaders));
    engine = Engine(config: EngineConfig(services: [service]));
    await engine.initialize();
    root = Directory.systemTemp.createTempSync('hlod_test');
    // the project's files: what the build writes, the game reads
    service.sceneRenderer.models.readOverride = (path) async {
      final f = File('${root.path}/$path');
      return f.existsSync() ? f.readAsBytesSync() : null;
    };
  });
  tearDown(() {
    engine.dispose();
    root.deleteSync(recursive: true);
  });

  /// Spheres and posts over 3 × 3 cells of 32 m, a few colours.
  List<Entity> level() {
    final r = math.Random(3);
    const colours = [Color(0xFF8D6E63), Color(0xFF90A4AE), Color(0xFF66BB6A)];
    return [
      for (var i = 0; i < 90; i++)
        engine.world.createEntityWithComponents([
          TransformComponent(position: Vector3(r.nextDouble() * 96, 0, r.nextDouble() * 96)),
          if (i.isEven)
            Sphere3DComponent(radius: 1 + r.nextDouble(), color: colours[i % 3])
          else
            Cube3DComponent(width: 1, height: 4, depth: 1, color: colours[i % 3]),
        ], name: 'Piece $i'),
    ];
  }

  FrameView viewFrom(double distance) {
    final camera = Render3DView()..lookAt(Vector3(48, -10, -distance), Vector3(48, 0, 48));
    final view = FrameView()
      ..viewportSize = const Size(640, 360)
      ..isPlanar = false;
    view.view.setFrom(camera.view);
    view.projection.setPerspectiveYDown(math.pi / 3, 16 / 9, 0.1, 10000);
    view.viewProjection.setProduct(view.projection, view.view);
    view.cameraPosition.setFrom(Vector3(48, -10, -distance));
    return view;
  }

  Future<void> draw(FrameView view) async {
    service.sceneRenderer.update(view);
    final recorder = ui.PictureRecorder();
    service.sceneRenderer.render(ui.Canvas(recorder), view);
    recorder.endRecording();
    await service.sceneRenderer.lastFrame;
  }

  test('baked, saved, read back: far, the proxies; near, the shapes; a shape moved, its cell left out', () async {
    final pieces = level();
    final renderer = service.sceneRenderer;
    service.renderer.lod.crossFade = false;
    await draw(viewFrom(20));
    final members = renderer.hlodMembers();
    expect(members, hasLength(90));
    final bake = await HlodBuild.build(
      service,
      engine.world,
      projectRoot: root.path,
      path: 'assets/hlod/test.hlod.jmodel',
      baker: HlodBaker(minCellTriangles: 0), // every cell its proxy
    );
    // ignore: avoid_print
    print('HLOD $bake');
    final cells = bake.clusters.where((c) => c.level == 1).toList();
    expect(cells, hasLength(9));
    expect(bake.clusters.where((c) => c.level == 2), hasLength(1), reason: '3 × 3 cells: one region of 4 × 4');
    expect(bake.proxyTriangles, lessThan(bake.membersTriangles * 0.5));
    for (final c in cells) {
      expect(c.screenSize, inExclusiveRange(0, 0.35 + 1e-9));
    }
    final hlod = engine.world.query([Hlod3DComponent]).single.getComponent<Hlod3DComponent>()!;
    expect(hlod.model, 'assets/hlod/test.hlod.jmodel');
    await renderer.models.load(hlod.model);

    await draw(viewFrom(20)); // near
    expect(hlod.clustersInUse, 10);
    // each proxy where its shapes are (the model's axes turned into the
    // engine's, as any model's)
    for (final c in renderer.scene.hlodClusters) {
      for (final p in c.proxy) {
        final a = p.bounds, b = c.bounds;
        final inside = a.min.x >= b.min.x - 0.01 && a.min.y >= b.min.y - 0.01 && a.min.z >= b.min.z - 0.01 &&
            a.max.x <= b.max.x + 0.01 && a.max.y <= b.max.y + 0.01 && a.max.z <= b.max.z + 0.01;
        expect(inside, isTrue, reason: 'level ${c.level}: proxy ${a.min}..${a.max} in ${b.min}..${b.max}');
      }
    }
    final stats = service.renderer.stats;
    final near = stats.instances;
    expect(stats.hlodHidden, lessThan(90));
    await draw(viewFrom(3000)); // far: the region's proxy alone
    expect(stats.instances, 1);
    expect(stats.hlodHidden, 90);
    expect(near, greaterThan(1));

    // a piece moved: its cell's hash is not the baked one
    pieces.first.getComponent<TransformComponent>()!.position.x += 5;
    await draw(viewFrom(3000));
    await draw(viewFrom(3000));
    expect(hlod.clustersStale, greaterThanOrEqualTo(2), reason: 'its cell and its region');
    expect(stats.instances, greaterThan(1), reason: 'its cell drawn as it is');
  });

  test('the world shifted: its clusters still in use, their proxies with it', () async {
    level();
    final renderer = service.sceneRenderer;
    service.renderer.lod.crossFade = false;
    await draw(viewFrom(20));
    await HlodBuild.build(
      service,
      engine.world,
      projectRoot: root.path,
      path: 'assets/hlod/test.hlod.jmodel',
      baker: HlodBaker(minCellTriangles: 0),
    );
    final hlod = engine.world.query([Hlod3DComponent]).single.getComponent<Hlod3DComponent>()!;
    await renderer.models.load(hlod.model);
    await draw(viewFrom(3000));
    expect(hlod.clustersInUse, 10);
    // 512 m back: the view moves with it
    engine.world.floatingOrigin.shift(Vector3(512, 0, 0));
    FrameView shifted(double distance) {
      final eye = Vector3(48 - 512, -10, -distance);
      final camera = Render3DView()..lookAt(eye, Vector3(48 - 512, 0, 48));
      final view = FrameView()
        ..viewportSize = const Size(640, 360)
        ..isPlanar = false;
      view.view.setFrom(camera.view);
      view.projection.setPerspectiveYDown(math.pi / 3, 16 / 9, 0.1, 10000);
      view.viewProjection.setProduct(view.projection, view.view);
      view.cameraPosition.setFrom(eye);
      return view;
    }

    await draw(shifted(3000));
    await draw(shifted(3000));
    expect(hlod.clustersStale, 0, reason: 'hashed and placed in true coordinates');
    expect(hlod.clustersInUse, 10);
    final stats = service.renderer.stats;
    expect(stats.instances, 1, reason: 'one proxy for the region');
    for (final c in renderer.scene.hlodClusters) {
      for (final p in c.proxy) {
        final a = p.bounds, b = c.bounds;
        expect(a.min.x >= b.min.x - 0.01 && a.max.x <= b.max.x + 0.01, isTrue, reason: 'proxy ${a.min}..${a.max} in ${b.min}..${b.max}');
        expect(b.max.x, lessThan(0), reason: 'moved back with the world');
      }
    }
  });

  test('a texture moves onto the atlas; plain and palette colours go into the vertices', () async {
    // a quad textured half red, half blue, and a plain green one
    PrimitiveData quad(double x) => PrimitiveData(
      vertices: Float32List.fromList([
        for (final (u, v) in const [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)])
          ...[x + u, -v, 0, 0, 0, -1, 1, 0, 0, 1, u, v, 1, 1, 1, 1],
      ]),
      indices: Uint32List.fromList([0, 1, 2, 2, 1, 3]),
      material: 0,
      bounds: Aabb3.minMax(Vector3(x, -1, 0), Vector3(x + 1, 0, 0)),
      hasTangents: true,
    );
    final picture = RgbaImage(4, 4, Uint8List.fromList([
      for (var y = 0; y < 4; y++)
        for (var x = 0; x < 4; x++) ...(x < 2 ? [255, 0, 0, 255] : [0, 0, 255, 255]),
    ]));
    final gpu = service.renderer.uploader.material(const Material3DData());
    HlodMember member(double x, Material3DData look) {
      final data = quad(x);
      return HlodMember(
        entity: engine.world.createEntity(),
        cx: 0,
        cz: 0,
        hash: x.toInt(),
        bounds: data.bounds,
        instances: const [],
        parts: [HlodPart(data: data, world: Matrix4.identity(), material: look, gpuMaterial: gpu, modelPath: 'x.glb', modelMaterial: 0)],
      );
    }

    // two faces, each on one colour of the picture: a palette
    PrimitiveData palette(double x) => PrimitiveData(
      vertices: Float32List.fromList([
        for (final (u, v, cu) in const [(0.0, 0.0, 0.25), (1.0, 0.0, 0.25), (0.0, 1.0, 0.25), (1.0, 0.0, 0.75), (0.0, 1.0, 0.75), (1.0, 1.0, 0.75)])
          ...[x + u, -v, 0, 0, 0, -1, 1, 0, 0, 1, cu, 0.5, 1, 1, 1, 1],
      ]),
      indices: Uint32List.fromList([0, 1, 2, 3, 5, 4]),
      material: 0,
      bounds: Aabb3.minMax(Vector3(x, -1, 0), Vector3(x + 1, 0, 0)),
      hasTangents: true,
    );
    final textured = member(0, const Material3DData(baseColorTexture: TextureRef(0), metallic: 0, roughness: 0.5));
    final plain = member(2, const Material3DData(baseColor: (0, 1, 0, 1), metallic: 0, roughness: 1));
    // light as they are, but this is about the atlas: a proxy all the same
    final paletteData = palette(4);
    final paletted = HlodMember(
      entity: engine.world.createEntity(),
      cx: 0,
      cz: 0,
      hash: 4,
      bounds: paletteData.bounds,
      instances: const [],
      parts: [
        HlodPart(
          data: paletteData,
          world: Matrix4.identity(),
          material: const Material3DData(baseColorTexture: TextureRef(0), metallic: 0, roughness: 0.5),
          gpuMaterial: gpu,
          modelPath: 'palette.glb',
          modelMaterial: 0,
        ),
      ],
    );
    final bake = await HlodBaker(minMembers: 1, minCellTriangles: 0).bake([textured, plain, paletted], pixels: (part, ref) async => picture);
    final light = await HlodBaker(minMembers: 1).bake([textured, plain, paletted], pixels: (part, ref) async => picture);
    expect(light.clusters.map((c) => c.level), [2], reason: 'a few quads: no cell proxy, only one for the region');
    final proxy = bake.model.meshes[bake.clusters.firstWhere((c) => c.level == 1).node].primitives.single;
    final atlas = bake.model.images[0].levels!.first.unpacked();
    // each vertex's colour on the atlas: red or blue where the texture is,
    // green at the swatch
    List<int> at(double u, double v) {
      final x = (u * atlas.width).floor().clamp(0, atlas.width - 1), y = (v * atlas.height).floor().clamp(0, atlas.height - 1);
      final o = (y * atlas.width + x) * 4;
      return [atlas.pixels[o], atlas.pixels[o + 1], atlas.pixels[o + 2]];
    }

    final colours = <String>{}, paletteColours = <String>{};
    final d = proxy.vertices;
    for (var t = 0; t < proxy.indices.length; t += 3) {
      // the triangle's middle, on the atlas
      var u = 0.0, v = 0.0, x = 0.0;
      for (var k = 0; k < 3; k++) {
        final o = proxy.indices[t + k] * kVertexFloats;
        u += d[o + 10] / 3;
        v += d[o + 11] / 3;
        x += d[o] / 3;
      }
      final c = at(u, v);
      if (x > 3.5) {
        // the palette quad: a white swatch, each face its colour in its
        // vertices
        expect(c, everyElement(greaterThan(200)), reason: 'the palette quad: a plain swatch');
        final o = proxy.indices[t] * kVertexFloats;
        paletteColours.add(d[o + 12] > 0.9 && d[o + 14] < 0.1 ? 'red' : (d[o + 14] > 0.9 && d[o + 12] < 0.1 ? 'blue' : 'other'));
        continue;
      }
      if (x > 1.5) {
        // the plain quad: a white swatch, green in its vertices
        expect(c, everyElement(greaterThan(200)), reason: 'the plain quad: a white swatch');
        final o = proxy.indices[t] * kVertexFloats;
        expect([d[o + 12], d[o + 13], d[o + 14]], [0, 1, 0], reason: 'the plain quad: green in its vertices');
        continue;
      }
      colours.add(c[0] > 200 && c[2] < 50 ? 'red' : (c[2] > 200 && c[0] < 50 ? 'blue' : 'other $c'));
    }
    expect(colours, {'red', 'blue'});
    expect(paletteColours, {'red', 'blue'});
  });
}
