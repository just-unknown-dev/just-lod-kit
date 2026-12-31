# Changelog

## 0.1.1-beta.1

Requires just_game_engine ^2.3.0, whose textures can be packed.

### Fixed

- HLOD baking reads models whose textures are packed (`just game cook`).

## 0.1.0-beta.1

### Added

- `MeshoptLodBuilder`: a model's levels of detail on meshoptimizer when it is cooked: each primitive simplified level by level over its own vertices (skinned models keep their skeleton), normals, texture coordinates and skin weights weighed, seams between parts locked, small parts dropped from far levels.
- `LodKit.install` (the builder for cooking tools) and `LodKit.tune` (an engine's renderer for its platform).
- `LodStatsLayer`: the renderer's numbers over the game.
- `LodModule` (`package:just_lod_kit/editor.dart`): installs the builder (Generate LODs in a model's workspace), and the scene's LOD view on the Level Designer's status bar.
- Build HLOD records every cell's hash (`Hlod3DComponent.cellHashes`, light cells with no proxy of their own too), so a streamed level's cells not loaded are drawn by their proxies.
- **HLOD baking**: `HlodBaker` bakes a level's still things (`Graphics3DSceneRenderer.hlodMembers`) into a proxy a cell and a proxy a region: merged in the world, simplified on meshoptimizer (normals, atlas coordinates and vertex colours weigh in; small parts go), each a node of one cooked model with its own atlas — a texture that maps onto its mesh once goes onto it, shrunk (64 pixels in a cell, 32 in a region) by averaging; a plain colour, a palette texture's colour (each face one texel, as low-poly kits colour models) or a repeating texture's average goes into the vertices on a white swatch, the same on every GPU. A cell of a few light pieces (under 2,000 triangles and 8 meshes) gets no proxy of its own, its region's only: instancing already draws them cheaply. Each proxy's screen size is where its simplification error is 2 pixels of a 1080-pixel screen (0.35 at most). `HlodBuild.build` writes the proxies (`assets/hlod/<scene>.hlod.jmodel`) and puts the clusters in the scene's `Hlod3DComponent`, on an "HLOD" entity made for it when there is none. In the editor: Build HLOD on the HLOD card (which tells how many clusters are in use and out of date) and in the LOD menu.
- `LodStatsLayer` shows what occlusion culling drew and hid, and with `LodStatsLayer.showOcclusion` the culler's depth image; the editor's LOD menu turns occlusion culling on and off, shows what it hides (in red) and its depth image.
- `LodKit.tune` sets impostors' size for the platform (a phone's 64 pixels a picture, 2 MB a model; elsewhere 128, 8 MB); `LodStatsLayer` shows the impostors drawn and the batches drawn a piece at a time.
