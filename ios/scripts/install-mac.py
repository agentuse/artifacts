"""Install a signed Catalyst product and verify the receiving app for live viewer URLs."""

import argparse
import ctypes
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote

SCRIPTS = Path(__file__).resolve().parent
DEST = Path.home() / "Applications/Artifacts.app"
BACKUPS = Path.home() / "Library/Application Support/AgentUse Artifacts/Install Backups.noindex"
REGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


def viewer_links(app):
    """Use the signed host and current entries, so the checks also work on a different tailnet."""
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    signed = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app])
    entitlements = plistlib.loads(signed)
    app_id = entitlements["com.apple.application-identifier"]
    domains = entitlements["com.apple.developer.associated-domains"]
    hosts = [d.split(":", 1)[1].split("?")[0] for d in domains if d.startswith("applinks:")]
    if not app_id.endswith(".io.agentuse.artifacts") or len(hosts) != 1:
        raise ValueError("Expected a signed Artifacts Catalyst build with one viewer domain")
    base = f"https://{hosts[0]}"

    def get(path):
        return json.loads(subprocess.check_output(["curl", "-fsS", "--max-time", "10", base + path]))

    details = get("/.well-known/apple-app-site-association")["applinks"]["details"]
    if not any(app_id in detail["appIDs"] for detail in details):
        raise ValueError(f"{base} does not authorize the signed Artifacts app")
    feed = get("/api/feed?limit=1")
    entries = feed["entries"] or feed["pinned"]
    cards = get("/api/handbacks?all=1")["handbacks"]
    if not entries or not cards:
        raise ValueError("The install check needs an artifact and an Inbox card on the viewer")
    entry = entries[0]
    # The app ignores links with this marker, so the repeated checks don't flip
    # through pages in front of whoever is using it.
    return [f"{link}?install-check" for link in (
        f"{base}/a/{quote(entry['id'], safe='')}",
        f"{base}/p/{quote(entry['projectId'], safe='')}/{quote(entry['slug'], safe='')}",
        f"{base}/inbox/{quote(cards[0]['id'], safe='')}",
    )]


def competing_apps():
    # NSWorkspace omits temporary apps even when Xcode has registered them.
    # Only consider executable copies of this bundle, never system placeholders.
    copies = set()
    with subprocess.Popen([REGISTER, "-dump"], stdout=subprocess.PIPE, text=True, errors="replace") as dump:
        path = None
        for line in dump.stdout:
            if line.startswith("bundle id:"):
                path = None
            elif line.startswith("path:"):
                path = re.sub(r" +\(0x[0-9a-fA-F]+\)$", "", line[5:].strip())
            elif line.startswith("identifier:") and path and line[11:].strip() == "io.agentuse.artifacts":
                app = Path(path).resolve()
                if app != DEST.resolve() and (app / "Contents/MacOS/Artifacts").is_file():
                    copies.add(app)
        if dump.wait() != 0:
            raise RuntimeError("Could not inspect LaunchServices registrations")
    return copies


def exchange(a, b):
    # Both paths are on the same volume. Keep the old bundle intact for rollback.
    libc = ctypes.CDLL(None, use_errno=True)
    rename_swap = 2  # RENAME_SWAP in macOS stdio.h
    if libc.renamex_np(os.fsencode(a), os.fsencode(b), rename_swap) != 0:
        raise OSError(ctypes.get_errno(), "Could not swap the installed app and the staged build")


def verify(probe, links):
    # Registration is asynchronous. Links can pass for a few seconds on the old
    # state, then macOS drops the domain and takes about two minutes to claim it
    # again, so they must hold before the dispatch test below.
    # Keep the browser out of the readiness check.
    deadline = time.monotonic() + 240
    passing_since = None
    while passing_since is None or time.monotonic() - passing_since < 20:
        for url in links:
            result = subprocess.run([probe, url, DEST, "--universal-only"], capture_output=True, text=True)
            if result.returncode == 0:
                continue
            if "-10814" not in result.stderr or time.monotonic() >= deadline:
                raise RuntimeError(f"{url} failed universal-link verification: {result.stderr.strip()}")
            passing_since = None
            break
        else:
            passing_since = passing_since or time.monotonic()
        time.sleep(3)
    # Ordinary dispatch is the actual acceptance test. An old build or browser fails.
    for url in links:
        subprocess.run([probe, url, DEST], check=True)


def install(product, tools):
    if product == DEST.resolve() or DEST.is_symlink():
        raise ValueError("Supply an Xcode build product and a regular installation path")
    for name in ("prepare-mac-install", "verify-mac-link"):
        subprocess.run(["xcrun", "swiftc", SCRIPTS / f"{name}.swift", "-o", tools / name], check=True)
    prepare = tools / "prepare-mac-install"
    DEST.parent.mkdir(exist_ok=True)
    backup = BACKUPS / f"Artifacts-{time.time_ns()}.backup"
    with tempfile.TemporaryDirectory(dir=BACKUPS, prefix="stage-") as stage:
        staged = Path(stage) / "Artifacts.app"
        subprocess.run(["ditto", product, staged], check=True)
        links = viewer_links(staged)
        copies = competing_apps()
        subprocess.run([prepare], check=True)
        replacing = DEST.exists()
        if replacing:
            # The swapped-out bundle must survive cleanup even if rollback fails.
            staged.rename(backup)
            exchange(backup, DEST)
            print(f"Previous bundle saved in {backup}", flush=True)
        else:
            staged.rename(DEST)

    removed = []
    try:
        for path in copies:
            print(f"Unregistering duplicate {path}", flush=True)
            subprocess.run([REGISTER, "-u", path], check=True)
            removed.append(path)
        subprocess.run([REGISTER, "-f", DEST], check=True)
        # A running copy gets macOS to claim the domain again; with none running
        # it once stayed unclaimed past the whole wait. Opens in the background.
        subprocess.run(["open", "-g", DEST], check=True)
        verify(tools / "verify-mac-link", links)
    except BaseException as failure:
        try:
            subprocess.run([prepare], check=True)
            if replacing:
                exchange(backup, DEST)
            else:
                subprocess.run([REGISTER, "-u", DEST], check=False)
                DEST.rename(backup)
            for path in removed:
                if path.exists():
                    subprocess.run([REGISTER, "-f", path], check=True)
            if replacing:
                subprocess.run([REGISTER, "-f", DEST], check=True)
            print("Rolled back the Artifacts installation.", file=sys.stderr)
        except (OSError, subprocess.CalledProcessError) as rollback:
            raise RuntimeError(f"{failure}. Rollback failed: {rollback}. Check {DEST} and {backup}") from failure
        raise
    print(f"Installed and verified {DEST}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("product", type=Path, help="Path to the signed Xcode Artifacts.app product")
    args = parser.parse_args()
    BACKUPS.mkdir(parents=True, exist_ok=True)
    with (BACKUPS / "install.lock").open("a") as lock, tempfile.TemporaryDirectory() as tmp:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        install(args.product.resolve(strict=True), Path(tmp))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(f"Artifacts install failed: {error}")
