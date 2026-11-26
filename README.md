# daddyrad for Mac

daddyrad brings StorageDaddy, PerformanceDaddy, ContextDaddy and BrowserDaddy into one native macOS window. Open **Mac overview** to check disk capacity, find measured cleanup candidates or investigate resource pressure. Expand a workspace in the sidebar or search for a tool by name. Removal and recovery use the StorageDaddy review workflow.

## Build and run

On a Mac with macOS 15 or later and a Swift 6 toolchain, check out the pinned source modules and run the native tests.

```sh
git submodule update --init --recursive
swift test
```

Packaging needs Xcode command-line tools, Rust for the two storage helpers and the ccusage 20.0.24 executable distributed with ContextDaddy. Use `--ccusage /path/to/ccusage` to supply it explicitly. Generate the helper bundles from the pinned source before assembling the app.

```sh
python3 Modules/storagedaddy/scripts/prepare-memory-pack.py --source Modules/storagedaddy/Vendor/MemoryPack --build
python3 Modules/storagedaddy/scripts/prepare-finder-search.py --build
python3 scripts/package.py --identity "$SIGNING_IDENTITY" --output dist/daddyrad.app
open dist/daddyrad.app
```

The Browser workspace offers to import a previous BrowserDaddy archive or start a new one. Chrome automation and Safari extension access are controlled by macOS. To embed the network filter, supply both a signed filter bundle with `--filter-extension` and an Apple-issued Developer ID profile for `com.significanthobbies.daddyrad` with `--filter-host-profile`. The site-blocking workspace can open the installed BrowserDaddy filter controls on builds without this profile.

Local packages target the build Mac’s architecture. The app records its Git revision in `DRSourceRevision` in Info.plist. Pass `--version` and `--build` to identify a packaged revision.
