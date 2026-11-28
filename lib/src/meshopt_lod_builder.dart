import 'dart:math' as math;
import 'dart:typed_data';

import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_meshopt/just_meshopt.dart';

/// Builds a model's levels of detail on meshoptimizer, when it is cooked:
/// each primitive simplified level by level (each level from the one
/// before), its vertices untouched — a skinned model keeps its skeleton,
/// weights and morphs at every level — normals, texture coordinates and skin
/// weights weighing in on what goes first, the seams between a mesh's parts
/// locked so no gap opens, and parts too small to see at a level dropped
/// from it.
///
/// Plain data, so the cooker runs it in another isolate.
class MeshoptLodBuilder implements ModelLodBuilder {
  const MeshoptLodBuilder();

  @override
  String get id => 'meshopt ${MeshOpt.version ?? '-'} v1';

  @override
  ModelData build(ModelData data, ModelLodSettings settings) {
    final levels = settings.levels;
    if (levels.isEmpty) return data;
    final count = levels.length;
    final triangles = List<int>.filled(count + 1, 0);
    final errors = List<double>.filled(count + 1, 0);
    final modelSize = _diagonal(data.bounds);
    final meshes = <MeshData>[];
    for (final mesh in data.meshes) {
      final locks = _seams(mesh.primitives);
      // the biggest part is never dropped: something is always drawn
      var biggest = 0;
      for (var i = 1; i < mesh.primitives.length; i++) {
        if (_diagonal(mesh.primitives[i].bounds) > _diagonal(mesh.primitives[biggest].bounds)) biggest = i;
      }
      final primitives = <PrimitiveData>[];
      for (var pi = 0; pi < mesh.primitives.length; pi++) {
        final p = mesh.primitives[pi];
        final lods = _levels(p, settings, locks[pi]);
        // a part that would be under a pixel or two once its level is drawn
        final share = modelSize <= 0 ? 1.0 : _diagonal(p.bounds) / modelSize;
        for (var l = 0; l < count; l++) {
          if (pi != biggest && settings.partScreenSize > 0 && levels[l].screenSize * share < settings.partScreenSize) {
            lods[l] = PrimitiveLod(Uint32List(0));
          }
        }
        triangles[0] += p.indices.length ~/ 3;
        for (var l = 0; l < count; l++) {
          triangles[l + 1] += lods[l].indices.length ~/ 3;
          errors[l + 1] = math.max(errors[l + 1], lods[l].error);
        }
        primitives.add(
          PrimitiveData(
            vertices: p.vertices,
            indices: p.indices,
            material: p.material,
            bounds: p.bounds,
            hasTangents: p.hasTangents,
            skin: p.skin,
            targets: p.targets,
            lods: lods,
          ),
        );
      }
      meshes.add(MeshData(mesh.name, primitives, weights: mesh.weights, targetNames: mesh.targetNames));
    }
    return ModelData(
      name: data.name,
      meshes: meshes,
      materials: data.materials,
      textures: data.textures,
      images: data.images,
      nodes: data.nodes,
      roots: data.roots,
      lights: data.lights,
      bounds: data.bounds,
      skins: data.skins,
      animations: data.animations,
      warnings: data.warnings,
      lods: ModelLodInfo(
        screenSizes: [for (final l in levels) l.screenSize],
        cullScreenSize: settings.cullScreenSize,
        transition: settings.transition,
        fadeSeconds: settings.fadeSeconds,
        triangles: triangles,
        errors: errors,
      ),
    );
  }

  /// [p] at each of [settings]' levels.
  List<PrimitiveLod> _levels(PrimitiveData p, ModelLodSettings settings, Uint8List? lock) {
    final n = p.vertexCount;
    final skin = p.skin;
    // normals, texture coordinates and skin weights: what should hold
    const stride = 9;
    final attributes = Float32List(n * stride);
    for (var v = 0; v < n; v++) {
      final o = v * kVertexFloats, a = v * stride;
      attributes
        ..[a] = p.vertices[o + 3]
        ..[a + 1] = p.vertices[o + 4]
        ..[a + 2] = p.vertices[o + 5]
        ..[a + 3] = p.vertices[o + 10]
        ..[a + 4] = p.vertices[o + 11];
      if (skin != null) {
        final s = v * kSkinFloats + 4;
        attributes
          ..[a + 5] = skin[s]
          ..[a + 6] = skin[s + 1]
          ..[a + 7] = skin[s + 2]
          ..[a + 8] = skin[s + 3];
      }
    }
    final nw = settings.normalWeight, uw = settings.uvWeight, sw = skin == null ? 0.0 : settings.skinWeight;
    final lods = MeshOpt.buildLods(
      MeshLodInput(
        positions: p.vertices,
        positionStride: kVertexFloats,
        indices: p.indices,
        attributes: attributes,
        attributeStride: stride,
        attributeWeights: Float32List.fromList([nw, nw, nw, uw, uw, sw, sw, sw, sw]),
        vertexLock: lock,
      ),
      ratios: [for (final l in settings.levels) l.ratio],
      maxErrors: [for (final l in settings.levels) l.maxError],
      prune: true,
      sloppyFallback: true,
    );
    return [for (final l in lods) PrimitiveLod(l.indices, error: l.error)];
  }

  /// For each of [primitives], its vertices that share a place with another
  /// primitive's (a seam between two parts of one mesh): kept where they are
  /// at every level, so no gap opens. Null for a primitive with none.
  static List<Uint8List?> _seams(List<PrimitiveData> primitives) {
    if (primitives.length < 2) return List<Uint8List?>.filled(primitives.length, null);
    // where each place is, by which primitives have a vertex there
    final owners = <(int, int, int), int>{};
    (int, int, int) key(Float32List v, int o) =>
        ((v[o] * 1e4).round(), (v[o + 1] * 1e4).round(), (v[o + 2] * 1e4).round());
    for (var pi = 0; pi < primitives.length; pi++) {
      final v = primitives[pi].vertices;
      for (var o = 0; o < v.length; o += kVertexFloats) {
        final k = key(v, o);
        final had = owners[k];
        owners[k] = had == null ? pi : (had == pi ? pi : -1);
      }
    }
    return [
      for (var pi = 0; pi < primitives.length; pi++)
        () {
          final v = primitives[pi].vertices;
          final lock = Uint8List(primitives[pi].vertexCount);
          var any = false;
          for (var i = 0, o = 0; o < v.length; i++, o += kVertexFloats) {
            if (owners[key(v, o)] == -1) {
              lock[i] = MeshLodInput.lock;
              any = true;
            }
          }
          return any ? lock : null;
        }(),
    ];
  }

  static double _diagonal(Aabb3 b) {
    if (b.isEmpty) return 0;
    final dx = b.max.x - b.min.x, dy = b.max.y - b.min.y, dz = b.max.z - b.min.z;
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }
}
