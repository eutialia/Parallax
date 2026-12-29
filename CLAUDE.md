# Parallax

Parallax is a media player for Apple platforms. Jellyfin and SMB are the primary sources. iOS and iPadOS ship first from a single `iphoneos` target, tvOS follows. macOS ships nothing and is only the test host for the packages; visionOS is out of scope. The repo is public and the app is on the App Store, so anything you write into it is published.

The app target under `Parallax/` is a thin shell. Every piece of logic lives in a local SwiftPM package under `Packages/`, and the packages must build and test without the app.

This file holds only what you would get wrong without being told. Workflow lives in `playbooks`. Eutialia's instructions override anything here.

## Repository notes

- `Parallax/` is the only place `#if os(...)` is allowed.
- After a clone, recreate the gitignored `Config/Signing.local.xcconfig`, which holds the real team, and run `git config core.hooksPath .githooks`. A new worktree needs the file copied in too, or the app won't build.
- `DESIGN.md` is behind the code. Code comments still cite it; where it and the code disagree, the code wins, and Eutialia settles what the code doesn't.

## Invariants

- **No platform drift.** `#if os(...)` never appears in `Packages/`; pre-commit and CI reject it. UI may differ per platform, logic may not. A feature on one platform exists on all of them unless hardware makes it impossible.
- **Packages import no SwiftUI, UIKit or Combine.** Observation is allowed: `ParallaxFeatures` holds the `@Observable` models the views bind to. A value only UIKit knows (the idiom, a screen size) comes in as a parameter.
- **Logic leaves the views.** A view's `.task`, `.onChange` or button calls one method on `AppModel` or a feature model; the flow itself lives in `ParallaxFeatures`. Anything that touches the network, disk, keychain, clock or hardware reaches the package only through `AppEnvironment`, so `AppWorld` can fake it. `scripts/check-edges-through-environment.sh` rejects a direct read of the wall clock, `UserDefaults.standard`, a shared session, the process or the locale.
- **Navigation shape.** iPad is a `TabView` with `.sidebarAdaptable` and `TabSection`. iPhone is a bottom `TabView`. Drill-downs use `NavigationStack`. Never a `NavigationSplitView` at the root.
- **Tab structure keys on `userInterfaceIdiom`; content layout keys on the screen.** A phone-idiom `TabView` draws a tab bar even on the iPhone Duo's regular × regular inner display, so the sidebar branch stays on idiom. Content forms (`appIdiom`) go regular only when both size classes are regular: large iPhones report regular width in landscape, and a width-only branch turns them into an iPad. Player control sizes stay on idiom so they hold steady across a fold.
- **Every package is tested at its ends.** An end is a call the app or ParallaxFeatures makes into a package. A behavior is one case that enters at an end and fakes only what lies outside the repo: a server, a share, the clock, the disk, and what the device reports. A pure decision gets a property test, internal or not, in a file named `…Properties.swift`. An example test of an internal is allowed only for a real input no case at an end can produce; its file opens with `// No end reaches:` and names that input. `scripts/check-tests-at-the-ends.sh` enforces this for every package and `ParallaxTests`, in pre-commit and CI. A fake is held to the real thing by contract cases that run against both: Samba for the SMB fake, a real Jellyfin for the Jellyfin fake. Anything a fake starts doing, a limit included, gets a contract case, or a scenario can assert what no user sees.
- **Views decide nothing a user reads.** What a control says, its fallback, its accessibility label, and whether it shows or is enabled come from a model in `ParallaxFeatures`, so a scenario asserts them. A view keeps layout, motion, and focus. `scripts/view-reads.sh` lists, by the compiler's index, every package value and method the app reads that no test reaches; a read not in `scripts/view-reads-baseline.txt` fails it, and so does a listed one a test now reaches.
- **A style role is named once, in `Parallax/Style`.** Type is in `TypeScale.swift`; a color, opacity, gradient, shadow, radius, line width, gap, icon size, scale, line limit, picture width or animation curve in `DesignTokens.swift`; a screen's margins and measures in `AppLayout`, `HeroMetrics` and `SettingsMetrics`; the player's sizes and timing in `PlayerMetrics` and `PlayerMotion`. A new role adds a token there, never a value in a view. `scripts/check-design-tokens.sh`, in pre-commit and CI, rejects a font, weight, color, material, shadow, control size or animation curve picked outside that folder, and any number typed there: 0 passes, 1 unless it is a length, and a 2 that doubles or halves (`x * 2`, `x / 2`). A number that isn't a style goes in a package, or, when it is about bytes, pixels or the playback engine, in `Parallax/Imaging` or `Parallax/Playback`. Previews and `#if DEBUG` code are not read.
- **A view two screens draw is a component in `Parallax/Components`.** Look there before making one. A new look is a case or a parameter on the component that exists, shown in its preview beside the others. Start from Apple's control and its styles; draw your own only for what they can't do.
- **Subtitles render what the author wrote.** App styling is an opt-in override, default off. Colors and positions are kept; fonts are the acceptable loss. Noto is the only font source, bundled; never a system-font fallback.

## Swift skills

Before writing or reviewing code in an area, read its skill. In review, scope each one to the changed hunks; unscoped, they audit the whole repo.

- SwiftUI views and modifiers: `swiftui-pro`.
- async/await, actors, `Sendable`, `AsyncStream`: `swift-concurrency-pro`.
- tvOS focus, `tvFocusSection`, focus state: `swift-focusengine-pro`.
- Glass, materials, toolbar chrome: `swiftui-liquid-glass`.
- Swift Testing suites and scenarios: `swift-testing-pro`, with `test-audit`.
- An Apple API you are not sure of: `apple-platform-references`, or the Xcode MCP's `DocumentationSearch`. Swift 6.4 and iOS 27 moved past training data, so check before writing.

## Hazards

1. **Headless builds against Xcode's DerivedData.** Without `-derivedDataPath`, `xcodebuild` poisons Xcode's module cache; the symptom is a fake compile error on unchanged lines. Always pass `-derivedDataPath .build/dd`, never a path in `/tmp`: that is a symlink, and the compilation cache misses everything built through it.
2. **Parallel heavy jobs.** Run every shell build, test and simulator job through `scripts/heavy.sh`, one job to a call. `view-reads.sh`, `verify-commits.sh` and `mutate.py` take the lock themselves for each step, so other work runs in between; don't wrap them. Xcode MCP previews and device sessions are tool calls it cannot wrap: before one, hold the lock with a background `scripts/heavy.sh sleep <seconds>` and kill it when the session ends. Keep at most one simulator booted and shut down the ones you boot. Run suites sequentially under a shell `timeout`. If any MCP call stalls, stop waiting and go headless.
3. **Her working tree and simulators are live.** She edits alongside you. Never `reset --hard`, `checkout --`, `worktree remove --force`, or `simctl erase` on her checkout or her simulators; if you need a clean state, make a worktree. Never `stash` across diverged branches. Destructive git needs Eutialia to run it or name it.
4. **Git that leaves the machine.** Push feature branches, `main`, and tags; never `--all` or `--mirror`. `main` is PR-only and rebase-merge only, with no admin bypass, so every commit on a PR lands on `main` and has to build and pass on its own. Third-party forks get no force-push at all.
5. **Leaking private infrastructure.** No real hostnames, LAN addresses, or team identifiers in anything tracked. Debug launch arguments added for a screenshot pass are reverted, never committed. Plans, research notes, scratch scripts, and lab results stay outside the tree or in the gitignored tool directories.

## Build and test

Headless `xcodebuild` is the default. Reach for the Xcode MCP only for what headless cannot do.

Run from the repository root, and add `-xcconfig Config/CompilationCache.xcconfig -derivedDataPath .build/dd` to each command below. The first shares compiled output between checkouts, so a new worktree's first build only compiles what differs.

- iOS: `xcodebuild -scheme Parallax -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build`, or `test`.
- tvOS: the same with `'platform=tvOS Simulator,name=Apple TV 4K (4th generation)'`.
- Packages: `xcodebuild -scheme Packages -destination 'platform=macOS,arch=arm64' test` runs every package's tests, and `-scheme ParallaxCore` one package's. In Xcode, the same schemes on My Mac.
- While you work, use the package's own scheme and `-only-testing:ParallaxCoreTests/SnapshotStoreTests`. `-only-testing` picks what runs, not what builds: under `Packages`, an edit in Core rebuilds every package and takes six times as long.
- `-only-testing` takes the Swift type name; the `@Suite` display name matches nothing. A filter that matches nothing still ends in `TEST SUCCEEDED`, so a run counts only when it prints `Test run with N tests`.
- A new package needs a scheme of its own and its tests in `Packages.xctestplan` and `CI.xctestplan`; `scripts/check-tests-at-the-ends.sh` fails until both have them.
- GitHub runs the `CI` plan (`-scheme Packages -testPlan CI`), which leaves out every case tagged `.needsContainer`, `.needsVideoEncoder` or `.playsInRealTime`. The tags are in `CaseNeeds.swift`; tag a new case that needs one of those. `Packages`, the default plan, runs everything.
- Run both sanitizers after touching `SMBConnection`, where a green plain run does not show memory freed under a request: `-scheme ParallaxFileBrowse` with `-enableThreadSanitizer YES`, then with `-enableAddressSanitizer YES OTHER_LDFLAGS="\$(inherited) -Xlinker $(xcrun clang -print-file-name=libclang_rt.asan_osx_dynamic.dylib)"`. Xcode leaves that runtime out of libsmb2's link. Give each its own folder under `.build` as `-derivedDataPath`.
- Coverage: `-enableCodeCoverage YES -resultBundlePath <path>.xcresult`, without the `-xcconfig`, then `xcrun xccov view --report --only-targets <path>.xcresult`.
- The SMB cases sign in to Samba in a container and need OrbStack running.
- Real-keychain suites self-skip on unentitled simulator hosts. A skip is expected, a failure is real.
- A time limit goes inside the lock: `scripts/heavy.sh timeout 600 xcodebuild …`. Outside it, `timeout` counts the wait for the lock and kills a job that never started.
- Run a long job in the background and wait for its completion notice. Where there is none, as in a subagent, run it in the foreground, or loop on a line the job always prints when it exits. Never a fixed `sleep`, and never `pgrep -f`, which matches another loop's own command line and never ends.
- Send a long command in a message of its own. A `Read` or a search sent beside it returns only when it does.
- A dependency's source is under `.build/dd/SourcePackages/checkouts`. Never `find /`: it walks the mounted shares and Time Machine.
- Playback takes about a minute and a half and the other packages under one; size the `timeout` for that. Playback's AVPlayer cases (`ShownFrames`, the delivery timing cases) fail under machine load. When one fails in code you didn't touch, rerun its suite alone before chasing it.
- A case that advances the `TestClock` first waits for the sleep it means to fire, with `waitForSleep(dueIn:)`. Advancing before the sleep is parked passes alone and flakes under load.
- A new case proves it can fail: break the code it covers, by hand or with `scripts/mutate.py`, watch the case fail, and restore the code.
- Run the tests for what you changed, and before a PR, the `Packages` scheme's tests, `scripts/view-reads.sh`, and `scripts/verify-commits.sh`, which builds each commit and runs the app's tests on it. A pull request gets only the drift checks on GitHub. After a merge, `tests.yml` runs the `CI` plan, the app's and ParallaxFeatures' tests on the latest iOS and tvOS, and a Release build, so what is not run here is found on `main`.

### Xcode MCP

Xcode.app does not need to be running. Open the project with `XcodeOpenWorkspace` on the absolute path to `Parallax.xcodeproj` and pass the identifier it returns as `workspaceIdentifier`; a path is rejected. Close it with `XcodeCloseWorkspace` when done. `XcodeSwitchScheme` and `XcodeSwitchRunDestination` change the active selection Xcode's toolbar shows, so switch back when Eutialia has the project open.

- `RenderPreview` boots a simulator; pass `timeout`.
- `DeviceInteraction*` confirms a flow on a real screen after its host scenario passes. Tap at positions read from the element hierarchy, never from the screenshot. Close the session when done. Motion is never verified this way; that is Eutialia's.
- Never run tests through the MCP: `RunSomeTests` and `RunAllTests` have no timeout and have blocked for eight hours.
- Edit with the native tools, not the MCP's write tools. The `swift-lsp` plugin's `No such module` errors are stale until a build runs.

## Platforms and engines

UI work is done when it holds on every surface it touches, not on the one you rendered.

- **iPhone, iPad, Apple TV.** The floating sidebar only appears at iPad regular width in landscape; portrait renders a top tab bar and hides sidebar bugs.
- **tvOS focus.** Every horizontal band is a `tvFocusSection`, every pushed page applies `tvHidesTabSidebar`, every empty state has a focusable surface. Miss one and the Menu button exits the app or focus dies on a sparse row.
- **Both sources.** Jellyfin and SMB. AVPlayer is the only engine; how a file reaches it is invisible to the user by decision.
- **Debug and Release.** They diverge in either direction. Confirm which one reproduces a glitch before chasing it. Package code never changes what a user reads under `#if DEBUG`: scenarios run Debug, so they would assert words Release never shows.

## Standing decisions

- Spring settle is the app's life, including on direct manipulation. Tune a spring before deleting it. App-wide motion changes need a deliberate yes, not a side effect of a local fix.
- Chrome is monochrome; color comes from artwork.
- Apple's way first. Follow the Human Interface Guidelines, and start from the simplest system API or the WWDC sample shape. Go custom only when the requirement cannot be met that way, and say which requirement.
- When behavior looks off, check the HIG before calling it a bug. The dark-mode background lift on a scaled iPad window is documented, not a glitch.
- SwiftUI first. Bridge to UIKit only for what SwiftUI cannot do, and keep the bridge as small as the gap.
- Perception over completeness. Prefetch a viewport ahead, never a whole folder.
- Function before polish. Note layout debt and move on.
- When Eutialia reverses a taste call, revert the whole thing, including the pieces that rode along. Do not layer a fix on top.
