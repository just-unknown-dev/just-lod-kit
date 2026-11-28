# just_lod_kit

Levels of detail for `just_game_engine`'s 3-D models, built on [meshoptimizer](https://github.com/zeux/meshoptimizer) (through `just_meshopt`) when a model is cooked, plus the editor's scene-wide LOD view and a stats overlay.

The engine draws levels of detail on its own: a model cooked with them (its `<model>.jmodel` beside it) is drawn at the level its size on screen picks, cross-fading or popping, fading out when tiny or far, its shadow a level coarser; scattered pieces each at their own level, impostors far off; terrain chunks at the coarsest level within a few pixels; shapes that stay put can be drawn merged (`Graphics3DSceneRenderer.staticBatching`); `Lod3DComponent` tunes one entity, animation LOD included. This kit makes the levels.

## In the editor

```dart
// lib/editor/editor_wiring.dart
import 'package:just_lod_kit/editor.dart';
...
modules: [..., LodModule()],
```

- **Generate LODs** — open a model (its workspace): pick a preset (Character: three levels; Prop: two) or levels of your own (how much of the model each keeps, how far off its shape it may be, below what screen size it is drawn), a cull size, a size below which small parts are dropped, fade or pop; Generate saves the settings beside the model (`<model>.import.json`) and cooks it with its levels. The workspace shows what each level made and previews each.
- **The scene's LOD view** — on the Level Designer's status bar: every model at the level its size picks or at one level forced, each coloured by its level (green, yellow, orange, red, purple: finest first), and the renderer's numbers over the game.
- **Build HLOD** — in the LOD menu, or on the scene's HLOD card: bakes the scene's still things into a proxy for each 32 m cell and each region of 4 × 4 cells (`assets/hlod/<scene>.hlod.jmodel`), kept in the scene's `Hlod3DComponent`. Save the scene after. Move, add or take away something and its cell (and region) is drawn as it is until you build again; the card says how many clusters are out of date.

The app builds meshoptimizer for the editor:

```yaml
hooks:
  user_defines:
    just_meshopt:
      build: true
```

## In the game

```dart
LodKit.tune(engine);          // a phone drops detail sooner, pops rather than fades, smaller impostors
LodStatsLayer.install(engine);  // the renderer's numbers, shown with LodStatsLayer.visible
```

The game reads levels from cooked models: it calls nothing of meshoptimizer.

## How levels are built

Each primitive is simplified level by level (each from the one before), its vertices untouched: a skinned model keeps its skeleton, weights, morphs and clips at every level, and a level is an index buffer over the same vertex buffer. Normals, texture coordinates and skin weights weigh in on what goes first; the seams between a mesh's parts are locked so no gap opens; a part too small to see once a level is drawn is dropped from it (fewer draws). Each level's triangles are reordered for the vertex cache and for less overdraw.

On the shooter's models (Windows): the hero, 52,184 triangles, becomes 26,092 / 10,436 / 3,130 (at most 1.2% off its shape) in about 110 ms; the rifle, 3,030 in 17 parts, becomes 1,138 / 524, its smallest 6 parts dropped at the last level.

## HLOD

Far off, a cell's still things are drawn as one proxy, and a region's as one more, farther still, each cross-faded in as the camera pulls back. A proxy is its members merged in the world and simplified: textures that map onto a mesh once go onto the proxy's atlas, and plain colours go into its vertices, so a low-poly kit's models keep their colours with no texture at all. Members are shapes and models that stay put (no animation, no skin, no body other than a static one), opaque or cut out, no wider than two cells; `Lod3DComponent.hlod = false` leaves one out. Each proxy takes over where its simplification is 2 pixels off its members on a 1080-pixel screen.

HLOD pays where a view takes in much of a level made of many different meshes. On the racing game's Coastline GP (227 Kenney models over ~370 m; Windows, profile build): 197 members baked in 47 ms into 3 cell proxies and 14 region proxies (6,419 triangles). Seen from high above the whole track, 125 draws and 17,254 triangles became 109 and 7,533, 599 instances 195; from the ground along it, about the same (139 draws against 137). The frame took as long either way: that track is light for the GPU, and instancing already draws a kit's repeated pieces in a few calls. At the distances they show, the proxies left 0.03% of the pixels visibly different.

## Licence

BSD 3-clause. meshoptimizer is MIT-licensed (see `just_meshopt`).
