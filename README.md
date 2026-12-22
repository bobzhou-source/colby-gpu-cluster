# Colby GPU Cluster

A native macOS menu-bar app that shows what the Colby HPC GPU partition is doing
right now — which nodes are free, what is running, and what is queued — as an
isometric city you can pan, zoom, and click.

It exists so Colby students and researchers stop SSH-polling the login node just
to find out whether a GPU is free. It is a single Swift package with no
third-party dependencies, no Python, and no required background service.

<!-- Screenshots -->

## Screenshots

One building per GPU plot, coloured by what the scheduler says it is doing —
allocated, free, unavailable, or unknown. Click a plot to inspect it.

![The city: every GPU plot in the province, coloured by scheduler state](docs/screenshots/cluster-city.png)

![The node inspector for one plot: free GPUs, running jobs, and their elapsed and wall-clock limits](docs/screenshots/node-inspector.png)

![The menu bar panel: free and allocated GPU counts, the city, and the entrance queue](docs/screenshots/menu-bar-panel.png)

![The entrance queue: pending jobs and the scheduler's reason for each](docs/screenshots/entrance-queue.png)

![Settings → Connection: choose a status page URL or SSH](docs/screenshots/settings-connection.png)

_Captured from the `demo-status.json` fixture shipped in the tests, with the
System theme._

<!-- /Screenshots -->

## Install

### From a release

1. Download the release `.zip` from
   [Releases](https://github.com/bobzhou-source/colby-gpu-cluster/releases/latest)
   and unzip it.
2. Move `Colby GPU Cluster.app` to `/Applications` (or `~/Applications`).
3. Launch it. It lives in the menu bar, not the Dock.

The app is ad-hoc signed but not notarized, so the first launch is blocked by
Gatekeeper. Either **right-click the app → Open → Open**, or drop the
quarantine flag yourself:

```bash
xattr -dr com.apple.quarantine "/Applications/Colby GPU Cluster.app"
```

It works out of the box: the default data source is Colby HPC's public GPU
status page, which needs no SSH login. See [Data sources](#data-sources).

### From source

Requires macOS 15 or newer and a Swift 6 toolchain (Xcode 16 or the matching
command-line tools).

```bash
git clone https://github.com/bobzhou-source/colby-gpu-cluster.git
cd colby-gpu-cluster
swift build
swift run ColbyGPUCluster --preview   # opens the panel in a normal window
swift test                             # fast model, layout and presentation checks
```

To build a real `.app` bundle in `~/Applications`:

```bash
python3 install_app.py
```

`install_app.py` is a small stdlib-only helper: it builds an optimized release
one Swift file at a time per compiler job to limit peak memory,
bakes the city's voxel models so the first picture is sharp at once (it stops if
a model of the cluster you last saw is missing; `--snapshot` picks another one),
stages a bundle with the icon, ad-hoc signs it, and installs it. It never
launches the app and only writes to the output directory you give it
(`--output-dir`, default `~/Applications`).

## Data sources

Out of the box the app reads Colby HPC's public GPU page,
<https://hpc.colby.edu/public/gpu.html>, so it needs no configuration, no
cluster account, and makes no SSH connection. **Settings → Connection** can
switch to another source:

| Source | What it needs | Poll floor | Notes |
|---|---|---|---|
| **Status page URL** (default) | Colby's public HTML page, or any URL serving `colby-gpu-status/1` JSON | 30 s | No SSH login, no cluster account, no key. |
| **Local snapshot file** | An existing harness `colby-gpu-status/1` file | 30 s | No app-initiated SSH or network requests. |
| **SSH** | A login node you can already reach with `ssh` | 60 s | Runs SLURM commands over SSH. Ask the HPC admin before polling the login node. |
| **Local hub** | A running `mleh-hub` on this Mac | 30 s | Streams snapshots over a local Unix socket. SSH and the public page are optional fallbacks. |

The picker selects a source explicitly. A missing status page or local
snapshot file does not switch you to SSH. All four sources feed the same city
view.

In SSH and Local hub modes, **Fall back to Colby’s public status page** is off
by default. Enable it to show public GPU counts when the configured transports
are unavailable. The public fallback does not show jobs or queue data.

### Colby's public page

Colby HPC publishes `gpu.html`, refreshed every minute, with one row per GPU
node: its scheduler state and its `TYPE:COUNT` total and allocated GPUs. The
app reads that table directly, so plot colours and free/total counts match
what the scheduler reports. The page lists no jobs, queue, or reservations, so
the entrance queue and per-node job lists stay empty in this mode. The JSON
feed below carries all of them.

### Status page

An HPC admin can publish the richer JSON feed with the script in
[`publisher/`](publisher/README.md). It reads `sinfo` and `squeue`, adds
optional `scontrol` and `sacct` details, then atomically writes `status.json`.
Point the app at that URL. Accounting history supplies verified idle time without implying structural damage.

The copy-ready `sinfo` command in a node's inspector is SSH-only. Status pages
and SSH can also show an optional local telemetry file you choose.

### Local snapshot file

Choose **Local snapshot file** in **Settings → Connection**. The default path
is `~/.local/state/ml-experiment-harness/cluster-status.json`; set a different
path to read a different snapshot. The app does not run the harness or produce
this file. When the snapshot includes them, the menu summarizes harness leases
and the node inspector shows CPU/RAM allocation and GPU measurements.
On either host type, optional Slurm readings show load average, OS free
memory, configured memory and boot time. Board draw is distinct from the
power limit. A missing memory temperature is never inferred from the GPU core. Depending
on the snapshot, jobs may be limited to the harness user's jobs or the queue
may not have been observed at all. Incomplete snapshots are labelled partial.

### Local hub

Choose **Local hub** in **Settings → Connection** to read snapshots from an
already-running `mleh-hub`. The app does not start the hub. The default socket
is `~/Library/Caches/ml-experiment-harness/mleh.sock`. Set **Hub socket path**
to override it or clear the field to restore the default. With automatic
refresh on, the hub streams updates without the app polling the login node.

If the hub is unavailable, the app tries **Fallback SSH host** if set, then
the public page if enabled. The panel and Settings show which transport is
actually in use. In **SSH** mode, **Prefer local hub** is on by default: the app
tries the socket first, then the configured SSH host if needed. Turn it off to
use SSH directly.

The hub can include cached GPU readings. As in SSH mode, an optional local
telemetry file can provide a newer sample.

The **Router** view also reads this socket; see
[What you are looking at](#what-you-are-looking-at).

### SSH

The SSH source runs both scheduler queries in a single SSH call:

```bash
sinfo -p gpu -N -h --Format='NodeHost:|,StateCompact:|,Gres:|,GresUsed:|,CPUsState:|,Memory:|,AllocMem:'
squeue -p gpu -h -o '%i|%u|%j|%T|%M|%l|%b|%N|%R'
```

The node HUD shows scheduler CPU and host RAM allocation. The same SSH call
can also read up to 256 KiB of the harness’s existing login-node GPU telemetry
cache. It does not start collection. If you also configure a local telemetry
file, the app shows whichever has the newer sample.

By default the app reuses the shared SSH master at `~/.ssh/cm-%r@%h:%p` and
leaves it running when you quit. Enable **Use an app-private SSH connection**
to isolate the app's session under `~/Library/Caches/colby-gpu/` and close
that session on quit. The app never closes the shared master.

### Refresh and backoff

Automatic refresh uses a 30-second minimum for pages, files, and the hub
setting, with a 60-second default. The hub streams updates while connected;
direct and fallback SSH polling are always at least 60 seconds apart.
Failures double the polling delay up to 15 minutes. When the network becomes
available again, the app retries the network source without waiting out the
backoff. After wake it waits four seconds before its first automatic refresh.
The refresh button can read on demand.

The last complete successful snapshot is cached locally. It appears as
**last known** while the app refreshes and if the source is unavailable.
Its age is measured from the snapshot's timestamp, not from when it was
restored, and it is only shown for the source that produced it.

### Privacy

- The app only reads. It never submits jobs, never writes to the cluster, and
  has no telemetry or analytics of its own.
- **Status page mode** makes exactly one HTTPS request per poll to the URL you
  configured. No SSH connection is made at all.
- **Local snapshot mode** only reads the configured file. It does not launch
  the harness, SSH, or collection.
- **Local hub mode** connects only to the configured Unix socket unless an
  SSH host or public-page fallback is configured.
- **SSH mode** uses your SSH configuration and keys as-is; the app does not
  store credentials. If enabled, the public-page fallback contacts Colby’s
  public page only after the preferred transports fail.
- The optional **Telemetry** file for status page, local hub, and SSH modes
  is local and read-only. Local snapshot mode uses only telemetry already
  present in the snapshot.

## What you are looking at

The menu bar shows `free/total` GPU units, not nodes. `total` counts every
recognized resource (including MIG slices); `free` comes from the scheduler's
allocation counts. If a refresh fails after a successful one, the last-good data
stays visible and is labelled **last known**.

GPUs with unreported allocation counts are not counted as free.

The map moves between **province**, **city**, and **street** zoom bands. Drag to
pan; scroll, pinch, or use the bottom-left controls to zoom. At city or street
zoom, click a plot to open its inspector and double-click to focus it. **Nodes**
lists GPU and CPU nodes separately; choose a node to focus its plot. **Queue**
shows separate GPU and CPU waiting lists. Look along the requested host or
GPU tier for targeted traffic, at the Works Gate for unrestricted GPUs and
at the pier for CPU work. Tier and partition queues stage at the eligible
node expected to free up first. Up to three boats wait at each island;
the pier marker reads **4+** for a deeper queue. A sedan needs one GPU; a larger rig needs multiple
bays. When the first request needs more GPUs than are free, the queue and
node inspector show the request and available capacity together. Your own
slot carries a gold pennant when your cluster username is set.

The city opens in **Live**. Use the scene menu to preview events, queue
traffic or vacant sites without changing your data source. Choose **Live**
to return to the current cluster.

Hover or select a plot to compare memory used and available, active crew,
occupied rooms and jobs waiting here. Packing crates mark work due to end
within 30 minutes or a queue preparing to board. A time limit or start
estimate is not a guarantee of availability. Cyan tickets mark queues. Broken indigo rails announce
upcoming reservations; solid rails mark active ones. Open the book button
for a guide to the buildings, crews and equipment. Name tags identify sites only; hover for exact readings. A rolling fog bank means the feed
has gone stale, not that the valley lost power.

Barricades mark a quarantine or work finishing under drain. Boarded
windows mark a drained block. A broken roof signals a more serious
outage. Hover over a plot to see the scheduler and telemetry behind it.

**Router** asks the local hub's Smart Router where a job would finish first.
Set the question on six dials (VRAM, run time, GPU count, role, host RAM, and
whether the job can checkpoint); drag a dial or click a detent. The answer is
drawn as a race on one time axis, a lane per GPU tier: hatching is the modeled
wait with a whisker for its uncertainty, the solid block is the compute time at
that tier's speed, and a thin bar under its end is the router's penalty, which
ranks the tier without moving its finish. A vertical line marks the finish of
the tier ranked first. A bracket joins the tiers a hedged acquire races; a flag
marks the one that starts first and keeps the lease, and a tier held by quota
stands outside the bracket. A green frame is an idle gap on a node before a
queued peer starts (dashed when only a checkpointed slice fits). The line under
the plate sums up the lane under the pointer; click a lane, or that line, to
pin it and open the figures behind its estimate. The matching
`ml-experiment lease acquire` command is offered to copy; the view never
acquires a lease itself. **Ledger** opens the router's calibration and the
harness's retained leases, agents, and claims.

On the **Diorama**, the same answer is staked out on the map: a dashed boundary
and a numbered pennant on the top three tiers. The chip at the top right shows
the question and the pick, opens the Router, and its glyph hides the overlay.
Both need the **Local hub** source (or SSH with **Prefer local hub**), and read
the socket only while the answer is on screen.

Low brick and slate buildings in the **Works Quarter** represent CPU-only
nodes from the hub or SSH. The island's size reflects capacity; its height
reflects memory in use. The inspector lists scheduler counts. Older feeds
and the public GPU page omit the quarter. Neither CPU capacity nor CPU jobs
change the GPU figures in the menu bar.

Operational state is part of the architecture:

- **Allocated** — memory fills rooms as commuters arrive. Compute activity
  sets their pace, not their number. At dusk, occupied rooms light up in warm
  clusters. A stall dims them without evicting their workers. The wall-clock
  limit distinguishes short workshops from long-running towers. Distributed
  jobs get a glazed skybridge below the eaves where two facades face each
  other across a clear street.
- **Free** — GPU workshops keep their roofs and idle CPU islands dock level.
  An empty shift never wrecks a building. Streets and lamps age separately. Traffic avoids
  reclaimed local spurs but can still cross the district on through-roads.
- **Unavailable** — broken roofs, exposed timbers, shuttered windows and rubble
  mark drained or down GPU blocks. The inspector keeps the scheduler's own label.
- **Unknown** — desaturated, veiled buildings.

A confirmed finish that empties a host brings one meteor per job, even
across multiple GPUs. A queued handoff brings a supply flatbed, builders
and a Sky-Dragon flyover. Otherwise a small outbreak clears on its own
and the vacant site ages with verified idle time. Failures, timeouts and
out-of-memory deaths bring a larger horde; cancellations leave quietly.
Maintenance and reservations get a clean cordon, not an outbreak.
A dead node opens the Yellow King's theater on its ruined plaza. Two dead nodes bring
twin moons and black stars. The Moss Golem walks in to restore recovering
blocks and shelters residents from nearby threats. When CPU islands draw
power, look for green ripples on the water below them and in the Golem's
clearing. The disconnected shroud hides this signal.

On the CPU islands, a red water bomber attacks fires from above. The
olive helicopter lowers a squad onto the deck, lights the scene and
retrieves the team after decontamination. Both return to the depot.
Watch the walls and roofs: the infected can climb and leap, tackle
runners or tumble off the island into the water. Squads advance around
cover and back away from swarms. Spores spread from the infected. Watch
for the cyan spray: the perimeter comes down after the last infected
falls and the crew clears the remaining spores.
Demo Cycle and the zombie showcase include a practice response; the
live city only dispatches in response to cluster events.

At 78°C or sustained peak power the thermal beast looks for a clear approach
to the hot tower. Pedestrians run for cover as its spines light up. The
blast leaves a breach in the wall. Fire spreads until it runs out of fuel
or water puts it out. Firefighters follow the fire front and retreat
from the heat. Water keeps flying after a hose shuts off, and a roof
can catch a drop meant for the street. A burning or ruined substation can darken
the block, and rubble can force traffic to detour.
A tow truck carries each wreck back to the depot. An amber utility van can
signal sustained low GPU use or a repair visit. Its two workers clear debris
before rebuilding a damaged wall behind scaffolding. At 90% GPU occupancy
the abyss stirs with three jobs waiting; at four, look beyond the rocky rim
for Cthulhu and watch the riverbank for a surge and infected civilians.
The saucer visits mapped, live harness leases.

Allocation is not compute utilization: a fully allocated node can still report
0% GPU activity. The inspector separates the two, and missing readings stay
unknown rather than becoming zero.

The city soundscape follows the camera. Zoom in to hear traffic, machinery and
local responders, or zoom out to hear the weather over the whole city. Mute
the scene with its speaker button or adjust the volume in Settings.

Where the publisher supplies device-level evidence, the inspector also shows
GPU applications, interconnects, throttle causes and hardware faults. Long
runs change the buildings, freight traffic and surrounding infrastructure.
An overloaded shift can send workers to the hospital; a long stretch without
work changes the campgrounds instead.

Settings also manages theme, day/night preview, start-at-login, and refresh
cadence. Set **Cluster username**
in Advanced to highlight your running and pending jobs. Leave it blank to use
the username from your SSH config.

## Repository layout

```
Sources/ColbyGPUCluster/    the app: data sources, SLURM parsing, city renderer
Tests/ColbyGPUClusterTests/ unit tests, including the status-feed contract fixture
publisher/                  dependency-free status.json publisher for the admin
install_app.py              build + install the .app bundle
```

## Offline visual verification

Render the city from a bundled synthetic snapshot without touching any data
source. If you copy the command-line executable out of the build directory,
keep `ColbyGPUCluster_ColbyGPUCluster.bundle` beside it. The app installer
includes these scenarios automatically.

```bash
swift build
.build/debug/ColbyGPUCluster --render-city /tmp/colby-drained.png \
  --city-scenario drained --city-size 460x420 --city-scale 2 \
  --city-zoom 16 --city-focus n1 --city-t 0.55 --city-date 1788998400
```

The `allocated`, `free`, `drained`, and `unknown` scenarios hold the featured
`n1` plot's footprint and the surrounding atlas constant. Use `--city-t 0.95` for
night. Character close-ups use `--city-focus-kaiju`, `--city-focus-titan`,
`--city-focus-ufo`, or `--city-focus-balloon` instead of `--city-focus n1`.
Use `--city-focus-agent corgi-0` (or `courier-0`, `worker-0`, `scholar-0`)
with `--city-camera-scale 8` for a street-level portrait.
You can also follow the first visible resident in a particular state, for
example `--city-scenario incidents --city-weather storm --city-t 0.98
--city-focus-agent carcosaTrance`.

Use `--city-scenario colby` for Colby's topology or `--city-scenario civic`
for the GPU atlas plus the Works Quarter fixture. To repeat a shot, use
`--city-camera-scale` for a fixed scale and `--city-center x,y[,z]` to center
on a world coordinate, or `--city-focus n15` to center on a node. The default
animation date is fixed; `--city-date` takes Unix seconds.
Use `--city-day-of-year 351` for December or `--city-day-of-year 196` for July.
A local ClusterSnapshot JSON path also works as the `--city-scenario` value.

Use `--city-focus-live hospital` or `--city-focus-live ambulance` to follow
medical activity. To hear the eight camera and weather presets without
opening the app or selecting an output device, run:

```bash
.build/debug/ColbyGPUCluster --render-audio --audio-out /tmp/cgc-sound-qa
```

Each stereo WAV has a JSON report; `index.json` lists any failed checks.
Use `--audio-regime street-busy-day --duration 8` to render a single clip.

Run `--replay-corpus DIR --replay-out /tmp/city-replay --city-scale 1` to
check movement, collisions, island power and night exposure while rendering
one PNG per snapshot and season. DIR contains `snapshots/` and a
`manifest.json` with `snapshots` (filenames), `dates_to_test` (objects with
`label`, `dayOfYear` and `dayFraction`), and optional `transitions` (ordered
lists of filenames). Adjacent numbered a/b pairs replay together by default.

`--city-scenario vacant` opens the Colby map with simulated last-job end
times on four idle hosts. An hour of verified vacancy costs half the lights and
street trade. At six hours the shutters close, then at a day fences and plywood
appear. At three days the dark buildings are covered in ivy but still standing.
Spare floors age separately from occupied floors. New work brings a crew and
lights return over 48 seconds. Unknown or reserved time is not vacancy.
`--city-scenario decay` releases a GPU on each successive observation,
showing the four trading levels beside active and drained sites. `--city-scenario
canyon` uses the same accelerated idle clock in the Works Quarter. Use
`--city-scenario shift --city-focus n15 --city-t 0.95` to compare a stalled
device, light work and heavy work on the same four-GPU host. For a
traffic close-up use `--city-focus-traffic bridge --city-arrivals n16
--city-preroll 6` with the Colby scenario. Pre-roll advances the offline
simulation in seconds before taking the picture. `--city-focus-agent hoist`
follows a visible construction worker riding the lift.

Use `--city-scenario incidents --city-identity qzhou29` to compare a draining
node finishing work (`n7`), an empty drained node (`n8`), and a down node
(`n2`). The same fixture has a distributed job on `n1` and `n10` with
15 minutes left. `--city-arrivals n16` replays a shift change mid-commute;
`--city-focus-port` centers the camera between the quay and the berth.

Try `--city-scenario avenue --city-identity qzhou29 --city-focus n15` for
targeted traffic and a change in memory use. Add `--city-queue-hud n15` for
the full-node wait readout. Compare `handoff` and `outbreak` (or `meteor` for both)
at `--city-focus n7 --city-preroll 0.1 --city-speed 5` to replay a finish.
`lifecycle` shows an unqueued completion through accelerated idle decay;
`maintenance` shows a reserved block beside GPU and island queues.
`stage` and `rebirth` show the same site before and after recovery; add
`--city-focus-titan` to follow the walk. `lease`, `backlog` and `shroud`
replay an active lease, a saturated cluster and a disconnected feed.
`--city-speed` advances simulation time without changing the video frame rate.

Record the same view as H.264 with the simulation advancing exactly one
frame interval at a time. `--city-t-end` animates the day fraction, and
`--city-night-weather` switches weather as the sun's shadows fade out:

```bash
.build/release/ColbyGPUCluster --record-video /tmp/dusk.mp4 --duration 4 --fps 15 \
  --city-size 1280x720 --city-scale 1 --city-scenario incidents --city-focus n2 \
  --city-camera-scale 4 --city-t 0.65 --city-t-end 0.9 --city-weather clear --city-night-weather rain
```

The voxel renderer sculpts the campus buildings, island crags,
trees, walkers, corgis and both guardians. Try `--city-scenario full` to
wake the stone guardian, or `--city-identity avery --city-t 0.95` to see
the demo's own-job lights. `--city-weather auto` derives weather from the fixture;
`clear`, `active`, `rain`, `storm`, and `lightning` override it without changing
the jobs. `--bench-frames N` reports median, p95, and maximum frame costs for
the live overlay during a pan and a separate ground-plate raster.

For a live thermal strike, use `--city-scenario thermal --city-date 1788998384
--city-focus-kaiju --city-camera-scale 6`. The beast only fires when the hot
block has a clear approach and an unobstructed line to an upper wall.
To frame another encounter, add `--city-fantasy cthulhu --city-focus-fantasy
--city-camera-scale 6`. For a storm overview, use `--city-scenario colby
--city-weather storm --city-drain n8 --city-fantasy eldritch --city-t 0.95`.
For a clear day, use `--city-healthy --city-weather clear --city-fantasy dragon`.

Use `--city-scenario outbreak --city-preroll 5 --city-focus-live fireHeli`
to frame a water drop, or `--city-preroll 7 --city-focus-live milHeli`
on the same scenario to see the squad at work. For video, add
`--city-sweep-to milHeli` to pull back, pan from the starting focus and
zoom in over the island.

### Frame-cost benchmark

Measure Release frame cost on fixed scenarios, each in a fresh process:

```bash
swift build -c release
scripts/city_bench.sh /tmp/city-bench 30
```

Each scenario (`colby-full-day`, `colby-full-night`, `demo-full-day`,
`street-day`, `street-night`, `street-storm`, `street-incident`, `pan-sweep-night`) writes
`<scenario>.json` with the cold first frame, mean, p50 and p95 of the
steady frames, a per-phase breakdown and voxel cache misses per frame, plus
the cold and last frames as PNGs. `sim-tick` times 120 simulation ticks on
the Colby and demo worlds and reports their grid dimensions.
Use `sim-tick-outbreak` to measure both worlds during combat with 256 parcels in flight. `worldStepP95Ms`
measures the fixed-step simulation on frames that actually step the world.
Fire stops in the tour include `phaseP95Ms` for each rendering phase.
To run one scenario, use
`.build/release/ColbyGPUCluster --bench-city street-night --bench-out /tmp/city-bench --bench-frames 30`.

`--bench-city tour --bench-out /tmp/city-tour` replays scheduler changes, then
visits incidents at three zoom levels. Inspect `tour.json` and the numbered
PNGs. Exit status 2 means a scene or frame-budget check failed. To follow
real events instead, launch with `--city-tour /tmp/live-tour` and keep the
live city visible. The camera visits a new point every eight seconds and
records PNGs and `tour.jsonl` in that folder.

## Data contract

Any status page must return `colby-gpu-status/1`:

```json
{
  "schema": "colby-gpu-status/1",
  "cluster": "Colby HPC",
  "generated_at": "2026-10-05T14:30:00-04:00",
  "topology_fingerprint": "sha256-of-normalized-node-gres-and-partitions",
  "nodes": [
    {"name": "n1", "state": "mixed", "partitions": ["gpu"], "gpu_type": "A100",
     "gpus_total": 1, "gpus_used": 1,
     "gpus": [{"type": "A100", "total": 1, "used": 1},
              {"type": "1g.20gb", "total": 4, "used": 2}],
     "cpus_total": 64, "cpus_alloc": 16,
     "mem_total_mb": 750000, "mem_alloc_mb": 128000, "reason": null}
  ],
  "jobs": [
    {"id": "17251", "user": "alice", "name": "protein-fold-sweep",
     "state": "RUNNING", "partition": "gpu", "nodes": ["n1"], "gpus": 1,
     "elapsed_s": 52400, "time_limit_s": 86400,
     "start_time": "2026-10-04T23:57:00-04:00", "reason": null},
    {"id": "17252", "user": "alice", "name": "forecast",
     "state": "PENDING", "partition": "gpu", "nodes": [], "gpus": 4,
     "gres": "gpu:H200:4", "requested_nodes": 1, "req_nodes": ["n15"],
     "sched_nodes": ["n15"], "submit_time": "2026-10-05T14:10:00-04:00",
     "start_estimate": "2026-10-15T14:00:00-04:00", "reason": "Resources"}
  ],
  "reservations": [
    {"name": "maint", "nodes": ["n15"], "start": "2026-10-05T13:10:00-04:00",
     "end": "2026-10-15T14:00:00-04:00", "users": ["admin"]}
  ]
}
```

Unknown fields are ignored and missing optional fields are tolerated, so the
publisher can add fields without breaking older app builds.
`nodes[].gpus` preserves each GPU/MIG GRES type. Legacy `gpu_type` and
`gpus_total`/`gpus_used` describe only the primary full-GPU type on mixed
nodes; MIG-only nodes use their primary slice. Untyped GRES uses `type: null`
in the publisher and displays as “GPU”. The fingerprint changes with node
names, GRES totals, or partitions, not with allocation/usage.

Hub feeds may also include `cpu_nodes` and `cpu_jobs`. The GPU-bearing `nodes`
and GPU queue remain separate. Older feeds without these arrays still work.

## License

MIT — see [LICENSE](LICENSE).
