# VoxelEngine, core: status

Branch `engine-core`, worktree `/tmp/cgc-e-core`. Contract: `Contract.swift`. Memory layout shared with shaders: `Layout.swift`, `Shaders/Layout.h`.

## Works
- World driven only by `SceneChange`: define, put, move, remove, edit, lights, sky, plumes, terrain.
- Kept surface with tile invalidation, movers over kept depth, pan, zoom, damage off the drawing thread. In checks at fit and street, day and night, each equals a fresh redraw exactly.
- Lighting as in the app (sky table identical), lamps as world lights, shadows on buildings as a switch in `Sky`.
- Bake pool, water, volumes and weather run in the frame. `query` (solid, support, pick) answers from the same bricks and rays.

- Live city: bodies that stop join the kept surface in batches, the sky is followed in steps just too small to see, and ink lights only `GroundInk.changed`.
  `refining` means the visible picture is not final; `moving` means something still moves or has yet to join.

## Open
- People as ordinary instances cost too much at fit: 162 walkers take 3 to 4.3 ms of GPU time. The crowd path is meant to replace them.
- A lightning flash does not relight the city: the picture is kept unflashed, and each pixel is lifted when it is shown. Summer-day at fit: 0.98 ms against 8.8 ms for a full relight. It is an approximation: against the full relight, water differs by 5.2 levels on average (40 at most), land by 0.7 (36 at most).
- Fit no longer asks for a sub-pixel brick, and when the wanted set does not fit the pool the smaller models step one coarser together. Measured on `city.bricks` (8,058 models, 130 MB pool, 369,924 brick budget): level 0 of everything is 5,459,728 bricks; after the planner, 362,052 bricks, the 1,008 largest models at level 2 and the rest at level 3, none left at level 5. The brick count alone can still fill the palette or the grid; `fill` is the gate once it lands.
- A heightfield side below z = 0 is rock from the old painter's bands, lit facing up, with one texel of sod at the lip. A closer voxel still wins.
- Ground damage: only instances can be damaged. Ink must be dropped where the ground is no longer the original.
- Crowds are drawn from `CrowdSteps` over the kept picture, with pose sheets, one shared foot shadow and their own picking. `CoreTests` checks that a body hides behind a tower and that a reused row is not blended.
- `Instance.opacity` only switches between shown and hidden.

## Run
Everything heavy goes through `/tmp/cgc-heavy.sh`.
- Build: `swift build --target VoxelEngine --scratch-path /tmp/cgc-e-core-lib --jobs 2`
- Tests: `swift test --filter CoreTests --scratch-path /tmp/cgc-e-core-lib --jobs 2` (13 tests; the first run builds the whole app)
- Pictures and timings without the package: `/tmp/cgc-gpu-proto/engine/build.sh`, then `./tool summer-day winter-night street`.
  `COMPLETE=1` adds water, plumes and storm; `LIVE=1` sends the load of a live city; `CROWD=sheet` runs the crowd experiment; `ONLY=move,pan,edit,zoom,look` picks checks. Pictures land in `out/`.
- Prototype this was ported from: `/tmp/cgc-gpu-proto/surface`.
