#!/usr/bin/env python3
"""Build and install the self-contained SwiftUI app in ~/Applications."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import shutil
import subprocess
import tempfile
from datetime import datetime, timezone
from pathlib import Path

APP_NAME = "Colby GPU Cluster"
BUNDLE_ID = "edu.colby.gpu-cluster.community"
PACKAGE_DIR = Path(__file__).resolve().parent
BAKE = PACKAGE_DIR / "scripts" / "bake_engine.sh"
# What the app last saw of the cluster. The store must hold every model this city needs.
LAST_SNAPSHOT = Path.home() / "Library" / "Caches" / BUNDLE_ID / "last-snapshot.json"
STORE_LIMIT = 60_000_000


def build_icns(png_path: Path, out_dir: Path) -> Path | None:
    """Build an AppIcon.icns from a PNG source, returning None when absent."""
    if not png_path.is_file():
        return None

    iconset_dir = out_dir / "AppIcon.iconset"
    iconset_dir.mkdir(parents=True, exist_ok=True)
    for base_size in (16, 32, 128, 256, 512):
        for suffix, size in (("", base_size), ("@2x", base_size * 2)):
            destination = iconset_dir / f"icon_{base_size}x{base_size}{suffix}.png"
            subprocess.run(
                ["sips", "-z", str(size), str(size), str(png_path), "--out", str(destination)],
                check=True,
                capture_output=True,
            )

    icns_path = out_dir / "AppIcon.icns"
    subprocess.run(
        ["iconutil", "-c", "icns", str(iconset_dir), "-o", str(icns_path)],
        check=True,
        capture_output=True,
    )
    return icns_path


def short_version(package_dir: Path = PACKAGE_DIR) -> str:
    """Return a git-derived marketing version, with a stable fallback."""
    try:
        result = subprocess.run(
            ["git", "rev-list", "--count", "HEAD"],
            cwd=package_dir,
            check=True,
            capture_output=True,
            text=True,
        )
        return f"1.0.{int(result.stdout.strip())}"
    except (OSError, subprocess.SubprocessError, ValueError):
        return "1.0.0"


def build_release(package_dir: Path = PACKAGE_DIR) -> Path:
    # Package.swift says which modules compile per file to bound peak compiler memory. A flag here would reach all of them.
    build = ["swift", "build", "--build-system", "native", "-c", "release", "--jobs", "2",
             "--package-path", str(package_dir)]
    subprocess.run(build, check=True)
    result = subprocess.run(
        [*build, "--show-bin-path"],
        check=True,
        capture_output=True,
        text=True,
    )
    bin_dir = Path(result.stdout.strip())
    binary = bin_dir / "ColbyGPUCluster"
    if not binary.is_file():
        raise FileNotFoundError(f"Swift build did not produce {binary}")
    return binary


def bake_store(binary: Path, bundle: Path, snapshot: Path | None = None) -> None:
    """Bake the engine's models into its resource bundle, from the very binary that will ask for them.

    The binary lists its own models, so the store cannot fall behind the code. Raises when the store
    lacks a model that opening the live city needs.
    """
    source = snapshot or LAST_SNAPSHOT
    # Kept beside the binary: the next bake copies every model that has not changed.
    store = binary.parent / "city.bricks"
    with tempfile.TemporaryDirectory(prefix="colby-gpu-cluster-models-") as temp_dir:
        shipped, live = Path(temp_dir) / "ship.boxes", Path(temp_dir) / "live.boxes"
        scene: list[str] = []
        if source.is_file():
            record = json.loads(source.read_text(encoding="utf-8"))
            plain = Path(temp_dir) / "snapshot.json"
            # The app's own cache wraps the snapshot with its version and source.
            plain.write_text(json.dumps(record.get("snapshot", record)), encoding="utf-8")
            scene = ["--city-scenario", str(plain)]
        elif snapshot is not None:
            raise FileNotFoundError(f"No cluster snapshot at {snapshot}")
        subprocess.run([str(binary), "--engine-models", str(shipped), *scene], check=True)
        lists = [str(shipped)]
        if scene:
            subprocess.run([str(binary), "--engine-live-models", str(live), *scene], check=True)
            lists.append(str(live))
        else:
            print(f"No cluster snapshot at {source}: the first open will build this city's models itself.")
        subprocess.run([str(BAKE), "-o", str(store), *lists], check=True)
        baked = bundle / "Resources" / store.name
        shutil.copy2(store, baked)
        # Read back what will ship, with the names of any missing models on failure.
        subprocess.run([str(BAKE), "--check", "-o", str(baked), *lists], check=True)
    if (size := baked.stat().st_size) > STORE_LIMIT:
        print(f"The model store is {size / 1e6:.1f} MB, over the {STORE_LIMIT / 1e6:.0f} MB it should stay under.")


def survey_ground(binary: Path, snapshot: Path | None = None) -> None:
    """Walk the live city's ground once, so that people are there when the popover first opens.

    The app checks the file against the city it finds and looks again wherever they differ.
    """
    source = snapshot or LAST_SNAPSHOT
    if not source.is_file():
        print(f"No cluster snapshot at {source}: the first open will survey the ground itself.")
        return
    with tempfile.TemporaryDirectory(prefix="colby-gpu-cluster-ground-") as temp_dir:
        record = json.loads(source.read_text(encoding="utf-8"))
        plain = Path(temp_dir) / "snapshot.json"
        plain.write_text(json.dumps(record.get("snapshot", record)), encoding="utf-8")
        subprocess.run([str(binary), "--engine-ground", "--city-scenario", str(plain)], check=True)


def install_app(
    *,
    output_dir: Path | None = None,
    binary: Path | None = None,
    bundle_id: str = BUNDLE_ID,
    snapshot: Path | None = None,
) -> Path:
    output_dir = output_dir or Path.home() / "Applications"
    output_dir.mkdir(parents=True, exist_ok=True)
    if binary is None:
        binary = build_release()
    bake_store(binary, binary.parent / "ColbyGPUCluster_VoxelEngine.bundle", snapshot)
    app_path = output_dir / f"{APP_NAME}.app"

    with tempfile.TemporaryDirectory(prefix="colby-gpu-cluster-") as temp_dir:
        staged_app = Path(temp_dir) / app_path.name
        macos_dir = staged_app / "Contents" / "MacOS"
        resources_dir = staged_app / "Contents" / "Resources"
        macos_dir.mkdir(parents=True)
        resources_dir.mkdir(parents=True)

        executable = macos_dir / APP_NAME
        shutil.copy2(binary, executable)
        executable.chmod(0o755)
        # The app's own resources and the engine's baked models and shaders. A missing one must stop the install.
        for module in ("ColbyGPUCluster", "VoxelEngine"):
            bundle = binary.parent / f"ColbyGPUCluster_{module}.bundle"
            shutil.copytree(bundle, resources_dir / bundle.name)
        (staged_app / "Contents" / "PkgInfo").write_text("APPL????", encoding="ascii")

        version = datetime.now(timezone.utc).strftime("%Y%m%d%H%M")
        icon_path = build_icns(PACKAGE_DIR / "AppIcon.png", Path(temp_dir))
        if icon_path is not None:
            shutil.copy2(icon_path, resources_dir / icon_path.name)
        info = {
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": APP_NAME,
            "CFBundleExecutable": APP_NAME,
            "CFBundleIdentifier": bundle_id,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": APP_NAME,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": short_version(),
            "CFBundleVersion": version,
            "LSApplicationCategoryType": "public.app-category.developer-tools",
            "LSUIElement": True,
            "LSMinimumSystemVersion": "15.0",
            "NSHighResolutionCapable": True,
            "NSPrincipalClass": "NSApplication",
            "NSSupportsAutomaticGraphicsSwitching": True,
        }
        if icon_path is not None:
            info["CFBundleIconFile"] = "AppIcon"
        with (staged_app / "Contents" / "Info.plist").open("wb") as handle:
            plistlib.dump(info, handle, sort_keys=True)

        subprocess.run(
            ["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(staged_app)],
            check=True,
        )
        if app_path.exists():
            shutil.rmtree(app_path)
        shutil.move(staged_app, app_path)
    # With the installed binary: it finds the models that were just baked.
    survey_ground(app_path / "Contents" / "MacOS" / APP_NAME, snapshot)

    return app_path


def main() -> int:
    parser = argparse.ArgumentParser(description=f"Build and install {APP_NAME}")
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--bundle-id", default=BUNDLE_ID)
    parser.add_argument("--binary", type=Path, help="package an existing release binary")
    parser.add_argument("--snapshot", type=Path, help="cluster snapshot whose city must open from the store (default: the last one the app saw)")
    args = parser.parse_args()

    app_path = install_app(
        output_dir=args.output_dir,
        binary=args.binary,
        bundle_id=args.bundle_id,
        snapshot=args.snapshot,
    )
    print(app_path)
    return os.EX_OK


if __name__ == "__main__":
    raise SystemExit(main())
