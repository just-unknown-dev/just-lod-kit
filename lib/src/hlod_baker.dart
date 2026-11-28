import 'dart:math' as math;
import 'dart:typed_data';

import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_meshopt/just_meshopt.dart';

/// What [HlodBaker.bake] made: the proxies (a model, a node a cluster) and
/// the clusters to save in the scene's `Hlod3DComponent`.
final class HlodBake {
  HlodBake(this.model, this.clusters, this.membersTriangles, this.proxyTriangles, this.milliseconds);

  /// The proxies: a node (and mesh, and material with its two atlases) a
  /// cluster.
  final ModelData model;

  /// The clusters, regions and cells.
  final List<HlodClusterInfo> clusters;

  /// Triangles of what the cells stand for, and of their proxies.
  final int membersTriangles, proxyTriangles;

  final double milliseconds;

  @override
  String toString() =>
      '${clusters.where((c) => c.level == 1).length} cells and ${clusters.where((c) => c.level == 2).length} regions · '
      '$membersTriangles triangles → $proxyTriangles in the cells\' proxies · ${milliseconds.toStringAsFixed(0)} ms';
}

/// Fetches the pixels of [ref] (a texture of [part]'s material), or null
/// when they cannot be had (its colour is then taken alone).
typedef HlodPixels = Future<RgbaImage?> Function(HlodPart part, TextureRef ref);

/// Bakes a scene's hierarchical levels of detail from its still things
/// (`Graphics3DSceneRenderer.hlodMembers`): each [cellSize] cell holding at
/// least [minMembers] of them becomes one proxy — their triangles merged,
/// simplified with meshoptimizer (to about [cellRatio] of them, at most
/// [cellError] of the cluster's size off), their materials baked into one
/// atlas — and each region of [regionCells] × [regionCells] cells another,
/// coarser ([regionRatio], [regionError]).
///
/// The atlas holds each plain-coloured material as a small swatch (its
/// colour, roughness and metalness), and each textured one's texture,
/// shrunk to at most [cellImage] (a region's [regionImage]) pixels a side,
/// its factor multiplied in, the parts' texture coordinates moved onto it;
/// a texture that tiles (coordinates past 0..1) becomes a swatch of its
/// average colour. A second atlas holds roughness and metalness the same
/// way. Vertex colours are kept. Emissive and normal maps are left out.
///
/// A proxy is drawn below the screen size where its error looks
/// [pixelError] pixels on a screen 1080 high, and never above
/// [maxCellSize] (a region's [maxRegionSize]).
final class HlodBaker {
  HlodBaker({
    this.cellSize = 32,
    this.regionCells = 4,
    this.minMembers = 2,
    this.cellRatio = 0.25,
    this.cellError = 0.01,
    this.regionRatio = 0.25,
    this.regionError = 0.015,
    this.cellImage = 64,
    this.regionImage = 32,
    this.minCellTriangles = 2000,
    this.minCellGroups = 8,
    this.maxAtlas = 1024,
    this.pixelError = 2,
    this.maxCellSize = 0.35,
    this.maxRegionSize = 0.35,
  });

  final double cellSize;
  final int regionCells;
  final int minMembers;
  final double cellRatio, cellError, regionRatio, regionError;
  final int cellImage, regionImage, maxAtlas;

  /// A cell gets a proxy of its own only when it holds at least this many
  /// triangles, or this many different meshes (a mesh in a material): a
  /// few light pieces, repeated across cells, are drawn cheaper as they
  /// are (the renderer draws the copies of one mesh in one call) until
  /// their region's proxy takes over.
  final int minCellTriangles, minCellGroups;
  final double pixelError, maxCellSize, maxRegionSize;

  /// Bakes [members] (found with cells of [cellSize]); [pixels] reads a
  /// textured material's texture.
  Future<HlodBake> bake(List<HlodMember> members, {required HlodPixels pixels}) async {
    final clock = Stopwatch()..start();
    final byCell = <(int, int), List<HlodMember>>{};
    for (final m in members) {
      (byCell[(m.cx, m.cz)] ??= []).add(m);
    }
    final cellHashes = Graphics3DSceneHlod.cellHashes(members);
    final meshes = <MeshData>[];
    final materials = <Material3DData>[];
    final textures = <TextureData>[];
    final images = <ImageData>[];
    final nodes = <NodeData>[];
    final clusters = <HlodClusterInfo>[];
    final bounds = Aabb3()..setEmpty();
    var memberTriangles = 0, proxyTriangles = 0;
    final pixelCache = <Object, RgbaImage?>{};

    Future<void> add(List<HlodMember> inside, int level, int cx, int cz, int hash) async {
      final proxy = await _proxy(
        inside,
        pixels: (part, ref) async {
          final key = (part.modelPath ?? identityHashCode(part.gpuMaterial), part.modelMaterial, ref.texture);
          if (pixelCache.containsKey(key)) return pixelCache[key];
          return pixelCache[key] = await pixels(part, ref);
        },
        ratio: level == 1 ? cellRatio : regionRatio,
        error: level == 1 ? cellError : regionError,
        image: level == 1 ? cellImage : regionImage,
      );
      if (proxy == null) return;
      final (primitive, base, metalRough, masked, absError) = proxy;
      final t = textures.length, im = images.length;
      images
        ..add(ImageData(Uint8List(0), null, 'hlod $level $cx $cz colour', levels: _mips(base, srgb: true)))
        ..add(ImageData(Uint8List(0), null, 'hlod $level $cx $cz rough', levels: _mips(metalRough, srgb: false), levelsSrgb: false));
      const clamp = SamplerData(wrapS: 33071, wrapT: 33071);
      textures
        ..add(TextureData(im, clamp))
        ..add(TextureData(im + 1, clamp));
      final material = materials.length;
      materials.add(
        Material3DData(
          name: 'hlod $level $cx $cz',
          baseColorTexture: TextureRef(t),
          metallicRoughnessTexture: TextureRef(t + 1),
          metallic: 1,
          roughness: 1,
          alphaMode: masked ? AlphaMode.mask : AlphaMode.opaque,
          doubleSided: masked,
        ),
      );
      final mesh = meshes.length;
      meshes.add(
        MeshData('hlod $level $cx $cz', [
          PrimitiveData(
            vertices: primitive.vertices,
            indices: primitive.indices,
            material: material,
            bounds: primitive.bounds,
            hasTangents: false,
          ),
        ]),
      );
      final node = nodes.length;
      nodes.add(NodeData(name: 'hlod $level $cx $cz', local: Matrix4.identity(), children: const [], mesh: mesh));
      final box = Aabb3()..setEmpty();
      for (final m in inside) {
        box.addBox(m.bounds);
      }
      bounds.addBox(box);
      final dx = box.max.x - box.min.x, dy = box.max.y - box.min.y, dz = box.max.z - box.min.z;
      final radius = 0.5 * math.sqrt(dx * dx + dy * dy + dz * dz);
      final size = math.min(
        level == 1 ? maxCellSize : maxRegionSize,
        2 * (pixelError / 1080) * radius / math.max(absError, 0.02),
      );
      final triangles = primitive.indices.length ~/ 3;
      clusters.add(
        HlodClusterInfo(
          level: level,
          cx: cx,
          cz: cz,
          node: node,
          hash: hash,
          screenSize: size,
          bounds: box,
          error: absError,
          triangles: triangles,
          members: inside.length,
        ),
      );
      if (level == 1) {
        proxyTriangles += triangles;
        for (final m in inside) {
          for (final p in m.parts) {
            memberTriangles += p.data.indices.length ~/ 3;
          }
        }
      }
    }

    // cells
    final cells = byCell.keys.toList()..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    for (final cell in cells) {
      final inside = byCell[cell]!;
      if (inside.length < minMembers) continue;
      var triangles = 0;
      final groups = <(Object, Object)>{};
      for (final m in inside) {
        for (final p in m.parts) {
          triangles += p.data.indices.length ~/ 3;
          groups.add((p.data, p.gpuMaterial));
        }
      }
      if (triangles < minCellTriangles && groups.length < minCellGroups) continue;
      await add(inside, 1, cell.$1, cell.$2, cellHashes[cell]!);
    }
    // regions
    final regions = <(int, int)>{for (final (x, z) in cells) ((x / regionCells).floor() * regionCells, (z / regionCells).floor() * regionCells)};
    for (final (rx, rz) in regions) {
      final inside = <HlodMember>[
        for (var x = rx; x < rx + regionCells; x++)
          for (var z = rz; z < rz + regionCells; z++) ...?byCell[(x, z)],
      ];
      if (inside.length < minMembers) continue;
      await add(inside, 2, rx, rz, Graphics3DSceneHlod.regionHash(cellHashes, rx, rz, regionCells));
    }
    final model = ModelData(
      name: 'hlod',
      meshes: meshes,
      materials: materials,
      textures: textures,
      images: images,
      nodes: nodes,
      roots: [for (var i = 0; i < nodes.length; i++) i],
      lights: const [],
      bounds: bounds.isEmpty ? Aabb3.minMax(Vector3.zero(), Vector3.zero()) : bounds,
    );
    return HlodBake(model, clusters, memberTriangles, proxyTriangles, clock.elapsedMicroseconds / 1000);
  }

  /// One cluster's proxy: its merged, simplified triangles, its two
  /// atlases, whether anything in it is cut out, and how far it is off (in
  /// metres); null when there is nothing to merge.
  Future<(PrimitiveData, RgbaImage, RgbaImage, bool, double)?> _proxy(
    List<HlodMember> members, {
    required HlodPixels pixels,
    required double ratio,
    required double error,
    required int image,
  }) async {
    // The surfaces: a picture a texture (its factor in), on the atlas; a
    // white swatch anything else, its colour in the vertices (linear, as
    // vertex colours are: the same on every GPU, whether or not it decodes
    // sRGB textures), a swatch for each metalness, roughness and alpha mode.
    // A texture whose faces each take one colour of it (a palette, as
    // low-poly kits colour their models) gives each vertex its texel;
    // another that cannot move onto the atlas (it repeats), its average.
    final surfaces = <Object, _Surface>{};
    final partSurface = <HlodPart, _Surface>{};
    final paletteOf = <HlodPart, RgbaImage>{};
    final colourOf = <HlodPart, (double, double, double, double)>{};
    var masked = false;
    for (final m in members) {
      for (final part in m.parts) {
        final look = part.material;
        if (look.alphaMode == AlphaMode.mask) masked = true;
        final ref = look.baseColorTexture;
        RgbaImage? picture;
        var unit = false, flat = false;
        if (ref != null) {
          picture = await pixels(part, ref);
          if (picture != null) {
            flat = _flatCache[(part.data, picture, ref)] ??= _flatFaces(part.data, ref, picture);
            unit = !flat && _unitUvs(part.data, ref);
          }
        }
        if (flat) paletteOf[part] = picture!;
        final mr = look.metallicRoughnessTexture;
        final key = unit
            ? ('picture', identityHashCode(picture), look.baseColor, look.metallic, look.roughness, look.alphaMode)
            : ('swatch', look.metallic, look.roughness, look.alphaMode);
        partSurface[part] = surfaces[key] ??= _Surface(
          look,
          picture: unit ? picture : null,
          metalRough: unit && mr != null ? await pixels(part, mr) : null,
          ref: ref,
        );
        if (!unit) {
          final (r0, g0, b0, a0) = look.baseColor;
          if (picture != null && !flat) {
            final (ar, ag, ab, aa) = _average(picture);
            colourOf[part] = (_linear[ar] * r0, _linear[ag] * g0, _linear[ab] * b0, aa / 255 * a0);
          } else {
            colourOf[part] = (r0, g0, b0, a0);
          }
        }
      }
    }
    if (surfaces.isEmpty) return null;
    // The atlas: pictures shrunk to fit, then swatches, on shelves.
    var limit = image;
    late int side;
    while (true) {
      side = _pack(surfaces.values, limit);
      if (side <= maxAtlas || limit <= 4) break;
      limit ~/= 2;
    }
    final base = RgbaImage(side, side, Uint8List(side * side * 4));
    final metalRough = RgbaImage(side, side, Uint8List(side * side * 4));
    for (final s in surfaces.values) {
      s.paint(base, metalRough);
    }
    // The merged mesh, in the world, its coordinates on the atlas.
    var vertexCount = 0, indexCount = 0;
    for (final m in members) {
      for (final p in m.parts) {
        vertexCount += p.data.vertexCount;
        indexCount += p.data.indices.length;
      }
    }
    final vertices = Float32List(vertexCount * kVertexFloats);
    final indices = Uint32List(indexCount);
    var vo = 0, io = 0;
    final n = Matrix4.zero();
    for (final m in members) {
      for (final p in m.parts) {
        final s = partSurface[p]!;
        final w = p.world.storage;
        n
          ..setFrom(p.world)
          ..invert()
          ..transpose();
        final ns = n.storage;
        final mirrored = p.world.determinant() < 0;
        final base0 = vo;
        final src = p.data.vertices;
        final ref = p.material.baseColorTexture;
        final palette = paletteOf[p];
        final colour = colourOf[p];
        for (var v = 0; v < p.data.vertexCount; v++) {
          final si = v * kVertexFloats, di = vo * kVertexFloats;
          final x = src[si], y = src[si + 1], z = src[si + 2];
          final nx = src[si + 3], ny = src[si + 4], nz = src[si + 5];
          var ux = ns[0] * nx + ns[4] * ny + ns[8] * nz;
          var uy = ns[1] * nx + ns[5] * ny + ns[9] * nz;
          var uz = ns[2] * nx + ns[6] * ny + ns[10] * nz;
          final len = math.sqrt(ux * ux + uy * uy + uz * uz);
          if (len > 1e-12) {
            ux /= len;
            uy /= len;
            uz /= len;
          }
          final (au, av) = s.uvOf(src[si + 10], src[si + 11], ref, side);
          var cr = src[si + 12], cg = src[si + 13], cb = src[si + 14], ca = src[si + 15];
          if (colour != null) {
            cr *= colour.$1;
            cg *= colour.$2;
            cb *= colour.$3;
            ca *= colour.$4;
          }
          if (palette != null) {
            final q = _texel(palette, src[si + 10], src[si + 11], ref!);
            cr *= _linear[palette.pixels[q]];
            cg *= _linear[palette.pixels[q + 1]];
            cb *= _linear[palette.pixels[q + 2]];
            ca *= palette.pixels[q + 3] / 255;
          }
          vertices
            ..[di] = w[0] * x + w[4] * y + w[8] * z + w[12]
            ..[di + 1] = w[1] * x + w[5] * y + w[9] * z + w[13]
            ..[di + 2] = w[2] * x + w[6] * y + w[10] * z + w[14]
            ..[di + 3] = ux
            ..[di + 4] = uy
            ..[di + 5] = uz
            ..[di + 10] = au
            ..[di + 11] = av
            ..[di + 12] = cr
            ..[di + 13] = cg
            ..[di + 14] = cb
            ..[di + 15] = ca;
          vo++;
        }
        final idx = p.data.indices;
        for (var t = 0; t + 2 < idx.length; t += 3) {
          indices[io++] = base0 + idx[t];
          indices[io++] = base0 + (mirrored ? idx[t + 2] : idx[t + 1]);
          indices[io++] = base0 + (mirrored ? idx[t + 1] : idx[t + 2]);
        }
      }
    }
    // Simplified: normals, atlas coordinates and vertex colours weigh in,
    // small parts go.
    var kept = indices;
    var absError = 0.0;
    if (indices.length > 3 * 64 && MeshOpt.isAvailable) {
      const stride = 8;
      final attributes = Float32List(vertexCount * stride);
      for (var v = 0; v < vertexCount; v++) {
        final o = v * kVertexFloats, a = v * stride;
        attributes
          ..[a] = vertices[o + 3]
          ..[a + 1] = vertices[o + 4]
          ..[a + 2] = vertices[o + 5]
          ..[a + 3] = vertices[o + 10]
          ..[a + 4] = vertices[o + 11]
          ..[a + 5] = vertices[o + 12]
          ..[a + 6] = vertices[o + 13]
          ..[a + 7] = vertices[o + 14];
      }
      final lods = MeshOpt.buildLods(
        MeshLodInput(
          positions: vertices,
          positionStride: kVertexFloats,
          indices: indices,
          attributes: attributes,
          attributeStride: stride,
          attributeWeights: Float32List.fromList([0.5, 0.5, 0.5, 1, 1, 1, 1, 1]),
        ),
        ratios: [ratio],
        maxErrors: [error],
        prune: true,
      );
      if (lods.isNotEmpty && lods.first.indices.isNotEmpty) {
        kept = lods.first.indices;
        absError = lods.first.error * MeshOpt.scaleOf(vertices, positionStride: kVertexFloats);
      }
    }
    // Only the vertices it still uses, in a model's own axes (glTF's, +Y
    // up and +Z toward the viewer): the model is placed as any other, turned
    // into the engine's axes (`gltfToEngine`, a half turn about X) when drawn.
    final remap = Int32List(vertexCount)..fillRange(0, vertexCount, -1);
    var used = 0;
    for (final i in kept) {
      if (remap[i] < 0) remap[i] = used++;
    }
    final out = Float32List(used * kVertexFloats);
    final box = Aabb3()..setEmpty();
    for (var v = 0; v < vertexCount; v++) {
      final r = remap[v];
      if (r < 0) continue;
      final o = r * kVertexFloats;
      out.setRange(o, o + kVertexFloats, vertices, v * kVertexFloats);
      out
        ..[o + 1] = -out[o + 1]
        ..[o + 2] = -out[o + 2]
        ..[o + 4] = -out[o + 4]
        ..[o + 5] = -out[o + 5];
      box.addXYZ(out[o], out[o + 1], out[o + 2]);
    }
    final outIndices = Uint32List.fromList([for (final i in kept) remap[i]]);
    return (
      PrimitiveData(vertices: out, indices: outIndices, material: 0, bounds: box, hasTangents: false),
      base,
      metalRough,
      masked,
      absError,
    );
  }

  /// Parts looked at for a palette, by mesh, texture and reference.
  final Map<(PrimitiveData, RgbaImage, TextureRef), bool> _flatCache = {};

  /// Whether [data]'s faces each take one colour of [picture] (through
  /// [ref]): nine in ten of them (up to 2000 looked at) have their corners
  /// and middle on texels of one colour, as on a palette texture.
  static bool _flatFaces(PrimitiveData data, TextureRef ref, RgbaImage picture) {
    final idx = data.indices, v = data.vertices, px = picture.pixels;
    final faces = idx.length ~/ 3;
    if (faces == 0) return false;
    bool near(int a, int b) =>
        (px[a] - px[b]).abs() <= 12 && (px[a + 1] - px[b + 1]).abs() <= 12 && (px[a + 2] - px[b + 2]).abs() <= 12;
    final step = math.max(1, faces ~/ 2000);
    var seen = 0, flat = 0;
    for (var f = 0; f < faces; f += step) {
      seen++;
      final a = idx[f * 3] * kVertexFloats, b = idx[f * 3 + 1] * kVertexFloats, c = idx[f * 3 + 2] * kVertexFloats;
      final t0 = _texel(picture, v[a + 10], v[a + 11], ref);
      final t1 = _texel(picture, v[b + 10], v[b + 11], ref);
      final t2 = _texel(picture, v[c + 10], v[c + 11], ref);
      final tm = _texel(picture, (v[a + 10] + v[b + 10] + v[c + 10]) / 3, (v[a + 11] + v[b + 11] + v[c + 11]) / 3, ref);
      if (near(tm, t0) && near(tm, t1) && near(tm, t2)) flat++;
    }
    return flat >= seen * 0.9;
  }

  /// The offset in [picture]'s pixels of the texel at ([u], [v]) through
  /// [ref] (repeating).
  static int _texel(RgbaImage picture, double u, double v, TextureRef ref) {
    final (tu, tv) = _transform(u, v, ref);
    final fu = tu >= 0 && tu <= 1 ? tu : tu - tu.floor(), fv = tv >= 0 && tv <= 1 ? tv : tv - tv.floor();
    final x = (fu * picture.width).floor().clamp(0, picture.width - 1);
    final y = (fv * picture.height).floor().clamp(0, picture.height - 1);
    return (y * picture.width + x) * 4;
  }

  /// Whether every texture coordinate of [data] (through [ref]'s
  /// transform) lies on the texture once (0..1): it can move onto an atlas.
  static bool _unitUvs(PrimitiveData data, TextureRef ref) {
    for (var v = 0; v < data.vertexCount; v++) {
      final (u, w) = _transform(data.vertices[v * kVertexFloats + 10], data.vertices[v * kVertexFloats + 11], ref);
      if (u < -0.01 || u > 1.01 || w < -0.01 || w > 1.01) return false;
    }
    return true;
  }

  static (double, double) _transform(double u, double v, TextureRef ref) {
    if (!ref.hasTransform) return (u, v);
    final c = math.cos(ref.rotation), s = math.sin(ref.rotation);
    final x = u * ref.scale.$1, y = v * ref.scale.$2;
    return (c * x - s * y + ref.offset.$1, s * x + c * y + ref.offset.$2);
  }

  static (int, int, int, int) _average(RgbaImage image) {
    var r = 0, g = 0, b = 0, a = 0;
    final n = image.width * image.height;
    for (var i = 0; i < n; i++) {
      r += image.pixels[i * 4];
      g += image.pixels[i * 4 + 1];
      b += image.pixels[i * 4 + 2];
      a += image.pixels[i * 4 + 3];
    }
    return n == 0 ? (255, 255, 255, 255) : (r ~/ n, g ~/ n, b ~/ n, a ~/ n);
  }

  /// Places every surface on shelves in a square atlas (pictures at most
  /// [limit] pixels a side, swatches 4); its side.
  static int _pack(Iterable<_Surface> surfaces, int limit) {
    final list = surfaces.toList();
    for (final s in list) {
      s.size(limit);
    }
    list.sort((a, b) => b.h.compareTo(a.h));
    var area = 0;
    for (final s in list) {
      area += (s.w + 2) * (s.h + 2);
    }
    var side = 16;
    while (side * side < area) {
      side *= 2;
    }
    while (true) {
      var x = 0, y = 0, shelf = 0;
      var fits = true;
      for (final s in list) {
        final w = s.w + 2, h = s.h + 2;
        if (x + w > side) {
          x = 0;
          y += shelf;
          shelf = 0;
        }
        if (w > side || y + h > side) {
          fits = false;
          break;
        }
        s
          ..x = x + 1
          ..y = y + 1;
        x += w;
        shelf = math.max(shelf, h);
      }
      if (fits) return side;
      side *= 2;
    }
  }

  /// [image]'s mip chain, each level a 2 × 2 average of the one before
  /// (in linear light when [srgb]).
  static List<RgbaImage> _mips(RgbaImage image, {required bool srgb}) {
    final out = [image];
    while (out.last.width > 1 && out.last.height > 1) {
      final from = out.last;
      final w = from.width ~/ 2, h = from.height ~/ 2;
      final to = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          for (var c = 0; c < 4; c++) {
            double at(int xx, int yy) {
              final v = from.pixels[((yy * from.width) + xx) * 4 + c];
              return srgb && c < 3 ? _linear[v] : v / 255;
            }

            final mean = (at(x * 2, y * 2) + at(x * 2 + 1, y * 2) + at(x * 2, y * 2 + 1) + at(x * 2 + 1, y * 2 + 1)) / 4;
            to[(y * w + x) * 4 + c] = srgb && c < 3 ? _srgb(mean) : (mean * 255).round().clamp(0, 255);
          }
        }
      }
      out.add(RgbaImage(w, h, to));
    }
    return out;
  }
}

final List<double> _linear = [
  for (var i = 0; i < 256; i++)
    i / 255 <= 0.04045 ? i / 255 / 12.92 : math.pow((i / 255 + 0.055) / 1.055, 2.4).toDouble(),
];

int _srgb(double linear) {
  final l = linear.clamp(0.0, 1.0);
  final s = l <= 0.0031308 ? l * 12.92 : 1.055 * math.pow(l, 1 / 2.4) - 0.055;
  return (s * 255).round().clamp(0, 255);
}

/// One surface on a cluster's atlas: a texture shrunk with its factor in,
/// or a white swatch for one metalness, roughness and alpha mode (the
/// colour is in the vertices).
final class _Surface {
  _Surface(this.look, {this.picture, this.metalRough, this.ref});

  final Material3DData look;
  final RgbaImage? picture, metalRough;
  final TextureRef? ref;

  int x = 0, y = 0, w = 4, h = 4;

  void size(int limit) {
    final p = picture;
    if (p == null) {
      w = h = 4;
      return;
    }
    final scale = math.min(1.0, limit / math.max(p.width, p.height));
    w = math.max(4, (p.width * scale).round());
    h = math.max(4, (p.height * scale).round());
  }

  /// Where texture coordinate ([u], [v]) of a part with this surface lands
  /// on the atlas ([side] pixels a side).
  (double, double) uvOf(double u, double v, TextureRef? ref, int side) {
    if (picture == null || ref == null) return ((x + w / 2) / side, (y + h / 2) / side);
    final (tu, tv) = HlodBaker._transform(u, v, ref);
    return ((x + tu.clamp(0.0, 1.0) * w) / side, (y + tv.clamp(0.0, 1.0) * h) / side);
  }

  /// Paints itself (and a pixel of its edge round it) into [base] and
  /// [roughOut].
  void paint(RgbaImage base, RgbaImage roughOut) {
    final (r0, g0, b0, a0) = look.baseColor;
    final rough = (look.roughness.clamp(0.0, 1.0) * 255).round();
    final metal = (look.metallic.clamp(0.0, 1.0) * 255).round();
    final p = picture, mr = metalRough;
    for (var j = -1; j <= h; j++) {
      for (var i = -1; i <= w; i++) {
        final ax = x + i, ay = y + j;
        if (ax < 0 || ay < 0 || ax >= base.width || ay >= base.height) continue;
        final o = (ay * base.width + ax) * 4;
        // a texel of the picture (edge texels repeated into the margin)
        final u = (i.clamp(0, w - 1) + 0.5) / w, v = (j.clamp(0, h - 1) + 0.5) / h;
        int r, g, b, a;
        if (p != null) {
          // the texels this atlas pixel covers, averaged (in linear light)
          final ci = i.clamp(0, w - 1), cj = j.clamp(0, h - 1);
          final x0 = (ci * p.width / w).floor(), y0 = (cj * p.height / h).floor();
          final x1 = math.min(p.width, math.max(x0 + 1, ((ci + 1) * p.width / w).floor()));
          final y1 = math.min(p.height, math.max(y0 + 1, ((cj + 1) * p.height / h).floor()));
          var sr = 0.0, sg = 0.0, sb = 0.0, sa = 0.0;
          for (var yy = y0; yy < y1; yy++) {
            for (var xx = x0; xx < x1; xx++) {
              final q = (yy * p.width + xx) * 4;
              sr += _linear[p.pixels[q]];
              sg += _linear[p.pixels[q + 1]];
              sb += _linear[p.pixels[q + 2]];
              sa += p.pixels[q + 3];
            }
          }
          final n = (x1 - x0) * (y1 - y0);
          r = _srgb(sr / n * r0);
          g = _srgb(sg / n * g0);
          b = _srgb(sb / n * b0);
          a = (sa / n * a0).round().clamp(0, 255);
        } else {
          // a swatch: white, the colour is in the vertices
          r = g = b = a = 255;
        }
        base.pixels
          ..[o] = r
          ..[o + 1] = g
          ..[o + 2] = b
          ..[o + 3] = a;
        var gr = rough, bm = metal;
        if (mr != null) {
          final px = (u * mr.width).floor().clamp(0, mr.width - 1), py = (v * mr.height).floor().clamp(0, mr.height - 1);
          final q = (py * mr.width + px) * 4;
          gr = (mr.pixels[q + 1] * look.roughness).round().clamp(0, 255);
          bm = (mr.pixels[q + 2] * look.metallic).round().clamp(0, 255);
        }
        roughOut.pixels
          ..[o] = 255
          ..[o + 1] = gr
          ..[o + 2] = bm
          ..[o + 3] = 255;
      }
    }
  }
}
