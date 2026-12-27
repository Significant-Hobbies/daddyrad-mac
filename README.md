# daddyrad for Mac

daddyrad brings StorageDaddy, PerformanceDaddy, ContextDaddy and BrowserDaddy into one native macOS window. Open **Mac overview** to check disk capacity, find measured cleanup candidates or investigate resource pressure. Expand a workspace in the sidebar or search for a tool by name. Removal and recovery use the StorageDaddy review workflow.

## Optional native App Health sessions

DaddyRad sends no App Health data by default. An owner can set the
`DaddyRadAppHealthNativePublicKey` preference in the running app's bundle
domain and restart. Use a native public key created for **DaddyRad** in App
Health. Do not reuse StorageDaddy's key. A missing or malformed key leaves the
client disabled. Remove the preference and restart to opt out.
Use the installed build’s bundle domain. In-place BrowserDaddy upgrades use
`com.significanthobbies.browserdaddy`, while standalone builds use
`com.significanthobbies.daddyrad`.

If configured, the app sends only foreground session state to
`https://ingest.sassmaker.com`. It sends no filenames, browser history,
account or device identifiers, logs, or workspace contents. The SDK uses a
temporary in-memory session ID. Website traffic and native sessions are
separate measurements.

## Local diagnosis counts

The packaged app keeps a daily count of completed interactive performance
diagnoses in its own preferences. A run needs two distinct observations at
or after its start or incident marker. Previews, CLI captures, failures and
reviewing a saved report do not count. No report data or identifiers enter
the counter. The counter sends no requests.

Run the packaged executable with `--diagnosis-usage` to read the aggregate
without starting a session. JSON includes the first enabled UTC date and
positive counts for the current UTC date and the preceding 29 dates.
A null first date means no measurement is available. Missing dates do not
prove inactivity. Reports from earlier builds are never imported.

## Build and run

On a Mac with macOS 15 or later and a Swift 6 toolchain, run the native tests. The four workspace packages live in the Modules directory.

```sh
swift test
```

Packaging needs Xcode command-line tools, Rust for the two storage helpers and the ccusage 20.0.24 executable distributed with ContextDaddy. Use `--ccusage /path/to/ccusage` to supply it explicitly. Generate the helper bundles from their included sources before assembling the app.

```sh
python3 Modules/storagedaddy/scripts/prepare-memory-pack.py --source Modules/storagedaddy/Vendor/MemoryPack --build
python3 Modules/storagedaddy/scripts/prepare-finder-search.py --build
python3 scripts/package.py --identity "$SIGNING_IDENTITY" --output dist/daddyrad.app
open dist/daddyrad.app
```

The Browser workspace offers to import a previous BrowserDaddy archive or start a new one. Chrome automation and Safari extension access are controlled by macOS. For site blocking, supply the signed system extension with `--filter-extension` and its containing app’s Apple-issued Developer ID profile with `--filter-host-profile`. For an in-place BrowserDaddy upgrade, pass `--host-bundle-id com.significanthobbies.browserdaddy` on every subsequent release, including updates to daddyrad. This preserves the existing filter preferences and its protected rules. Increment the host build number beyond earlier daddyrad and BrowserDaddy releases. The signed filter has its own build number: daddyrad rejects replacing an installed system extension with an older one. The unified archive and its browser-folder grants remain separate from the standalone archive and grants.

Before removing the predecessor, run the packaged executable with `--verify-site-blocking` for a read-only check of the embedded filter, native preferences and current rules. A zero exit status requires site blocking to be enabled. Verify activation of the candidate extension in macOS and an actual blocked and allowed connection. Builds using the separate `com.significanthobbies.daddyrad` identity need a matching profile to manage the filter.

Local packages target the build Mac’s architecture. The app records its Git revision in `DRSourceRevision` in Info.plist. Pass `--version` and `--build` to identify a packaged revision.
