#!/usr/bin/env python3
"""Assemble a self-contained macOS app from the pinned workspace modules."""
import argparse
import hashlib
import json
import sys
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

from native_resources import required_resource_bundles

ROOT = Path(__file__).resolve().parents[1]
MODULES = ROOT / "Modules"
STORAGE = MODULES / "storagedaddy"
BROWSER = MODULES / "browserdaddy"
parser = argparse.ArgumentParser()
parser.add_argument("--configuration", choices=["debug", "release"], default="release")
parser.add_argument("--version", default="0.1.0")
parser.add_argument("--build", type=int, default=1)
parser.add_argument("--identity", required=True, help="codesign identity")
parser.add_argument("--ccusage", type=Path, help="ContextDaddy offline usage helper version 20.0.24")
parser.add_argument("--storage-support", type=Path, default=STORAGE / "artifacts")
parser.add_argument("--output", type=Path, required=True, help="New output path ending in .app")
parser.add_argument("--filter-extension", type=Path)
parser.add_argument("--filter-host-profile", type=Path)
parser.add_argument("--host-bundle-id", choices=["com.significanthobbies.daddyrad", "com.significanthobbies.browserdaddy"],
                    default="com.significanthobbies.daddyrad",
                    help="Use the existing BrowserDaddy identity for a signed in-place upgrade of its network filter.")
args = parser.parse_args()
if args.host_bundle_id.endswith(".browserdaddy") and not (args.filter_extension and args.filter_host_profile):
    parser.error("A BrowserDaddy identity upgrade requires the signed filter and its host profile.")
if args.build < 1 or not all(piece.isdigit() for piece in args.version.split(".")):
    parser.error("Supply a numeric version and a positive build number.")
revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()


def run(*cmd, cwd=ROOT):
    return subprocess.run([str(x) for x in cmd], check=True, cwd=cwd)


def copy(source, folder, name=None):
    destination = folder / (name or source.name)
    if source.is_dir():
        run("/usr/bin/ditto", source, destination)
    else:
        shutil.copy2(source, destination)
    return destination


def products(package):
    return Path(subprocess.check_output(["swift", "build", "-c", args.configuration,
                                        "--show-bin-path"], cwd=package, text=True).strip())


output = args.output.absolute()
if output.exists() or output.suffix != ".app":
    raise SystemExit("Choose a new .app output path.")
output.parent.mkdir(parents=True, exist_ok=True)
run("swift", "build", "-c", args.configuration, "--product", "daddyrad")
run("swift", "build", "-c", args.configuration, "--product", "storagedaddy-mcp")
binaries = products(ROOT)

with tempfile.TemporaryDirectory(dir=output.parent) as stage:
    app = Path(stage) / output.name
    contents = app / "Contents"
    macos, resources, helpers, frameworks = [contents / n for n in ["MacOS", "Resources", "Helpers", "Frameworks"]]
    for folder in (macos, resources, helpers, frameworks):
        folder.mkdir(parents=True)
    copy(binaries / "daddyrad", macos)
    for bundle in required_resource_bundles(binaries):
        copy(bundle, resources)
    copy(binaries / "Sparkle.framework", frameworks)
    sys.path.insert(0, str(STORAGE / "scripts"))
    from sparkle_core import sign as sign_sparkle
    sign_sparkle(app, args.identity, timestamp=args.identity != "-")
    helper_candidates = [args.ccusage] if args.ccusage else [
        Path("/Applications/ContextDaddy.app/Contents/Helpers/ccusage"),
        Path.home() / ".local/bin/ccusage", Path("/opt/homebrew/bin/ccusage"), Path("/usr/local/bin/ccusage")]
    usage = next((item for item in helper_candidates if item.is_file()), None)
    # Check the bytes distributed in the verified ContextDaddy release before executing the helper.
    if usage is None or hashlib.sha256(usage.read_bytes()).hexdigest() != "ca6757b97b4fe4f2cdafc12ca4f23f919c61f264bf7fbccdaef872e27fcec8de":
        raise SystemExit("Supply the ccusage helper from the signed ContextDaddy release.")
    if subprocess.check_output([usage, "--version"], text=True, timeout=10).strip() != "ccusage 20.0.24":
        raise SystemExit("Supply the pinned offline helper with --ccusage.")
    copy(usage, helpers, "ccusage")
    copy(binaries / "storagedaddy-mcp", helpers)
    for name, helper, prefix in [("MemoryPackSupport", "memory-pack", "MemoryPack"), ("FinderSearchSupport", "storage-search", "FinderSearch")]:
        folder = args.storage_support / name
        provenance = json.loads((folder / "provenance.json").read_text())
        if hashlib.sha256((folder / helper).read_bytes()).hexdigest() != provenance.get("binarySha256"):
            raise ValueError("Helper digest mismatch: " + helper)
        copy(folder / helper, helpers)
        copy(folder / "THIRD_PARTY_NOTICES.txt", resources, prefix + "-THIRD_PARTY_NOTICES.txt")
        copy(folder / "provenance.json", resources, prefix + "-provenance.json")
    for name in ["StorageDaddy.png", "Welcome.png", "PageDoodles.png", "ClaudeOfficial.png",
                 "ChatGPTOfficial.png", "ProviderIcons-provenance.json", "AppHealth-LICENSE.txt"]:
        copy(STORAGE / "Assets" / name, resources)
    copy(MODULES / "contextdaddy/Assets/AIContext.png", resources)
    for module in MODULES.iterdir():
        if (module / "LICENSE").is_file():
            copy(module / "LICENSE", resources, module.name + "-LICENSE.txt")
    copy(MODULES / "contextdaddy/CONTEXTDADDY_NOTICES.md", resources)
    for path in (MODULES / "performancedaddy").glob("*Notices*"):
        copy(path, resources)
    (resources / "RemoveMacAI-THIRD_PARTY_NOTICES.txt").write_text("\n".join(
        (STORAGE / "Vendor/RemoveMacAI" / name).read_text() for name in ["LICENSE", "THIRD-PARTY-NOTICES.md", "UPSTREAM.md"]))
    copy(ROOT / ".build/checkouts/Sparkle/LICENSE", resources, "Sparkle-LICENSE.txt")
    copy(ROOT / ".build/checkouts/ui-library/THIRD_PARTY_NOTICES.md", resources, "UI-THIRD_PARTY_NOTICES.md")
    iconset = Path(stage) / "daddyrad.iconset"
    run("swift", ROOT / "scripts/make-icon.swift", iconset, ROOT / "Sources/daddyrad/Resources/FieldDoctor.svg")
    run("iconutil", "-c", "icns", iconset, "-o", resources / "daddyrad.icns")
    info = {
        "CFBundleExecutable": "daddyrad", "CFBundleIdentifier": args.host_bundle_id,
        "CFBundleName": "daddyrad", "CFBundleDisplayName": "daddyrad", "CFBundlePackageType": "APPL",
        "DRSourceRevision": revision, "CFBundleShortVersionString": args.version, "CFBundleVersion": str(args.build), "LSMinimumSystemVersion": "15.0",
        "CFBundleIconFile": "daddyrad.icns", "NSPrincipalClass": "NSApplication", "NSHighResolutionCapable": True,
        "LSApplicationCategoryType": "public.app-category.utilities",
        "NSAppleEventsUsageDescription": "Read normal Chrome tabs for tab management you enable.",
        "NSSystemExtensionUsageDescription": "Enable the local site-blocking network filter you select in Browser settings.",
        "CFBundleURLTypes": [{"CFBundleURLName": "Web links", "CFBundleTypeRole": "Viewer", "CFBundleURLSchemes": ["http", "https"]}],
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    for helper in helpers.iterdir():
        run("codesign", "--force", "--options", "runtime", "--sign", args.identity, helper)
    embed = ["python3", BROWSER / "scripts/embed-unified-extensions.py", "--app", app, "--identity", args.identity]
    if args.filter_extension:
        embed.extend(["--filter-extension", args.filter_extension])
    if args.filter_host_profile:
        embed.extend(["--filter-host-profile", args.filter_host_profile])
    run(*embed)
    entitlements = Path(stage) / "host.plist"
    rights = {"com.apple.security.automation.apple-events": True,
              "com.apple.security.application-groups": ["8F7LXHTJZR.com.significanthobbies.browserdaddy"]}
    if args.filter_host_profile:
        rights.update({"com.apple.application-identifier": "8F7LXHTJZR." + args.host_bundle_id,
                       "com.apple.developer.team-identifier": "8F7LXHTJZR",
                       "com.apple.developer.system-extension.install": True,
                       "com.apple.developer.networking.networkextension": ["content-filter-provider-systemextension"]})
    entitlements.write_bytes(plistlib.dumps(rights))
    run("codesign", "--force", "--options", "runtime", "--entitlements", entitlements,
        "--timestamp=none" if args.identity == "-" else "--timestamp", "--sign", args.identity, app)
    run("codesign", "--verify", "--deep", "--strict", app)
    run(helpers / "ccusage", "--version")
    app.rename(output)
print(output)
