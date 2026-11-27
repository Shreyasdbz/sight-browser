# Feature 1: local test and profiling guide

Sight targets macOS 15.4+ on Apple silicon and restores one local window. Session files contain the last committed public tab URLs, titles, order, selection and recent closes; they never contain private tabs. A force-quit restores the last completed atomic write, not an in-flight navigation. A corrupt original is preserved; if a previous snapshot can be recovered, the app clearly labels the session read-only. The app does not resume form data or network connections.

## Linux

```sh
swift --version
swift build --package-path packages/sight-core
swift format lint --strict --recursive packages/sight-core/Package.swift packages/sight-core/Sources packages/sight-core/Tests
swift test --package-path packages/sight-core --enable-code-coverage
```

CI uses the official `swift:6.2.3-jammy` image. There are no external Swift package dependencies. Linux cannot compile or run the macOS app.

## macOS

Use an Apple silicon Mac and Xcode 16.4. For automated tests, start the loopback fixture server with a disposable **untrusted** test certificate; do not install it in your trust store. Run the test command from the repository root in another terminal.

```sh
fixture="$(mktemp -d)"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -keyout "$fixture/test.key" -out "$fixture/test.crt"
python3 tools/serve-browser-fixtures.py --tls-cert "$fixture/test.crt" --tls-key "$fixture/test.key"
```

```sh
xcodebuild -project apps/macos/Sight.xcodeproj -scheme Sight \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
```

The Xcode scheme contains both `SightTests` and `SightUITests`. For native review, run the app in Xcode and open `http://127.0.0.1:8765/index.html`. Verify navigation, the displayed committed origin, and the error when a scheme is refused. Exercise Cmd-L/T/W/Shift-T, Cmd-Option-Left/Right to select and Cmd-Shift-Left/Right to reorder. Test Japanese or another composition IME, VoiceOver tab selection and focus, and window close, clean quit, and forced termination with a saved session. Confirm valid HTTPS with a trusted fixture separately: the CI TLS fixture proves rejection of an untrusted certificate, not successful use of a trusted one.

## Baseline for #7

Unit tests assert that a 1-, 20- or 100-tab restore initially allocates only the selected WebKit view. On a dedicated reference Mac, run matching dormant-tab and loaded-tab workloads before setting absolute resource budgets. Use Instruments **Points of Interest** for the `com.sightbrowser.Sight` subsystem's `RestoreWindow` and `RealizePage` intervals. Start from a clean session directory per size and use the loopback fixtures so external network variance is not counted. A debug build accepts an isolated directory in `SIGHT_TEST_SESSION_PATH`.

Record machine, macOS build and commit. For each size record cold and warm time from launch to responsive chrome, first requested URL to visible content, and switch latency for cold and already-realized tabs. After 30 idle seconds, capture physical footprint and background CPU from Sight plus attributable WebKit WebContent, Networking and GPU helpers; record which processes were counted. Use at least five runs and report median and tail. Compare to the agreed baseline on that hardware before applying the [10% regression review trigger](quality.md#quality-gates). Hosted CI validates lazy construction, not reference-machine resource budgets.
