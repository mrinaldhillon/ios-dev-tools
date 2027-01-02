import Foundation
import SuiteVersion
import ToolKit
import XcodeKit

let program = "ios-xcode"
let usage = """
    ios-xcode: Xcode's own MCP tools, made dependable for a terminal session. It adds no tool of its own.

    usage:
      ios-xcode bridge [--workspace PATH]                 Apple's MCP bridge, with the workspace opened in the
                                                          background; what the plugin's MCP server runs
      ios-xcode open [--workspace PATH] [--timeout N] [--detach]
                                                          open the workspace in the service and wait until it answers;
                                                          one that Xcode.app has open is refused
      ios-xcode close [--workspace PATH]                  close the workspace in the service, for every session using it
      ios-xcode restart [--workspace PATH] [--timeout N]  start Xcode's service afresh and open the workspace in it: for
                                                          a service that lost a package. Closes every project in it
      ios-xcode guard                                     the hook around each Xcode tool call (reads the call on stdin)
      ios-xcode hint                                      the hook before a Swift file is read or written, which names
                                                          Apple's skill for what it imports (reads the call on stdin)
      ios-xcode prompt [--print]                          the hook at the start of a session and of each subagent, which
                                                          gives Apple's prompt for its agent in Xcode where the folder
                                                          holds an Xcode project; --print shows it
      ios-xcode skills list | path NAME | install NAME... | install --all | remove NAME... | refresh [--behind]
                                                          Apple's skills for agents, copied from the selected Xcode.
                                                          `bridge` copies again those from another Xcode build
      ios-xcode tools                                     the tools the bridge really serves, and what changed in them
                                                          since the Xcode this was last run with
      ios-xcode status                                    what is set up, what is not, and the fix for each fault
      ios-xcode --version

    This project's workspace, for every command: IOS_XCODE_WORKSPACE or --workspace when given; else the
    repository root's one .xcworkspace, else its one .xcodeproj; else the same in the working directory and
    each folder above it; else the root itself when it holds a Package.swift. Two of a kind: none is chosen.

    Headless mode is turned on once by you: sudo xcrun mcp-server enable. This program never runs sudo.

    Environment:
      IOS_XCODE_WORKSPACE   this project's workspace, when the rule above finds none or the wrong one
      IOS_XCODE_GUARD=0     the guard has no opinion: for work on another project on purpose
      IOS_XCODE_WARM=0      `bridge` does not open the workspace in the background
      IOS_XCODE_HOME        where state is kept (default ~/Library/Caches/ios-dev-tools/xcode-bridge):
                            workspaces.json, tools-<Xcode build>.json, guard.log, open-<workspace>.last

    Exit status: 0 done, 1 refused or failed (the reason is on standard error), 2 wrong usage.
    """

@MainActor func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("\(program): \(message)\n".utf8))
    exit(status)
}

var environment = ProcessInfo.processInfo.environment
let here = FileManager.default.currentDirectoryPath
let myself = Bundle.main.executablePath ?? CommandLine.arguments[0]

/// Starts this program again as a process of its own session, off every stream of this one, so
/// that the end of a bridge or of a hook does not end it.
@MainActor func startApart(_ words: [String]) -> Bool {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    for descriptor: Int32 in 0...2 { posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", O_RDWR, 0) }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
    defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
    var child = environment
    child["MCP_XCODE_PID"] = nil
    let argv = [myself] + words
    var cArguments: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    var cEnvironment: [UnsafeMutablePointer<CChar>?] = child.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { (cArguments + cEnvironment).forEach { free($0) } }
    var pid: pid_t = 0
    return posix_spawn(&pid, myself, &actions, &attributes, &cArguments, &cEnvironment) == 0
}

@MainActor func startOpening(_ workspace: String, timeout: Int, result: String) -> Bool {
    startApart(["open", "--workspace", workspace, "--timeout", String(timeout), "--result", result])
}

if CommandLine.arguments.dropFirst().first?.hasPrefix("-") == false { XcodeTools.cacheFolder(environment).replaceOld(["xcode"]) }
var tools = XcodeTools(run: SystemCommand.run, environment: environment, connect: { throw Refusal("not set up") }, startOpening: { _ in nil })
tools.connect = { [environment] in
    // Never a pin, not even one inherited from Xcode.app, which starts its own bridge with one: a pinned
    // bridge cannot tell what Xcode.app has open, and is dead once the service it is pinned to has ended.
    var child = environment
    child["MCP_XCODE_PID"] = nil
    return try ProcessBridge(["/usr/bin/xcrun", "mcpbridge"], environment: child)
}
tools.startOpening = { [tools] workspace in
    let file = tools.resultFile(for: workspace)
    return MainActor.assumeIsolated { startOpening(workspace, timeout: 120, result: file) } ? file : nil
}

/// The value after a flag, taken out of the words.
@MainActor func value(of flag: String, in words: inout [String]) -> String? {
    guard let at = words.firstIndex(of: flag) else { return nil }
    guard at + 1 < words.count else { fail("\(flag) takes a value", status: 2) }
    defer { words.removeSubrange(at...(at + 1)) }
    return words[at + 1]
}

@MainActor func flag(_ name: String, in words: inout [String]) -> Bool {
    guard let at = words.firstIndex(of: name) else { return false }
    words.remove(at: at)
    return true
}

@MainActor func workspace(named: String?) -> String? {
    guard let named else { return findWorkspace(from: here, environment: environment) }
    return URL(fileURLWithPath: named.hasPrefix("/") ? named : here + "/" + named).standardizedFileURL.path
}

let noWorkspace = "this folder has no workspace: no single .xcworkspace or .xcodeproj at \(repositoryRoot(of: here)) nor in the folders "
    + "from there down to this one, and no Package.swift at it. Pass --workspace PATH or set IOS_XCODE_WORKSPACE."

// MARK: bridge

nonisolated(unsafe) var bridgeChild: pid_t = 0

/// Puts a second process of this program between Apple's bridge and the session's end of standard output, to mark the tools that
/// only read and to add this plugin's instructions (`introduced`). This process still becomes the bridge, or its parent, and
/// so nothing changes in which program Xcode is asked to approve. The other ends when the bridge has closed its output.
@MainActor func startRelay(_ says: [String]) throws {
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { throw Refusal("no pipe for the bridge: \(String(cString: strerror(errno)))") }
    var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
    defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
    posix_spawn_file_actions_adddup2(&actions, ends[0], 0)
    posix_spawn_file_actions_addinherit_np(&actions, 1)
    posix_spawn_file_actions_addinherit_np(&actions, 2)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
    var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(myself), strdup("relay")] + says.map { strdup($0) } + [nil]
    defer { arguments.forEach { free($0) } }
    var pid: pid_t = 0
    let failure = posix_spawn(&pid, myself, &actions, &attributes, &arguments, environ)
    guard failure == 0 else { throw Refusal("could not start the relay: \(String(cString: strerror(failure)))") }
    guard dup2(ends[1], 1) == 1 else { throw Refusal("the bridge's output was not redirected: \(String(cString: strerror(errno)))") }
    close(ends[0]); close(ends[1])
}

/// Becomes Apple's bridge. Unpinned, it reaches the headless service, which it starts when none
/// runs, and lists the windows of a running Xcode.app, which the guard keeps calls away from. Xcode approves the program that starts the bridge,
/// by its code signature. Started by a signed program such as Claude Code, this one steps aside and
/// that program is the one approved. Started by a shell or a script, this program stays as the
/// bridge's parent, so that it is the one approved, and not every script of a shell.
@MainActor func bridge(_ words: [String]) throws -> Never {
    var words = words
    let named = value(of: "--workspace", in: &words)
    // The plugin's own entry passes this: only there do its hook and its skill stand beside the bridge.
    let plugin = flag("--in-plugin", in: &words)
    guard words.isEmpty else { fail("bridge takes --workspace PATH", status: 2) }
    let workspace = workspace(named: named)
    guard try tools.serviceStatus().enabled else { throw Refusal(enableHeadless) }
    if environment["IOS_XCODE_WARM"] != "0", let workspace, FileManager.default.fileExists(atPath: workspace) {
        // Through a process that ends at once, so that the open is launchd's child and not the bridge's:
        // the bridge collects no child, and a finished one would stay in the process table.
        _ = try? SystemCommand.run([myself, "open", "--detach", "--workspace", workspace], timeout: 10)
    }
    // The copies of Apple's skills follow the selected Xcode: after an update they are copied again, apart from the bridge.
    if tools.skillsAreBehind() { _ = startApart(["skills", "refresh", "--behind"]) }
    // This process writes to no pipe from here on, and Apple's bridge must end when its reader is gone.
    signal(SIGPIPE, SIG_DFL)
    unsetenv("MCP_XCODE_PID")
    let command = ["/usr/bin/xcrun", "mcpbridge"]
    var cArguments: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
    try startRelay(plugin ? ["--in-plugin"] + (workspace.map(FileManager.default.fileExists(atPath:)) == true ? ["--opens"] : []) : [])
    let parent = try? SystemCommand.run(["/usr/bin/codesign", "--display", "--verbose=2", String(getppid())], timeout: 10)
    if parent?.stderr.contains(/TeamIdentifier=[A-Z0-9]{10}\n/) == true {
        execv(command[0], &cArguments)
        fail("could not start \(command.joined(separator: " ")): \(String(cString: strerror(errno)))")
    }
    guard posix_spawn(&bridgeChild, command[0], nil, nil, &cArguments, environ) == 0 else {
        fail("could not start \(command.joined(separator: " ")): \(String(cString: strerror(errno)))")
    }
    for sign in [SIGTERM, SIGINT, SIGHUP] { signal(sign) { if bridgeChild > 0 { kill(bridgeChild, $0) } } }
    var status: Int32 = 0
    while waitpid(bridgeChild, &status, 0) < 0 { if errno != EINTR { fail("lost the bridge: \(String(cString: strerror(errno)))") } }
    exit(status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f))
}

// MARK: the commands

signal(SIGPIPE, SIG_IGN)
var words = Array(CommandLine.arguments.dropFirst())
let command = words.isEmpty ? "--help" : words.removeFirst()
do {
    switch command {
    case "--help", "-h", "help":
        print(usage)
    case "--version":
        print(suiteVersion)
    case "bridge":
        try bridge(words)
    case "relay":
        // What `bridge` puts after itself: Apple's bridge on standard input, the session on standard output.
        let opens = flag("--opens", in: &words)
        relay(from: .standardInput, to: .standardOutput, adding: flag("--in-plugin", in: &words) ? bridgeInstructions(opens: opens) : nil, opens: opens)
    case "open":
        let named = value(of: "--workspace", in: &words)
        let seconds = value(of: "--timeout", in: &words).map { Int($0) ?? -1 } ?? 120
        let result = value(of: "--result", in: &words)  // set by --detach, for the process it starts
        let detach = flag("--detach", in: &words)
        guard words.isEmpty, (1...3600).contains(seconds) else { fail("open takes --workspace PATH, --timeout SECONDS and --detach", status: 2) }
        guard let workspace = workspace(named: named) else { fail(noWorkspace) }
        environment["IOS_XCODE_WARM"] = "0"
        if let result {
            tools.openInBackground(workspace, timeout: TimeInterval(seconds), result: result)
        } else if detach {
            let file = tools.resultFile(for: workspace)
            guard startOpening(workspace, timeout: seconds, result: file) else { fail("could not start the background open") }
            print("opening \(workspace) in the background; its result will be in \(file)")
        } else {
            let opened = try tools.open(workspace, timeout: TimeInterval(seconds)) { FileHandle.standardError.write(Data("\($0)\n".utf8)) }
            print("workspaceIdentifier: \(opened.identifier)\nworkspacePath: \(opened.path)\nready after \(opened.seconds) seconds")
        }
    case "restart":
        let named = value(of: "--workspace", in: &words)
        let seconds = value(of: "--timeout", in: &words).map { Int($0) ?? -1 } ?? 120
        guard words.isEmpty, (1...3600).contains(seconds) else { fail("restart takes --workspace PATH and --timeout SECONDS", status: 2) }
        guard let workspace = workspace(named: named) else { fail(noWorkspace) }
        let (opened, closed) = try tools.restart(workspace, timeout: TimeInterval(seconds)) { FileHandle.standardError.write(Data("\($0)\n".utf8)) }
        print("workspaceIdentifier: \(opened.identifier)\nworkspacePath: \(opened.path)\nready after \(opened.seconds) seconds")
        if !closed.isEmpty { print("also closed in the service: " + closed.joined(separator: ", ")) }
    case "close":
        let named = value(of: "--workspace", in: &words)
        guard words.isEmpty else { fail("close takes --workspace PATH", status: 2) }
        guard let workspace = workspace(named: named) else { fail(noWorkspace) }
        print(try tools.close(workspace))
    case "guard":
        guard words.isEmpty else { fail("guard takes no argument: it reads a hook's input on standard input", status: 2) }
        let home = tools.home
        Thread.detachNewThread {
            // The hook is given 15 seconds. Past 12 the call goes through unchanged, and the log says why.
            Thread.sleep(forTimeInterval: 12)
            XcodeTools.note("error: the guard gave up after 12 seconds", in: home)
            _exit(0)
        }
        answerHook(tools.guardDecision)
    case "hint":
        guard words.isEmpty else { fail("hint takes no argument: it reads a hook's input on standard input", status: 2) }
        answerHook { tools.skillHint($0) }
    case "prompt":
        if words == ["--print"] { print(try tools.applePrompt()) } else {
            guard words.isEmpty else { fail("prompt takes --print, or a hook's input on standard input", status: 2) }
            answerHook { tools.promptAtStart($0) }
        }
    case "skills":
        let action = words.isEmpty ? "" : words.removeFirst()
        switch action {
        case "list" where words.isEmpty: print(try tools.skillsList())
        case "path" where words.count == 1: print(try tools.skillPath(words[0]))
        case "install" where words == ["--all"]: print(try tools.skillsInstallAll())
        case "install": print(try tools.skillsInstall(words))
        case "remove": print(try tools.skillsRemove(words))
        case "refresh" where words.isEmpty: print(try tools.skillsRefresh())
        case "refresh" where words == ["--behind"]:
            // What `bridge` starts, with nobody reading: the log says what it did.
            do {
                let said = try tools.skillsCatchUp() ?? "no installed skill is from another Xcode build"
                XcodeTools.note("skills: \(said)", in: tools.home)
                print(said)
            } catch {
                XcodeTools.note("error: skills were not refreshed: \(error)", in: tools.home)
                throw error
            }
        default: fail("skills takes: list, path NAME, install NAME... or --all, remove NAME..., refresh [--behind]", status: 2)
        }
    case "tools":
        print(try tools.toolList())
    case "status":
        print(tools.status(in: here))
    default:
        fail("no command is named \"\(command)\". `ios-xcode --help` lists them.", status: 2)
    }
} catch {
    fail("\(command): \(error)")
}
