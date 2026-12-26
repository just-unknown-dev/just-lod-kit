import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

import 'hlod_baker.dart';

/// Reads the pixels of the textures HLOD bakes into its atlases: a model's
/// from its file (its cooked copy's decoded levels, or its glTF's images
/// decoded), a shape's from the GPU.
final class HlodTextures {
  HlodTextures(this.models);

  final Graphics3DModels models;
  final Map<String, Future<ModelData?>> _data = {};

  /// [ref]'s pixels for [part], or null.
  Future<RgbaImage?> pixels(HlodPart part, TextureRef ref) async {
    final path = part.modelPath;
    if (path != null) {
      final data = await (_data[path] ??= _load(path));
      final image = data == null || ref.texture >= data.textures.length ? null : data.textures[ref.texture].image;
      if (data == null || image == null || image >= data.images.length) return null;
      final source = data.images[image];
      final levels = source.levels;
      if (levels != null && levels.isNotEmpty) return levels.first.unpacked();
      if (source.bytes.isEmpty) return null;
      try {
        return await decodeImage(source.bytes);
      } on Object {
        return null;
      }
    }
    // a shape: its material's texture, read back from the GPU
    final look = part.material;
    final slot = identical(ref, look.baseColorTexture) ? 0 : (identical(ref, look.metallicRoughnessTexture) ? 1 : -1);
    if (slot < 0) return null;
    try {
      final image = part.gpuMaterial.textures[slot].$1.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      final out = bytes == null ? null : RgbaImage(image.width, image.height, bytes.buffer.asUint8List());
      image.dispose();
      return out;
    } on Object {
      return null;
    }
  }

  Future<ModelData?> _load(String path) async {
    try {
      final cooked = '$path${ModelImportSettings.cookedExtension}';
      try {
        return CookedModel.read(await models.read(cooked), name: cooked);
      } on Object {
        // no cooked copy: the file itself
      }
      if (path.toLowerCase().endsWith(ModelImportSettings.cookedExtension)) {
        return CookedModel.read(await models.read(path), name: path);
      }
      final folder = path.contains('/') ? path.substring(0, path.lastIndexOf('/') + 1) : '';
      return await loadModelData(await models.read(path), name: path, fetch: (uri) => models.read('$folder$uri'));
    } on Object {
      return null;
    }
  }
}

/// Builds a scene's HLOD and keeps it with the scene: the proxies written
/// as a cooked model, the clusters put in the scene's `Hlod3DComponent`.
abstract final class HlodBuild {
  /// Bakes what [graphics] draws of [world] with [baker], writes the
  /// proxies to [path] (project-relative, under [projectRoot]), and puts
  /// them in the world's `Hlod3DComponent` — on an "HLOD" entity made for
  /// it when there is none. The scene is then to be saved.
  static Future<HlodBake> build(
    Graphics3D graphics,
    World world, {
    required String projectRoot,
    required String path,
    HlodBaker? baker,
  }) async {
    final b = baker ?? HlodBaker();
    final members = graphics.sceneRenderer.hlodMembers(cellSize: b.cellSize);
    final bake = await b.bake(members, pixels: HlodTextures(graphics.models).pixels);
    final file = File('$projectRoot/$path');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(CookedModel.write(bake.model), flush: true);
    Hlod3DComponent? component;
    for (final e in world.query([Hlod3DComponent])) {
      component = e.getComponent<Hlod3DComponent>();
      break;
    }
    component ??= Hlod3DComponent();
    if (world.query([Hlod3DComponent]).isEmpty) {
      world.createEntityWithComponents([component], name: 'HLOD');
    }
    component
      ..model = path
      ..cellSize = b.cellSize
      ..regionCells = b.regionCells
      ..clusters = bake.clusters
      // every cell's hash, for a streamed level's cells not loaded
      ..cellHashes = [
        for (final MapEntry(key: (x, z), :value) in Graphics3DSceneHlod.cellHashes(members).entries) (x, z, value),
      ];
    // what was loaded from this path before is not what is there now
    graphics.models.reload(path);
    return bake;
  }

  /// The bytes [build] would write, without writing them (tests).
  static Uint8List encode(HlodBake bake) => CookedModel.write(bake.model);
}
