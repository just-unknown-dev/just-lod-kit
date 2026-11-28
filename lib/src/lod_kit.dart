import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_meshopt/just_meshopt.dart';

import 'meshopt_lod_builder.dart';

/// Levels of detail for 3-D models.
///
/// - [install] gives tools that cook models (the editor's model workspace)
///   meshoptimizer to build levels with: a model's import settings name its
///   levels (`ModelImportSettings.lods`), and its cooked copy carries them.
///   The game reads them from the cooked copy: it needs neither this kit's
///   native library nor [install].
/// - [tune] sets an engine's renderer for its platform: a phone drops detail
///   sooner, skips the shadows of what is small, and pops rather than fades.
abstract final class LodKit {
  /// Installs meshoptimizer as what cooking builds levels of detail with
  /// ([ModelLodBuilder.installed]); false when the native library is not
  /// in this build ([MeshOpt.check] says why).
  static bool install() {
    if (!MeshOpt.isAvailable) return false;
    ModelLodBuilder.installed = const MeshoptLodBuilder();
    return true;
  }

  /// Sets [engine]'s renderer's levels of detail for the platform it runs
  /// on ([platform]: the one it runs on): a phone's bias 0.7 (each level
  /// sooner), shadows from 2% of the screen up, models culled below 0.4%,
  /// cross-fades off (the second draw a fade costs) and impostors of 64
  /// pixels a picture (2 MB a model); elsewhere bias 1, shadows from 1%,
  /// culled below 0.2%, cross-fades on, impostors of 128 pixels (8 MB).
  static void tune(Engine engine, {TargetPlatform? platform}) {
    final graphics = engine.graphics3D;
    if (graphics == null || !graphics.isStarted) return;
    final p = platform ?? defaultTargetPlatform;
    final phone = !kIsWeb && (p == TargetPlatform.android || p == TargetPlatform.iOS);
    graphics.renderer.lod
      ..bias = phone ? 0.7 : 1
      ..shadowScreenSize = phone ? 0.02 : 0.01
      ..cullScreenSize = phone ? 0.004 : 0.002
      ..crossFade = !phone;
    graphics.renderer.impostorSettings = phone
        ? ImpostorSettings.phone
        : ImpostorSettings.desktop;
  }
}
