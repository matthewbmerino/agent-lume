/// Focus-dismiss hold mode (`window` aura) plus the two new resolution rules the
/// Mac app drives from a hook's own environment: which bundle a `TERM_PROGRAM`
/// names, and whether the window a hold is waiting for is already in front.
///
/// Everything here is hermetic. Windows are injected as plain values, the
/// process table is injected as a closure, and the focus probe takes its
/// frontmost pid as a parameter — so no test needs a real terminal, a real app,
/// Accessibility permission, or a window server query.

import Foundation
import Darwin
import AppKit
import AgentLumeCore

extension TestSpec {
    static let focusDismissCases: [TestCase] = [

        // MARK: - TERM_PROGRAM table

        TestCase("termProgramBundleMapping") { t in
            let expected: [(String, String)] = [
                ("apple_terminal", "com.apple.Terminal"),
                ("iterm.app", "com.googlecode.iterm2"),
                ("ghostty", "com.mitchellh.ghostty"),
                ("wezterm", "com.github.wez.wezterm"),
                ("warpterminal", "dev.warp.Warp-Terminal"),
                ("vscode", "com.microsoft.VSCode"),
                ("cursor", "com.todesktop.230313mzl4w4u92"),
                ("antigravity", "com.google.antigravity"),
            ]
            for (program, bundle) in expected {
                t.equal(
                    WindowLocator.bundleIdentifier(forTermProgram: program),
                    bundle,
                    "\(program) maps to its bundle identifier"
                )
            }

            // Case and surrounding whitespace never change the answer: a shell
            // may report either.
            t.equal(
                WindowLocator.bundleIdentifier(forTermProgram: "  iTerm.App \n"),
                "com.googlecode.iterm2",
                "the lookup is case-insensitive and trims whitespace"
            )
            t.equal(
                WindowLocator.bundleIdentifier(forTermProgram: "Ghostty"),
                "com.mitchellh.ghostty",
                "a capitalised program still resolves"
            )

            t.isNil(WindowLocator.bundleIdentifier(forTermProgram: nil), "nil termProgram resolves nothing")
            t.isNil(WindowLocator.bundleIdentifier(forTermProgram: ""), "an empty termProgram resolves nothing")
            t.isNil(WindowLocator.bundleIdentifier(forTermProgram: "   "), "a whitespace termProgram resolves nothing")
            t.isNil(WindowLocator.bundleIdentifier(forTermProgram: "hyper"), "an unknown program resolves nothing")
            t.isNil(
                WindowLocator.bundleIdentifier(forTermProgram: "com.googlecode.iterm2"),
                "a bundle identifier is not mistaken for a TERM_PROGRAM"
            )
        },

        // MARK: - Bundle & terminal window resolution

        TestCase("resolveWindowByBundleIdentifier") { t in
            // Front-to-back z-order: the terminal in front, a second terminal
            // behind it, then an unrelated browser.
            let windows = [
                candidate(pid: 501, id: 11, width: 900),
                candidate(pid: 502, id: 12, width: 700),
                candidate(pid: 503, id: 13, width: 1200),
            ]
            let pids: (String) -> [pid_t] = { bundle in
                bundle == "com.apple.Terminal" ? [501, 502] : bundle == "com.google.Chrome" ? [503] : []
            }

            let front = WindowLocator.resolveWindow(
                bundleIdentifier: "com.apple.Terminal",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(front?.windowID, 11, "the frontmost window of that app wins")
            t.equal(front?.pid, 501, "the owner pid is carried through")
            t.equal(
                front?.frameAppKit,
                CGRect(x: 0, y: 1_000 - 0 - 600, width: 900, height: 600),
                "the frame is converted to AppKit coordinates"
            )

            // Skipping this process: when the app itself is the frontmost owner
            // the next window of that app must be used, never our own.
            let next = WindowLocator.resolveWindow(
                bundleIdentifier: "com.apple.Terminal",
                excludingPID: 501,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(next?.windowID, 12, "the excluding pid is never framed")

            // A non-matching bundle id still resolves to that app's own window
            // when asked for it directly.
            let chrome = WindowLocator.resolveWindow(
                bundleIdentifier: "com.google.Chrome",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(chrome?.pid, 503, "any bundle identifier is honoured, not just terminals")
        },

        TestCase("resolveWindowFallsBackToFrontmost") { t in
            let windows = [
                candidate(pid: 501, id: 11, width: 900),
                candidate(pid: 503, id: 13, width: 1200),
            ]
            let onlyTerminal: (String) -> [pid_t] = { $0 == "com.apple.Terminal" ? [501] : [] }

            // The app is not running at all: the halo falls back to whatever the
            // human has in front, which is how a stale hook still says something
            // useful.
            let fallback = WindowLocator.resolveWindow(
                bundleIdentifier: "com.mitchellh.ghostty",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: onlyTerminal
            )
            t.equal(fallback?.windowID, 11, "a bundle with no running app falls back to the frontmost window")

            // No hint at all: same fallback.
            let none = WindowLocator.resolveWindow(
                bundleIdentifier: nil,
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: onlyTerminal
            )
            t.equal(none?.windowID, 11, "no bundle and no TERM_PROGRAM still frames the frontmost window")

            // Every qualifying window belongs to the excluded pid: nothing left.
            let excluded = WindowLocator.resolveWindow(
                bundleIdentifier: nil,
                excludingPID: 501,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: onlyTerminal
            )
            t.equal(excluded?.windowID, 13, "the frontmost window that is not ours wins")

            // An empty window list is never a crash.
            t.isNil(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.apple.Terminal",
                    windows: [],
                    primaryScreenHeight: 1_000,
                    runningPIDsForBundle: onlyTerminal
                ),
                "no windows resolves nothing"
            )

            // A degenerate display height (headless, or a bogus injection) is
            // rejected before any window server query can happen.
            t.isNil(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.apple.Terminal",
                    windows: windows,
                    primaryScreenHeight: 0,
                    runningPIDsForBundle: onlyTerminal
                ),
                "a degenerate screen height resolves nothing"
            )
        },

        TestCase("resolveWindowFromTermProgram") { t in
            let windows = [
                candidate(pid: 777, id: 71, width: 800),
                candidate(pid: 888, id: 88, width: 800),
            ]
            let pids: (String) -> [pid_t] = { $0 == "com.googlecode.iterm2" ? [777] : [] }

            let byProgram = WindowLocator.resolveWindow(
                bundleIdentifier: nil,
                termProgram: "iterm.app",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(byProgram?.windowID, 71, "TERM_PROGRAM alone resolves the terminal window")

            // The bundle a hook reports explicitly always wins over TERM_PROGRAM:
            // an embedded terminal (VS Code, Cursor) reports its own bundle.
            let byBundle = WindowLocator.resolveWindow(
                bundleIdentifier: "com.microsoft.VSCode",
                termProgram: "iterm.app",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: { bundle in
                    bundle == "com.microsoft.VSCode" ? [888] : (bundle == "com.googlecode.iterm2" ? [777] : [])
                }
            )
            t.equal(byBundle?.windowID, 88, "an explicit bundle identifier outranks TERM_PROGRAM")

            // An empty bundle identifier is not a hint; TERM_PROGRAM takes over.
            let emptyBundle = WindowLocator.resolveWindow(
                bundleIdentifier: "   ",
                termProgram: "iterm.app",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(emptyBundle?.windowID, 71, "a whitespace bundle id falls back to TERM_PROGRAM")

            // An empty TERM_PROGRAM is not a hint either.
            let emptyProgram = WindowLocator.resolveWindow(
                bundleIdentifier: "",
                termProgram: "",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(emptyProgram?.windowID, 71, "two empty hints fall back to the frontmost window")
        },

        TestCase("resolveWindowSkipsUnqualifyingCandidates") { t in
            let windows = [
                // A splash panel of the right app: too small to halo.
                candidate(pid: 501, id: 10, width: 60, height: 40),
                // A minimized window of the right app.
                candidate(pid: 501, id: 11, width: 900, isOnScreen: false),
                // A panel on a non-zero layer (menus, HUDs).
                candidate(pid: 501, id: 12, width: 900, layer: 3),
                // A window the server gave no identity: it could never be tracked.
                candidate(pid: 501, id: 0, width: 900),
                // The real one.
                candidate(pid: 501, id: 14, width: 900),
            ]

            let resolved = WindowLocator.resolveWindow(
                bundleIdentifier: "com.apple.Terminal",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: { _ in [501] }
            )
            t.equal(resolved?.windowID, 14, "tiny, minimized, non-layer-0 and null-id windows are skipped")

            // A minimized window of the right app is now a legitimate target for
            // the off-screen search (see resolveWindowPrefersOwnOffscreenWindow),
            // so "nothing qualifying" means no qualifying window anywhere.
            let onlyJunk = [
                candidate(pid: 501, id: 10, width: 60, height: 40),
                candidate(pid: 501, id: 12, width: 900, layer: 3),
                candidate(pid: 501, id: 0, width: 900),
            ]
            t.isNil(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.apple.Terminal",
                    excludingPID: 999,
                    windows: onlyJunk,
                    primaryScreenHeight: 1_000,
                    runningPIDsForBundle: { _ in [501] }
                ),
                "with nothing qualifying there is no window to frame"
            )
        },

        // MARK: - Focus test

        TestCase("isWindowFocusedDecision") { t in
            let windows = [
                candidate(pid: 501, id: 11, width: 900),
                candidate(pid: 501, id: 12, width: 700),
            ]

            t.expect(
                WindowLocator.isWindowFocused(11, ownerPID: 501, frontmostPID: 501, windows: windows),
                "the frontmost qualifying window of the frontmost app is focused"
            )
            t.expect(
                !WindowLocator.isWindowFocused(12, ownerPID: 501, frontmostPID: 501, windows: windows),
                "a second window of the same app is not focused while the first is in front"
            )
            t.expect(
                !WindowLocator.isWindowFocused(11, ownerPID: 501, frontmostPID: 502, windows: windows),
                "another app being frontmost means our window is not focused"
            )
            t.expect(
                !WindowLocator.isWindowFocused(11, ownerPID: 501, frontmostPID: nil, windows: windows),
                "an unknown frontmost pid can never be a focus match"
            )

            // A null identity means "the app itself", which is all a host can ask
            // when it pinned no window.
            t.expect(
                WindowLocator.isWindowFocused(kCGNullWindowID, ownerPID: 501, frontmostPID: 501, windows: windows),
                "a null window id is focused whenever its app is frontmost"
            )
            t.expect(
                !WindowLocator.isWindowFocused(kCGNullWindowID, ownerPID: 501, frontmostPID: 502, windows: windows),
                "a null window id still requires the owner to be frontmost"
            )

            // No qualifying window at all: the identity check cannot pass.
            t.expect(
                !WindowLocator.isWindowFocused(11, ownerPID: 501, frontmostPID: 501, windows: []),
                "no on-screen window means no focus match"
            )

            // A minimized window of the right app in front positions must not be
            // mistaken for the frontmost window.
            let hidden = [
                candidate(pid: 501, id: 12, width: 900, isOnScreen: false),
                candidate(pid: 501, id: 11, width: 900),
            ]
            t.expect(
                WindowLocator.isWindowFocused(11, ownerPID: 501, frontmostPID: 501, windows: hidden),
                "an off-screen window is skipped when picking the frontmost window"
            )
        },

        // MARK: - Hold policy

        TestCase("focusDismissPolicy") { t in
            // Already focused: the cue downgrades to its timed duration.
            t.expect(
                FocusDismissPolicy.downgradesHold(hold: true, dismissOnWindowFocus: true, isTargetFocused: true),
                "a hold for the window already in front downgrades"
            )
            t.expect(
                !FocusDismissPolicy.downgradesHold(hold: true, dismissOnWindowFocus: true, isTargetFocused: false),
                "a hold for a background window keeps holding"
            )
            t.expect(
                !FocusDismissPolicy.downgradesHold(hold: false, dismissOnWindowFocus: true, isTargetFocused: true),
                "a non-holding cue has nothing to downgrade"
            )
            t.expect(
                !FocusDismissPolicy.downgradesHold(hold: true, dismissOnWindowFocus: false, isTargetFocused: true),
                "focus-dismiss was not asked for, so nothing changes"
            )

            // Safety ceiling.
            t.expect(
                !FocusDismissPolicy.shouldRelease(now: 119.99, startTime: 0, maxHoldSeconds: 120),
                "a hold is still alive one hundredth of a second before its ceiling"
            )
            t.expect(
                FocusDismissPolicy.shouldRelease(now: 120, startTime: 0, maxHoldSeconds: 120),
                "a hold releases exactly at its ceiling"
            )
            t.expect(
                FocusDismissPolicy.shouldRelease(now: 10, startTime: 0, maxHoldSeconds: 0),
                "a zero ceiling is clamped to one second rather than releasing instantly"
            )
            t.expect(
                !FocusDismissPolicy.shouldRelease(now: .nan, startTime: 0, maxHoldSeconds: 120),
                "a non-finite clock never releases a hold"
            )
            t.expect(
                !FocusDismissPolicy.shouldRelease(now: 5, startTime: 0, maxHoldSeconds: .infinity),
                "an infinite ceiling never releases a hold"
            )

            // Throttle: roughly eight probes a second, never one per frame.
            t.expect(
                !FocusDismissPolicy.shouldCheckFocus(now: 1.119, lastCheckAt: 1.0, interval: 0.120),
                "the focus probe is throttled below its interval"
            )
            t.expect(
                FocusDismissPolicy.shouldCheckFocus(now: 1.120, lastCheckAt: 1.0, interval: 0.120),
                "the focus probe fires once its interval has elapsed"
            )
            t.expect(
                FocusDismissPolicy.shouldCheckFocus(now: 1.120, lastCheckAt: 1.0, interval: 0),
                "a zero interval is clamped to thirty milliseconds, not one per frame"
            )
            t.expect(
                !FocusDismissPolicy.shouldCheckFocus(now: .nan, lastCheckAt: 1.0, interval: 0.120),
                "a non-finite clock never probes"
            )
            t.expect(
                FocusDismissPolicy.shouldCheckFocus(now: 2, lastCheckAt: 1, interval: .nan),
                "a non-finite interval falls back to the default cadence"
            )
        },

        // MARK: - Off-screen / other-Space resolution

        TestCase("resolveWindowPrefersOwnOffscreenWindow") { t in
            // Space A: the agent's terminal, minimized. Space B: Safari, in front.
            // The halo must frame the terminal the agent actually runs in, not
            // whatever happens to be frontmost on the current Space.
            let windows = [
                candidate(pid: 603, id: 43, width: 1_600),
                candidate(pid: 601, id: 41, width: 1_200, isOnScreen: false),
            ]
            let pids: (String) -> [pid_t] = { $0 == "com.apple.Terminal" ? [601] : [] }

            let own = WindowLocator.resolveWindow(
                bundleIdentifier: "com.apple.Terminal",
                excludingPID: 900,
                windows: windows,
                primaryScreenHeight: 1_000,
                runningPIDsForBundle: pids
            )
            t.equal(own?.windowID, 41, "the agent's own off-screen window outranks an on-screen stranger")
            t.equal(own?.pid, 601, "the off-screen match keeps its owner pid")

            // An on-screen window of the hinted app still wins over an off-screen
            // one: the Space the human is looking at comes first.
            let mixed = [
                candidate(pid: 601, id: 41, width: 1_200, isOnScreen: false),
                candidate(pid: 601, id: 42, width: 800),
                candidate(pid: 603, id: 43, width: 1_600),
            ]
            t.equal(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.apple.Terminal",
                    excludingPID: 900,
                    windows: mixed,
                    primaryScreenHeight: 1_000,
                    runningPIDsForBundle: pids
                )?.windowID,
                42,
                "an on-screen window of the same app is preferred"
            )

            // Cursor's integrated shell reports TERM_PROGRAM=vscode. The real
            // bundle identifier must win, even when only VS Code's window is on
            // screen and Cursor's is on another Space.
            let editors = [
                candidate(pid: 701, id: 71, width: 1_400),
                candidate(pid: 702, id: 72, width: 1_300, isOnScreen: false),
            ]
            let editorPIDs: (String) -> [pid_t] = {
                $0 == "com.microsoft.VSCode" ? [701]
                    : ($0 == "com.todesktop.230313mzl4w4u92" ? [702] : [])
            }
            t.equal(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.todesktop.230313mzl4w4u92",
                    termProgram: "vscode",
                    excludingPID: 900,
                    windows: editors,
                    primaryScreenHeight: 1_000,
                    runningPIDsForBundle: editorPIDs
                )?.windowID,
                72,
                "Cursor's bundle identifier outranks TERM_PROGRAM=vscode"
            )

            // Only when the hinted app owns no qualifying window anywhere does
            // the halo fall back to the frontmost window.
            let noAgentWindow = [
                candidate(pid: 601, id: 41, width: 60, height: 40, isOnScreen: false),
                candidate(pid: 603, id: 43, width: 1_600),
            ]
            t.equal(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.apple.Terminal",
                    excludingPID: 900,
                    windows: noAgentWindow,
                    primaryScreenHeight: 1_000,
                    runningPIDsForBundle: pids
                )?.windowID,
                43,
                "the frontmost fallback is last, never before the off-screen search"
            )
        },

        // MARK: - Pointer Ribbon hold

        TestCase("pointerRibbonHoldPolicy") { t in
            // `dismissOnInteraction` is the one hold that never downgrades, even
            // when the target window is already in front.
            t.expect(
                FocusDismissPolicy.keepsHoldForInteraction(hold: true, dismissOnInteraction: true),
                "a pointer hold keeps holding until a click"
            )
            t.expect(
                !FocusDismissPolicy.keepsHoldForInteraction(hold: false, dismissOnInteraction: true),
                "a timed cue has no hold to keep"
            )
            t.expect(
                !FocusDismissPolicy.keepsHoldForInteraction(hold: true, dismissOnInteraction: false),
                "a plain hold does not take the interaction path"
            )
            t.expect(
                !FocusDismissPolicy.shouldDowngradeHold(
                    hold: true,
                    dismissOnWindowFocus: true,
                    dismissOnInteraction: true,
                    isTargetFocused: true
                ),
                "an already-focused pointer ribbon is never downgraded to timed playback"
            )
            t.expect(
                FocusDismissPolicy.shouldDowngradeHold(
                    hold: true,
                    dismissOnWindowFocus: true,
                    dismissOnInteraction: false,
                    isTargetFocused: true
                ),
                "the approval hold keeps its exact old downgrade rule"
            )

            // Starting focus: no target or an already-frontmost target both mean
            // "any click is the acknowledgement".
            t.expect(
                FocusDismissPolicy.startedAlreadyFocused(hasTarget: false, isTargetFocused: false),
                "an unresolvable target starts already-focused"
            )
            t.expect(
                FocusDismissPolicy.startedAlreadyFocused(hasTarget: true, isTargetFocused: true),
                "a target already in front starts already-focused"
            )
            t.expect(
                !FocusDismissPolicy.startedAlreadyFocused(hasTarget: true, isTargetFocused: false),
                "a background target waits for the human to focus it"
            )

            // Focus probe: an existing off-screen window keeps holding; only a
            // closed window or a real focus change dissolves.
            t.expect(
                !FocusDismissPolicy.dissolvesOnFocusProbe(
                    startedAlreadyFocused: false,
                    isTargetFocused: false,
                    windowExists: true
                ),
                "a minimized or other-Space window keeps the hold alive"
            )
            t.expect(
                FocusDismissPolicy.dissolvesOnFocusProbe(
                    startedAlreadyFocused: false,
                    isTargetFocused: true,
                    windowExists: true
                ),
                "focusing the background target dissolves the hold"
            )
            t.expect(
                FocusDismissPolicy.dissolvesOnFocusProbe(
                    startedAlreadyFocused: false,
                    isTargetFocused: false,
                    windowExists: false
                ),
                "a genuinely closed window ends the hold"
            )
            t.expect(
                !FocusDismissPolicy.dissolvesOnFocusProbe(
                    startedAlreadyFocused: true,
                    isTargetFocused: true,
                    windowExists: true
                ),
                "an already-focused ribbon waits for a click, not a focus change"
            )

            // Click grace debounce: an in-flight click that started the run must
            // not eat the ribbon immediately.
            t.expect(
                !FocusDismissPolicy.clickDissolves(
                    elapsed: 0.1,
                    hasFocusTarget: false,
                    insideTargetFrame: true
                ),
                "a click during the grace window is ignored"
            )
            t.expect(
                !FocusDismissPolicy.clickDissolves(
                    elapsed: 0.3499,
                    hasFocusTarget: true,
                    insideTargetFrame: true
                ),
                "the grace window lasts the full 0.35 s"
            )
            t.expect(
                FocusDismissPolicy.clickDissolves(
                    elapsed: 0.35,
                    hasFocusTarget: false,
                    insideTargetFrame: false
                ),
                "after the grace window any click ends a ribbon with no target"
            )
            t.expect(
                FocusDismissPolicy.clickDissolves(
                    elapsed: 0.5,
                    hasFocusTarget: true,
                    insideTargetFrame: true
                ),
                "a click inside the target window ends the ribbon"
            )
            t.expect(
                !FocusDismissPolicy.clickDissolves(
                    elapsed: 0.5,
                    hasFocusTarget: true,
                    insideTargetFrame: false
                ),
                "a click outside the target window leaves the ribbon alone"
            )
            t.expect(
                !FocusDismissPolicy.clickDissolves(
                    elapsed: .nan,
                    hasFocusTarget: false,
                    insideTargetFrame: true
                ),
                "a non-finite clock never dissolves on a click"
            )

            // A null identity is never a live window, and the probe short-circuits
            // before touching the window server.
            t.expect(
                !WindowLocator.windowExists(kCGNullWindowID),
                "a null window id never exists"
            )
        },

        // MARK: - Sleep / lock pause

        TestCase("holdSleepPauseClockShift") { t in
            t.equal(
                FocusDismissPolicy.shiftAfterSleep(10, pausedAt: 50, resumedAt: 80),
                40,
                "a 30 s sleep shifts the start clock by exactly 30 s"
            )
            t.equal(
                FocusDismissPolicy.shiftAfterSleep(9.88, pausedAt: 50, resumedAt: 80),
                39.88,
                "the focus probe clock shifts by the same amount"
            )
            t.equal(
                FocusDismissPolicy.shiftAfterSleep(10, pausedAt: 50, resumedAt: 50),
                10,
                "a zero-length pause changes nothing"
            )
            t.equal(
                FocusDismissPolicy.shiftAfterSleep(10, pausedAt: 80, resumedAt: 50),
                10,
                "a backwards clock never rewinds a hold"
            )
            t.equal(
                FocusDismissPolicy.shiftAfterSleep(10, pausedAt: .nan, resumedAt: 50),
                10,
                "a non-finite pause timestamp is ignored"
            )
            // A two-minute hold paused for eight minutes at t=100 must still have
            // its full two minutes left after the wake at t=600: the session
            // shifts its start clock to 510, so only 90 awake seconds elapsed.
            t.expect(
                !FocusDismissPolicy.shouldRelease(
                    now: 600,
                    startTime: FocusDismissPolicy.shiftAfterSleep(10, pausedAt: 100, resumedAt: 600),
                    maxHoldSeconds: 120
                ),
                "sleep time never burns maxHoldSeconds"
            )
        },

        // MARK: - Backward-compatible call shape

        TestCase("playbackPlaySignatureCompatibility") { t in
            // `LumePlaybackController.play(_:onComplete:)` gained defaulted
            // parameters. Both legacy call shapes are exercised for real by the
            // app target and the CLI build (`playback.play(options)` and
            // `playback.play(options) { ... }`), so this case asserts the policy
            // the new parameters gate, without starting a Metal surface in a
            // hermetic suite.
            t.expect(
                !FocusDismissPolicy.downgradesHold(hold: true, dismissOnWindowFocus: false, isTargetFocused: true),
                "the default dismissOnWindowFocus: false keeps the old hold behaviour"
            )
            t.expect(
                FocusDismissPolicy.shouldRelease(now: 121, startTime: 1, maxHoldSeconds: 120),
                "the default maxHoldSeconds: 120 caps a hold at two minutes"
            )
        },

        // MARK: - Zero-TCC HID interaction dismiss

        TestCase("hidInteractionDismissPolicy") { t in
            // Event before cue start: never dissolves.
            t.expect(
                !FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 0.5,
                    secondsSinceInteraction: 0.6,
                    hasFocusTarget: true,
                    isTargetFocused: true
                ),
                "an interaction before cue start is ignored"
            )
            // Event inside the 0.35 s grace window: never dissolves.
            t.expect(
                !FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 0.5,
                    secondsSinceInteraction: 0.3,
                    hasFocusTarget: true,
                    isTargetFocused: true
                ),
                "an interaction inside the grace window is ignored"
            )
            // Fresh post-grace click or key press inside the focused target app: dissolves!
            t.expect(
                FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 2.08,
                    secondsSinceInteraction: 0.08,
                    hasFocusTarget: true,
                    isTargetFocused: true
                ),
                "a post-grace click or keypress in the focused target dissolves immediately"
            )
            // Fresh post-grace click or key press in another app (e.g. Chrome): stays alive!
            t.expect(
                !FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 2.08,
                    secondsSinceInteraction: 0.08,
                    hasFocusTarget: true,
                    isTargetFocused: false
                ),
                "interacting in another app never dissolves the target agent's ribbon"
            )
            // Stale event (> 1.0 s old): ignored so wake/switch cannot trigger false dismiss.
            t.expect(
                !FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 5.0,
                    secondsSinceInteraction: 1.5,
                    hasFocusTarget: true,
                    isTargetFocused: true
                ),
                "a stale HID event older than recentInteractionWindow is ignored"
            )
            // Unresolvable target: any fresh post-grace interaction dissolves.
            t.expect(
                FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 1.0,
                    secondsSinceInteraction: 0.05,
                    hasFocusTarget: false,
                    isTargetFocused: false
                ),
                "when no window resolved, any fresh post-grace interaction dissolves"
            )
            // Non-finite / negative guards.
            t.expect(
                !FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: .nan,
                    secondsSinceInteraction: 0.05,
                    hasFocusTarget: false,
                    isTargetFocused: true
                ),
                "NaN elapsed never dissolves"
            )
            t.expect(
                !FocusDismissPolicy.hidInteractionDissolves(
                    elapsed: 2.0,
                    secondsSinceInteraction: -0.1,
                    hasFocusTarget: false,
                    isTargetFocused: true
                ),
                "negative event age never dissolves"
            )

            // Multi-window app hit test across two displays (AppKit bottom-left).
            let multi = [
                WindowCandidate(
                    pid: 500,
                    layer: 0,
                    boundsCG: CGRect(x: 0, y: 33, width: 1512, height: 949),
                    windowID: 101,
                    isOnScreen: true
                ),
                WindowCandidate(
                    pid: 500,
                    layer: 0,
                    boundsCG: CGRect(x: 1512, y: 0, width: 2304, height: 1440),
                    windowID: 102,
                    isOnScreen: true
                ),
                WindowCandidate(
                    pid: 600,
                    layer: 0,
                    boundsCG: CGRect(x: 1512, y: 0, width: 1000, height: 800),
                    windowID: 201,
                    isOnScreen: true
                ),
            ]
            t.expect(
                WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 800, y: 400),
                    ownerPID: 500,
                    windows: multi,
                    primaryScreenHeight: 982
                ),
                "point inside primary-display window of multi-window app matches"
            )
            t.expect(
                WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 2000, y: 100),
                    ownerPID: 500,
                    windows: multi,
                    primaryScreenHeight: 982
                ),
                "point inside external-display window of multi-window app matches"
            )
            t.expect(
                !WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 800, y: 400),
                    ownerPID: 600,
                    windows: multi,
                    primaryScreenHeight: 982
                ),
                "point outside pid 600's windows does not match"
            )
        },

        // MARK: - v1.0.6 Electron / Antigravity & settled-click regression cases

        TestCase("electronHelperBundleAndLargestOffscreenWindow") { t in
            // Electron helper subprocess bundle IDs strip back to their host app.
            t.equal(
                WindowLocator.normalizedBundleCandidates(bundleIdentifier: "com.google.antigravity.helper"),
                ["com.google.antigravity.helper", "com.google.antigravity"],
                "lowercase .helper suffix strips back to the host app bundle"
            )
            t.equal(
                WindowLocator.normalizedBundleCandidates(bundleIdentifier: "com.google.antigravity.Helper.Renderer"),
                ["com.google.antigravity.Helper.Renderer", "com.google.antigravity"],
                "capitalized .Helper.Renderer suffix strips back to the host app bundle"
            )

            // Hidden 500x500 Electron utility window listed BEFORE the real
            // 1512x949 main window on another Space: largest window must win.
            let offscreenElectron = [
                candidate(pid: 603, id: 43, width: 1_512, height: 949, isOnScreen: true),
                candidate(pid: 519, id: 23159, width: 500, height: 500, isOnScreen: false),
                candidate(pid: 519, id: 23158, width: 1_512, height: 949, isOnScreen: false),
            ]
            let pids: (String) -> [pid_t] = { $0 == "com.google.antigravity" ? [519] : [] }
            let resolved = WindowLocator.resolveWindow(
                bundleIdentifier: "com.google.antigravity.helper",
                excludingPID: 900,
                windows: offscreenElectron,
                primaryScreenHeight: 982,
                fallbackToFrontmost: false,
                runningPIDsForBundle: pids
            )
            t.equal(resolved?.windowID, 23158, "largest offscreen Electron window beats hidden 500x500 utility window")
            t.equal(resolved?.pid, 519, "helper bundle resolves to host app pid")

            // When fallbackToFrontmost is false and the hinted app has no
            // qualifying window, never hijack an unrelated frontmost window.
            let noHostWindows = [
                candidate(pid: 603, id: 43, width: 1_512, height: 949, isOnScreen: true),
            ]
            t.isNil(
                WindowLocator.resolveWindow(
                    bundleIdentifier: "com.google.antigravity",
                    excludingPID: 900,
                    windows: noHostWindows,
                    primaryScreenHeight: 982,
                    fallbackToFrontmost: false,
                    runningPIDsForBundle: pids
                ),
                "fallbackToFrontmost: false never locks onto an unrelated frontmost app"
            )
        },

        TestCase("settledClickAndElectronPopoverDismiss") { t in
            // Electron sheet / popover on a non-zero layer still counts for
            // ownerPID when checking whether the click landed in that app.
            let withPopover = [
                WindowCandidate(
                    pid: 519,
                    layer: 8,
                    boundsCG: CGRect(x: 400, y: 200, width: 320, height: 180),
                    windowID: 901,
                    isOnScreen: true
                ),
            ]
            t.expect(
                WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 500, y: 700),
                    ownerPID: 519,
                    windows: withPopover,
                    primaryScreenHeight: 982
                ),
                "clicking a popover or sheet owned by the frontmost target app counts"
            )
            t.expect(
                !WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 500, y: 700),
                    ownerPID: 600,
                    windows: withPopover,
                    primaryScreenHeight: 982
                ),
                "a popover owned by pid 519 never matches pid 600"
            )

            // Instant click inside target window dissolves even at 0.02 s age.
            t.expect(
                FocusDismissPolicy.hidClickDissolves(
                    elapsed: 2.02,
                    secondsSinceClick: 0.02,
                    hasFocusTarget: true,
                    isTargetFocused: true,
                    cursorInsideTargetApp: true
                ),
                "click inside target app window dissolves immediately"
            )
            // Unsettled (< 0.08 s) click outside target app window does NOT
            // dissolve yet, protecting against an external-monitor browser click
            // right before macOS switches focus.
            t.expect(
                !FocusDismissPolicy.hidClickDissolves(
                    elapsed: 2.02,
                    secondsSinceClick: 0.02,
                    hasFocusTarget: true,
                    isTargetFocused: true,
                    cursorInsideTargetApp: false
                ),
                "unsettled outside-frame click waits before assuming focus stayed"
            )
            // Settled (>= 0.08 s) click while target app is STILL frontmost
            // dissolves (menu bar, titlebar, or mid-Space-transition click).
            t.expect(
                FocusDismissPolicy.hidClickDissolves(
                    elapsed: 2.10,
                    secondsSinceClick: 0.10,
                    hasFocusTarget: true,
                    isTargetFocused: true,
                    cursorInsideTargetApp: false
                ),
                "settled click while target app remains frontmost dissolves cleanly"
            )
            // Settled click after macOS switched focus to another app never dissolves.
            t.expect(
                !FocusDismissPolicy.hidClickDissolves(
                    elapsed: 2.10,
                    secondsSinceClick: 0.10,
                    hasFocusTarget: true,
                    isTargetFocused: false,
                    cursorInsideTargetApp: false
                ),
                "click that switched focus to another app never dissolves"
            )
        },

        TestCase("focusAndPointZOrderOcclusion") { t in
            // Multi-monitor / Stage Manager: a foreign layer-0 window sorted
            // ahead of ownerPID's frontmost window does NOT stop isWindowFocused
            // when frontmostPID == ownerPID and ownerPID's top qualifying window
            // matches windowID.
            let multiMonitor = [
                candidate(pid: 603, id: 90, width: 1_200, height: 800),
                candidate(pid: 519, id: 11, width: 900, height: 600),
                candidate(pid: 519, id: 12, width: 900, height: 600),
            ]
            t.expect(
                WindowLocator.isWindowFocused(11, ownerPID: 519, frontmostPID: 519, windows: multiMonitor),
                "ownerPID's frontmost qualifying window is focused even if a foreign window sorts earlier"
            )
            t.expect(
                !WindowLocator.isWindowFocused(12, ownerPID: 519, frontmostPID: 519, windows: multiMonitor),
                "ownerPID's second window is still not focused while its first window is in front"
            )

            // Z-order hit-testing: an occluding browser window in front of
            // ownerPID's window at the cursor point must NOT look through to
            // the hidden target app underneath.
            let occluded = [
                // Agent Lume's own transparent overlay sits above everything and
                // must be ignored via excludingPID.
                WindowCandidate(
                    pid: 999,
                    layer: 25,
                    boundsCG: CGRect(x: 0, y: 0, width: 1_512, height: 982),
                    alpha: 1.0,
                    windowID: 1,
                    isOnScreen: true
                ),
                // Occluding browser window in front.
                WindowCandidate(
                    pid: 603,
                    layer: 0,
                    boundsCG: CGRect(x: 100, y: 100, width: 800, height: 600),
                    alpha: 1.0,
                    windowID: 2,
                    isOnScreen: true
                ),
                // Target app behind the browser.
                WindowCandidate(
                    pid: 519,
                    layer: 0,
                    boundsCG: CGRect(x: 0, y: 0, width: 1_400, height: 900),
                    alpha: 1.0,
                    windowID: 3,
                    isOnScreen: true
                ),
            ]
            // Point (400, 600) AppKit -> (400, 382) CG: hits browser (603) first.
            t.expect(
                !WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 400, y: 600),
                    ownerPID: 519,
                    excludingPID: 999,
                    windows: occluded,
                    primaryScreenHeight: 982
                ),
                "an occluding window in front blocks hit-testing into a hidden target window underneath"
            )
            // Point (50, 900) AppKit -> (50, 82) CG: outside browser, hits target app (519)
            // after skipping our own overlay (excludingPID: 999).
            t.expect(
                WindowLocator.containsPointInAppWindow(
                    CGPoint(x: 50, y: 900),
                    ownerPID: 519,
                    excludingPID: 999,
                    windows: occluded,
                    primaryScreenHeight: 982
                ),
                "exposed region of target app matches after skipping excludingPID overlay"
            )
        },
    ]

    // MARK: - Fixtures

    /// One window as the window server would report it. The default size is
    /// comfortably qualifying so only the field under test has to be set.
    private static func candidate(
        pid: pid_t,
        id: CGWindowID,
        width: CGFloat = 800,
        height: CGFloat = 600,
        layer: Int = 0,
        alpha: Double = 1.0,
        isOnScreen: Bool = true
    ) -> WindowCandidate {
        WindowCandidate(
            pid: pid,
            layer: layer,
            boundsCG: CGRect(x: 0, y: 0, width: width, height: height),
            alpha: alpha,
            windowID: id,
            isOnScreen: isOnScreen
        )
    }
}
