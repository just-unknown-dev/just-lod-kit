// The meshoptimizer builder on the workspace's own models: the shooter's
// hero (52k triangles, skinned, two parts) and its rifle (17 parts).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_graphics_engine/assets.dart' show CookedModel, cookModel;
import 'package:just_lod_kit/just_lod_kit.dart';

const hero = '../../assets/models/jge_tps_hero.glb';
const rifle = '../../assets/models/rifle.glb';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the hero gets three levels, its skeleton kept', () async {
    final data = await loadModelData(File(hero).readAsBytesSync(), name: hero);
    final clock = Stopwatch()..start();
    final built = const MeshoptLodBuilder().build(data, ModelLodSettings.character);
    clock.stop();
    final info = built.lods!;
    // ignore: avoid_print
    print('HERO ${info.triangles} triangles, errors ${info.errors.map((e) => e.toStringAsFixed(4)).toList()}, '
        '${clock.elapsedMilliseconds} ms');
    expect(info.levelCount, 4);
    expect(info.triangles[1], lessThan(info.triangles[0] * 0.6));
    expect(info.triangles[3], lessThan(info.triangles[0] * 0.1));
    for (final mesh in built.meshes) {
      for (final p in mesh.primitives) {
        expect(p.lods, hasLength(3));
        expect(p.skin, isNotNull, reason: 'the same skinned vertices');
        for (final l in p.lods) {
          for (final i in l.indices) {
            expect(i, lessThan(p.vertexCount));
          }
        }
      }
    }
    expect(built.skins, data.skins);
    expect(built.animations, data.animations);
  });

  test("the rifle's small parts are dropped at its far levels", () async {
    final data = await loadModelData(File(rifle).readAsBytesSync(), name: rifle);
    final built = const MeshoptLodBuilder().build(data, ModelLodSettings.prop);
    var parts = 0, far = 0;
    for (final mesh in built.meshes) {
      for (final p in mesh.primitives) {
        parts++;
        if (!p.lods.last.isEmpty) far++;
      }
    }
    // ignore: avoid_print
    print('RIFLE ${built.lods!.triangles} triangles, $parts parts, $far drawn at the last level');
    expect(far, lessThan(parts), reason: 'its small parts go');
    expect(far, greaterThan(0), reason: 'never all of it');
  });

  test('levels go through cooking and come back', () async {
    expect(LodKit.install(), isTrue);
    final source = File(hero).readAsBytesSync();
    final result = await cookModel(
      source,
      name: hero,
      settings: const ModelImportSettings(lods: ModelLodSettings.character),
      lodBuilder: ModelLodBuilder.installed,
    );
    final read = CookedModel.read(result.bytes);
    expect(read.lods, isNotNull);
    expect(read.meshes.first.primitives.first.lods, hasLength(3));
    // ignore: avoid_print
    print('COOKED ${(result.bytes.length / 1024 / 1024).toStringAsFixed(1)} MB, warnings ${result.warnings}');
  });
}
