import Foundation
import Darwin
import AppKit
import AgentLumeCore

// Parse first so even --help/--dry-run paths are cheap and side-effect free.
let rawArguments = Array(CommandLine.arguments.dropFirst())
let command: CLICommand
do {
    command = try CLIParser.parse(rawArguments)
} catch {
    let description = (error as? CLIError)?.description ?? "\(error)"
    fail(description)
}

SignalTrap.install()

// One handler per verb; the bodies live in Commands.swift.
switch command {
case .help:
    print(CLIParser.usageText)
    exit(0)

case .version:
    print("agent-lume \(agentLumeVersion)")
    exit(0)

case let .notify(options):
    runNotify(options, rawArguments: rawArguments)

case let .showcase(options):
    runShowcase(options)

case let .revisit(action):
    runRevisit(action)

case let .awake(options):
    runAwake(options)

case let .run(options):
    runCommand(options)

case .status:
    runStatus()

case let .mode(newMode):
    runMode(newMode)

case let .setup(options):
    runSetup(options)

case let .boot(options):
    runBoot(options)

case let .hook(kind, dryRun):
    runHook(kind, dryRun: dryRun)

case let .configShow(path):
    runConfigShow(path)

case let .configInit(path, overwrite):
    runConfigInit(path, overwrite: overwrite)
}
