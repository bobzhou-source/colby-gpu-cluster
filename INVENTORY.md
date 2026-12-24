# What the city shows, and where the engine gets it

Each row is one kind of thing. "Feed" is the function in `CityEngineFeed` (CityWorldLayout.swift).

Status: **sent** = SceneChange carries it. **ink** = Host paints it (ground ink under the light, or tags and sky on top).
**effect** = the engine makes it from `Sky`, water or terrain. **gap** = not there yet, with the reason.

Models: M = one shared model, P = pose model (freed when unused), V = variant model chosen by measured state.
State owner: Snap = snapshot and ledgers (`power.sites`, telemetry, facts), World = `WorldSnapshot`, Clock = `beat` only, Plan = static layout.

## Ground, water, plants
| Kind | Model key | Position | Animated by | Owner | Feed | Status |
|---|---|---|---|---|---|---|
| Hills and cut cliff faces | M `terrain.*` chunk keys | chunk origin | no | Plan | `ground` | sent |
| Street level, river bed, canyon floor | heights 0.5 u | grid | no | Plan | `terrain` | sent |
| Canyon rock courses, sod rim, boulders, conifers, shrubs | terrain heights (the engine lays the rock courses on the steps); M `canyon.boulder.*`; plants are the woodland's `tree.voxel.pine*` and `tree.voxel.shrub.0-2` | ledge | no | Plan | `terrain`, `canyon` | sent; seen in renders |
| Canyon ground colours (moss, grass, gravel, damp) | terrain paint | cell | no | Plan | `terrain` | sent; seen in renders |
| Canyon and river water, foam, shelves, glints | terrain water | cell | Clock | Plan | `terrain` | effect |
| Fields, roads, kerbs, parking marks, hospital apron, river stones, lilies | | | no | Plan | | ink |
| Snow cover, drifts, ploughed lanes, slush | | cell | World | World | | ink (Host paints it again) |
| Snow on models | instance `snow` | | World | World | per instance, not on hills: the engine snows those itself | sent |
| Woodland and river-island trees | M species | planted spot | wind shear | World fixtures | `forest`, `tree` | sent; sway is a gap: no shear in the contract |
| Burnt, bent, felled trees and logs | V `<species>.h.f.c.b`, `log.*` | same | World | World | `tree` | sent |
| Plot trees, succession trees, island trees | M species | plot | as above | Snap | `tree` | sent |
| Boulders, reeds, picnic lantern on the shore | M/V `shore.*` | feature | lamp step | Plan | `waterside` | sent |
| River reed stems | M `shore.reeds.0-2`, shared with the shore | river edge | no | Plan | `reeds` | sent; they do not sway |
| Decals: scorch, blood, moss, gouge, flood | paths | cell | World | World | | gap: Host ink has no decals yet |
| Puddles, ripples, ice, meadow wind, court wind | paths | | Clock | World | | gap: ink or effect, undecided |
| Cloud shadows, shroud, chasm mist | | | wind | World | `sky` | effect for shroud; cloud shadows are a gap |

## GPU plots
| Kind | Model key | Position | Animated by | Owner | Feed | Status |
|---|---|---|---|---|---|---|
| Podium | V `plot.podium.*` + economy | plot corner | no | Snap | `plot` | sent, `flat` |
| Verge of an idle site | V `verge.*` | plot corner | no | Snap (7 d idle) | `verge` | sent |
| Vacant lot (reclaimed) | V `site.vacant.*` ×2 crossfade | plot corner | no | Snap | `plot` | sent |
| Pavilion shell | V `pavilion:*` | building origin | no | Snap | `pavilion` | sent |
| Fittings by age, with the fading next step | V `*:kit:*` | building origin | no | Snap | `pavilion.kit` | sent; the old one-at-a-time admission fade is not kept |
| Rooms and lamps lit | baked into the model id (`~hash`) | | night step | Snap | `engineBoxes(lamps:)` | sent |
| Idle ruin: floor and broken walls | V `ruin.*.floor`, `shell.wall.*` | plan solids | no | Snap | `ruin` | sent, authored |
| Fallout beside a collapse | V `ruin.fallout.*` | kerb | no | Snap | `plot` | sent |
| Fracture lines on the podium | paths | | no | Snap | | gap: ink |
| Storefront boards and light | V `shop.*` | door | no | Snap | `storefront` | sent |
| Radar, cooler rotors, ribbon | M ×1/4/4 | roof sockets | Clock | Snap | `gear`, `smoulder` | sent; rests when unseen |
| Status diode, fan lens | M spark | roof | Clock | Snap | `gear` | sent |
| Release beacon, own pennant | V | roof | Clock | Snap | `gear`, `pennant` | sent |
| Failure beacon, cooling stack, dome arcs | V `roof.service.*`, `roof.cooler` | roof | age | Snap | `mood`, `exhausts` | sent; arcs are a glow plume |
| Scaffold lamp, cables, cradle, pallet, crane | V | plan | lift | Snap | `scaffold`, `cradle` | sent |
| Ruin vent: smoke or small flame | plume | mouth | Clock | Snap | `smoulder` | sent |
| Flues, train pulse, throttle mist, fault arc, burn lamp | plume, spark | roof | Clock | Snap | `exhausts` | sent |
| Measured heat: steam, warm, ember | plume ×3 | chimney | Clock | Snap | `exhausts` | sent |
| Exit puff (pale) and hazard sigh (red) | plume + colour | kerb | age | Snap | `mood` | sent |
| Arrival dust and entrance flare | plume | door | age | Snap | `mood` | sent |
| Fireflies on a wholly free machine | M spark | plot | Clock | Snap | `mood` | sent |
| Searchlights | glow plume | roof | Clock | Snap | `mood` | sent |
| Festival lights | V `festival:*` | plot edge | Clock | Snap | `moving` | sent |
| Stall barrier | V | kerb | blink | Snap | `mood` | sent |
| Conduits between plots | V `cable.*`, one per link | roof to roof, or in a trench | no | Snap, damage from World | `cables` | sent; brightness is conductance, the travelling dots are a gap |

## CPU islands
| Kind | Model key | Animated by | Owner | Feed | Status |
|---|---|---|---|---|---|
| Island body, afloat | V `island.slate.*` | deck pose | Snap + `isles` | `isle` | sent, `flat`; over 20,000 boxes joined |
| Wreck | V `island.crashed.*`, its dark water apart and level (`.pool`) | deck pose | Snap | `isle` | sent; seen in renders |
| Deck tilt | instance `tilt`, true height per part | pose | `isles` | `deck` | sent |
| Halls, silo, landmark | V | pose | Snap | `hall` | sent |
| Status light, pier lens | V `landmark.*`, glow plume | Clock | Snap | `signal` | sent |
| Relic, ruin walls | V | pose | Snap | `isle`, `ruin` | sent |
| Fountain, server rack and LEDs | V, sparks | Clock | Snap | `isle` | sent |
| Overgrowth | V `site.ground.*` | no | Snap | `isle` | sent |
| Pallet, freight lift, deck vents and rotors | V/M | Clock | Snap | `isle`, `rotor` | sent |
| Belt and crates | rope and sparks | Clock | Snap | `belt` | sent |
| Fans, lamps, chimney steam, embers, arcs, lift lamp | M, sparks, plumes | Clock | Snap | `machinery` | sent |
| Snapped fan, roof soot disc, oil slick, foam ring | paths | | Snap | | gap: small screen paint |
| Waterfall | spray plume, downward | Clock | Snap | `isle` | sent; replaces the four-frame sheet |
| Spring at the power tap, crystal glow | motes, sparks | Clock | Snap | `isle`, `crystals` | sent |

## Streets and people's places
| Kind | Feed | Status |
|---|---|---|
| Street lamps, bent or dark ones; arc sparks | `street` | sent, with a spark while a broken lamp arcs |
| Signals, stop signs, furniture (also damaged) | `street` | sent |
| Works gate; its WORKS lettering | `street` | gate sent; lettering is ink |
| Parking lots and garages | `street` | sent |
| Cafés, plaza fountains and carts | `street`, `moving` | sent |
| Clusters of kit around old sites | `street` | sent |
| Camps, tents, shacks, fires; clearing paint | `camps`, `moving` | sent; clearing is ink |
| Hospital, fans, cots, tents, strobes, lights; bay marks | `hospital` | sent; bay marks are ink |
| Bridge deck (with sag), parapets, lamps; approaches | `bridge` | sent; approaches are ink |
| Port quay, moorings, lantern, booth; ripples | `waterside` | sent; ripples are effect |
| Convoy gates and chain, supply boats, gates, tents, crates | `telemetry` | sent |
| Skybridges, trays, walkers inside | `skybridges` | sent |
| Landing pads; apron paint | `pads` | pads sent; apron is ink |
| Emergency compound roof and posts; post lamps | `pads` | sent; the post lamp brightens with the crew's readiness |

## Cast (kept simple: WorldSim will replace it)
| Kind | Feed | Status |
|---|---|---|
| People, dogs, zombies, soldiers | `CityWardrobe`, drawn from WorldSim's crowd rows | sent once as models `crowd.*`; soldiers `crowd.guard.*`, zombies `crowd.sick.*` |
| Stretcher, breath, spores, mutation | | gap: went with the old people when WorldSim's crowd took over |
| Far-away marks for people and cars | | effect: engine detail levels |
| Cars, trucks, ambulances | `vehicles` | sent |
| Ferry, rowboat, ducks; wakes; horn | `vehicles` | sent; wakes are a gap for the water pass |
| Picnic, kite, dog walk, ball, garden | `leisure` | sent |
| Kaiju, beam; golem, meadow, ferns, dust, aura | `giants`, `meadow` | sent; his heart lights the ground, four springs glow; falling leaves, wink hearts and spring rings are gaps |
| UFO, beam, crystal; balloon; meteors | `giants` | sent; balloon pennants fly at a celebration; its confetti is a gap |
| Birds, dragon, motes, scouts, fairy ring, crop circle | `giants` | sent; dragon sunbeams are a gap |
| Cthulhu, limbs, rim, monoliths, mist; Yellow King | `giants` | sent; abyss veil and brine rings are gaps |
| Helicopters, shuttle, slings, ropes, cones; air shadows | `crews` | sent; shadows are engine shadows |
| Cordon walls, towers, floodlights; wrecked cars | `crews` | sent |
| Shots, contacts, parcels, blasts, field fires | `combat`, `moving`; the simulated fight's shots, impacts and dust: `FightEffects` | sent. A tracer shows a shot's first step only, because that is all WorldSim reports |
| Loose pieces of wall | `WallChunks`, six models `crowd.chunk.*` in the wall's colour | sent |

## On top
| Kind | Status |
|---|---|
| Sky, sun, moon, stars, clouds | ink |
| Rain, snowfall, ash, lightning, veil | effect from `Sky` |
| Drifting leaves and pollen | gap |
| Labels, routes, selection, tooltips, freshness | ink; `targets` maps a picked tag to today's hit target |

## Lamps
`lights` is the list from `gatherLights`, in world units, quantised to 1/64. Stationary lamps are gathered again only when a lamp,
signal, building, fire or the hour changes. The fitted view uses a thinner set; the extra street lamps and signals grow in between
1.2 and 3 device pixels per projected unit, so zooming never switches a set.

## Measured (release build, 60 simulated seconds at 12 steps a second, replay equal to a fresh scene in every run)
| Scene | Instances | First scene | Step median / p95 | of which cast |
|---|---|---|---|---|
| Colby, fitted | 9,283 | 280 ms | 0.6 / 5.9 ms | not split out |
| Demo, fitted | 6,943 | 81 ms | 0.7 / 2.8 ms | not split out |
| Live snapshot, all gear turning | 9,310 | 373 ms | 1.4 / 2.2 ms | not split out |
A held frame gives an empty list.
Model lists: `--engine-models OUT.boxes --city-scenario SNAPSHOT.json` (to ship) and `--engine-live-models` (a cold open of that snapshot).
Pulse: `PulseWatch` asks the hub every 30 s while a live city is on screen. People at work use it; zombies, soldiers and crashes reach WorldSim as `held`, `waiting` and `ended`.

## Damage: edit or authored
| Case | How | Why |
|---|---|---|
| Blast bite in a tower | `edit(.sphere)` per breach, on shell and fittings | real hole; given back when the breach heals |
| Top of a tower coming down | `edit(.box)`: core and up to 32 columns, the old cut profile | same silhouette as `jaggedSink` |
| Soot on a tower | V model (16 levels) | paint, not missing voxels; costs up to 5 MB when many towers scorch at once |
| Combat collapse to four walls | authored `ruin` | people walk between exactly these walls; can become an edit once the simulation asks the bricks |
| Free, drained, down, reclaimed machine | authored `ruin`, `site.vacant`, `island.crashed`, relic | designed ruins, driven by scheduler state |
| Decay before collapse | V model (`d<wear>`) | authored weathering |
| Trees burnt, bent, felled | V model | bends, which no edit can do |
| Lamps, furniture, tents bent or charred | V model `*.damage.*` | same |
| Bridge sag | V model | bends |
| Wrecked car | V model `wreck.*` | it is towed and turned; edits are fixed in the world |
| Crater, gouge, scorch on the ground | decals | gap above; terrain has no edits |
Rule: a `put` starts undamaged, so the feed resends an instance's edits after every `put`.

## Truth
`CityEngineFeed.truth` gives WorldSim one machine per host. Site: an outage first (`failed`, `down` -> down; any other -> closed), then what the
host's slots report through `SiteState.Mode`: all unknown -> unknown, any closed -> closed, all vacant -> free, all lit -> busy, else partial.
Residents are whole gigabytes of memory; memory nobody reported is zero people.
With the node pulse (`CityPulse`): at work = measured memory in use; zombies = GB held by `idle` jobs; soldiers = GB waiting for Resources or
Priority; crashes, memory kills, node failures and timeouts burst once. A host without a fresh reading is unknown. Nothing fetches the pulse yet.

## Pose or part
- People: WorldSim's crowd rows, drawn by the engine from one sheet per pose (`CityWardrobe`). A walk is a few whole-texel poses shared by everyone dressed
  alike; dyes tell townspeople apart.
- Giants: parts, because the art is already jointed (kaiju 9, golem 1 or 3) and each part is large.
- Vehicles, boats, aircraft: one model per look.

## Doors opened in other files
- CityRenderer.swift: eleven inline models moved, not copied, into named builders (`worksGate`, `scaffoldLamp`, `freightLift`, `deckVent`, `cordonPole`,
  `supplyBoat`, `wreck`, `compoundAwning`, `compoundColumn`, `cropCircle`, `tractorCrystal`), and one-line `engine*` forwarders.
- CityVoxelCivic.swift: `works`, `signal`, `engineCivicMask`.  CityWeatherFX.swift: `engineSeason`.
- CityBaseLayer.swift: `CanyonArtwork.growths` and `tone(at:)` say what grows and lies on the ledges.
- One keyword each: `courseHeight` (CityVoxelBuildings), `bodyScale` (CityVoxelActors).
