// Re-export the sandbox-pure rendering engine, so every existing
// `import AgentLumeCore` — the MIT CLI, the test suite, downstream packages —
// keeps seeing AuraShape, DisplayProfile, PulseConfig, ScreenEdgeGlowActuator
// and friends with zero source changes.
//
// The `canImport` guard keeps the single-module `swiftc` verification builds
// (scripts/build.sh fallback, Tools/DemoFrames, the AGENTS parity gates) working:
// there the engine sources are compiled into AgentLumeCore itself, so there is
// no separate module to import.
#if canImport(AgentLumeEngine)
@_exported import AgentLumeEngine
#endif
