/// The single source of truth for behaviour tests. XCTest and the swiftc
/// verification runner both iterate `TestSpec.cases`.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

public enum TestSpec {
    /// Every behaviour case. The domain arrays live in the sibling files so a
    /// failure names its own area without one 4,000-line file to scroll.
    public static let cases: [TestCase] =
        coreAndCLICases
        + hookAndCalmCases
        + setupAndBootCases
        + presenceAndAwakeCases
        + renderingAndCoordinatorCases
        + notchShapeCases
        + pointerShapeCases
        + pointerKinematicsCases
        + surfaceCompositionCases
        + liveWindowTrackingCases
        + focusDismissCases
}
