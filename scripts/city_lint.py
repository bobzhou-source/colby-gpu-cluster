#!/usr/bin/env python3
"""Architecture lint for the city. Counts are ceilings on legacy sites, not targets."""
from collections import Counter
from pathlib import Path
import re
import sys

SOURCES = Path(__file__).resolve().parents[1] / 'Sources' / 'ColbyGPUCluster'
# Keep the default-deny rules active in new files too. Material pigments in
# geometry builders are content, unlike a raw colour selected by site state.
RULES = {
    'duplicate projection': r'\b(?:sortKey|order|depth): [\w.]+\.(?:minX|x) \+ |\b(?:Iso|IsoProjection)\.fz / \(2 \* |\b2 \* Iso\.fy / Iso\.fz|\bsortKey\.map.*clamped',
    'local clock': r'func trigger\w+\(.*Date = (?:Date)?\.now|TimeZone\.current|Calendar\.current|\bsecondsFromGMT\(|\b(?:44\.563|69\.662)\b',
    'local body identifier': r'\blaborBodyBase\b|\bbodyID\s*\?\?|\b(?:id|key):?\s*=?.*(?:0x[12468Dd]000_?0000\b|0x7fff_ff00|2166136261)|\bid: (?:0|\.max), kind: \.(?:kaiju|truck|car)',
    'local lattice': r'\b(?:texelsPer(?:Unit|WorldUnit)|islandTexelsPerUnit|modelTexelsPerWorldUnit)\b|\blet groundTexelsPerWorldUnit|\bspan\s*/\s*58\b',
    'duplicate easing': r'\b(?:cityEase|smoothstep)\b|\bfunc (?:ss|psi|ease|lag)\b|-expm1\(|min\(1, dt /',

    'local economic ladder': r'\b(?:spareAge|verifiedIdle|vacantHours|idleAge)\s*(?:[<>]=?|==)\s*[\d_]+|\b(?:trade|level)\.rawValue\s*[<>]=?\s*\d|\b(?:plot|p)\.mode == \.vacant\s*\?.*(?:dark|board|shutter)',
    'idle as damage': r'\bCityDistrictRungs\.boarded|\bmode == \.vacant && ruin == nil|\bsurfaceWear:.*jobless|\bverifiedIdle\s*[<>]=?\s*\d{2,}',
    'status alphabet': r'\b(?:BadgeKey|stagingBadge|statusGlyph|statusBadge|badgeFactors|badgePitch|forEachPixel|CityTelemetryLocator|telemetryQueueEmote|drawTelemetryLocators)\b|\b0b[01]{5}(?:_[01]{5}){4}\b',
    'host and board telemetry': r'\.node\.hostTelemetry\b|\.(?:memoryTemperatureCelsius|freeMB|configuredMB|loadAverage|bootTime)\b',
    'unregistered signal': r'\benqueueHazardBarricade\b|\bmode == \.vacant && ruin == nil|case \.queue: \[\[\.stanchions|enum UFOBeamTint: UInt32|\bStatusTones\b|reservationStanchions\(red:|\bonlookers\s*=|\bstatusMark\(for:|\bfixtureSeed\(stack\)|draw\(\"antenna|\bskyline\s*=\s*\w+\.utf8|\bstyle\.low\s*\+.*\brng\.next\(',
    'local visual zoom': r'\.rasterStride\s*[<>=!]|\bstreetDetail\b|(?<!\* )\b(?:camera|pass\.camera|field)\.scale\s*[<>]=?\s*[1-9]|\bcameraScale\s*[<>]=?\s*[1-9]|\b(?:plan\.band|request\.key\.band)\s*[!=]=\s*\.(?:province|city|street)\b',
    'retired load and heat rules': r'\b(?:CivicActivity|thermalLure|thermalTemperature|hotTemperatureCelsius)\b|\bClusterPressure\.(?:heat|load|recentDuty)\b|\b(?:powerWattsPerDevice|utilizationPercent)\s*(?:\?\?[^\n)]*\))?\s*/\s*\d',
    'retired population rules': r'\b(?:gpuResidents|nodeResidents|staffShare|memoryLots|staffingCapacity)\b',
    'site fact bypass': r'\.node\.(?:cpu|memoryMB|cpuHardware|jobs|status)\b|\b(?:let|var|func)\s+(?:cpuFraction|ramFraction|vramFraction)\b(?!,)',
    'raw hardware': r'\.(?:utilizationPercent|temperatureCelsius|memoryUsedMiB|memoryTotalMiB|powerDrawWatts|powerLimitWatts|clockMHz|clockMaxMHz|throttleMask|eccUncorrected|fanPercent|memoryUtilPercent|pstate|pcie(?:Gen|Width|TxBps|RxBps)|nvlink(?:Tx|Rx)Bps|fabric(?:Tx|Rx)Bps|duty30m|duty3d|wear24h|thermal30m|faults2d|hwFault)\b|\.(?:cpu|memoryMB)\??\.(?:allocated|total)\b',
    'local threshold': r'\b(?:heat|load|util\w*|busy|temperature\w*|vram\w*|cpuFraction|ramFraction|duty\w*|scale)\s*[<>]=?\s*\d|\bss\([\d.]+,\s*[\d.]+,\s*(?:temp|util|watts|cpu|ram|scale)\w*',
    'local dimensions': r'\bradius:\s*\d|\bExtent\(\s*\d|[*/]\s*58\b|\b(?:let|var)\s+\w*[Tt]exelsPer\w*\s*[:=]',
    'headcount': r'\b(?:let|var)\s+\w*(?:Residents|CrewCap|WorkerCap|CrewCount|WaitingPlaces|PartySize|residents|stations|waitingPlaces)\s*(?::\s*Int\s*)?=\s*[1-9]',
    'status paint': r'\bcase\s+(?:Self\.(?:ownerLamp|indicator|transom|lantern|beacon|fins|door)|\.(?:free|allocated|building|drained)):[^\n]*(?:\b0x[\da-fA-F]{6}|\btint\(\d)|\.(?:busy|partial|idle|drain|unknown|down|failed|allocated|queued|stalled)\s*:\s*(?:0x|Color\(|tint\()|\bStatusTones\(',
}
OWNERS = {
    'CityScape': ('SiteFacts', 'SiteLoad', 'SiteCapacity', 'CityScale', 'CityStateStyle'),
    'CityWorldSimulation': ('ClusterPressure', 'SlotEvidence', 'SiteActivity', 'SlotTelemetry'),
    'CityPixelLighting': ('CityDetail',),
}
LIMITS = {
    'local dimensions': {
        'AgentSystem': 5, 'BaseLayer': 1, 'NavGraph': 4, 'RenderHarness': 2,
        'Renderer': 27, 'Scape': 3, 'SceneView': 2, 'VehicleSystem': 14,
        'VoxelActors': 1, 'VoxelBuildings': 2, 'VoxelCivic': 1, 'VoxelStack': 1,
        'VoxelWorld': 6, 'WeatherFX': 1, 'WorldDirector': 4, 'WorldLayout': 14,
        'WorldSimulation': 12,
    },
    'local threshold': {
        'AgentSystem': 1, 'BaseLayer': 2, 'RenderHarness': 2, 'Renderer': 8,
        'Scape': 5, 'VehicleSystem': 1, 'VoxelBuildings': 1, 'VoxelCivic': 1,
        'VoxelWorld': 2, 'WorldSimulation': 8,
    },
    'raw hardware': {
        'AgentSystem': 1, 'RenderHarness': 2, 'Renderer': 8, 'Scape': 10,
        'SceneView': 2, 'VoxelCivic': 1, 'WorldDirector': 1,
        'WorldSimulation': 14,
    },
}


def inspect_city(path):
    # Top-level declarations are unindented. Nested types stay in their owner.
    exempt = False
    owner = ''
    for line_no, raw in enumerate(path.read_text().splitlines(), 1):
        declaration = re.match(r'^(?:\w+ )*(?:class|struct|enum|extension|actor|protocol) (\w+)', raw)
        if declaration:
            owner = declaration[1]
            exempt = owner in OWNERS.get(path.stem, ())
        if exempt:
            # Even the owner may not encode scheduler state as an alphabet.
            for match in re.finditer(RULES['status alphabet'], raw.partition('//')[0]):
                yield 'status alphabet', line_no, match[0]
            continue
        line = raw.partition('//')[0]
        for name, pattern in RULES.items():
            if (name == 'duplicate easing' and owner == 'Curve'
                    or name == 'local clock' and owner in ('WorldSky', 'CityPalette')):
                continue
            for match in re.finditer(pattern, line):
                yield name, line_no, match[0]


def main():
    errors = 0
    files = sorted(SOURCES.glob('*.swift'))
    clocks = sum(len(re.findall(r'Date\.now|systemUptime|timeIntervalSince\(', p.read_text())) for p in files)
    if len(files) != 24 or clocks > 64:
        print(f'Expected 24 Swift files and at most 64 clock references; got {len(files)} and {clocks}', file=sys.stderr)
        errors += 1
    for path in files:
        if not path.stem.startswith('City'):
            continue
        counts = Counter()
        for rule, line, token in inspect_city(path):
            counts[rule] += 1
            if counts[rule] > LIMITS.get(rule, {}).get(path.stem[4:], 0):
                print(f'{path.name}:{line}: {rule}: {token}; use the shared authority', file=sys.stderr)
                errors += 1
    return int(errors != 0)


if __name__ == '__main__':
    sys.exit(main())
