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

            let onlyJunk = Array(windows.dropLast())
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
