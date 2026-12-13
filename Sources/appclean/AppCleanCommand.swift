import AppCleanCore
import ArgumentParser
import Foundation

@main
struct AppCleanCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appclean",
        abstract: "Find an app's leftover files and move the safe ones to Trash.",
        subcommands: [Scan.self, Remove.self, Leftovers.self, History.self]
    )
}

struct AppOptions: ParsableArguments {
    @Argument(help: "Path to a .app bundle, or an app name to look up in /Applications and Spotlight.")
    var app: String

    @Flag(help: "Also approve directories named exactly like the app (low confidence). Never overrides hard blocks.")
    var includeNameMatches = false

    func scan() throws -> (ScanResult, CleanupContext) {
        let context = CleanupContext.current(includeNameMatches: includeNameMatches)
        let appURL = try AppLocator.locate(app, appRoots: context.appRoots)
        return (Scanner.scan(app: try AppInfo.load(from: appURL), context: context), context)
    }
}

struct Scan: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List associated files and what would be removed. Read-only.")

    @OptionGroup var options: AppOptions
    @Flag(help: "Print machine-readable JSON.") var json = false

    func run() throws {
        let (result, _) = try options.scan()
        if json {
            print(try Output.json(ScanReport(result)))
        } else {
            Output.printScan(result)
        }
    }
}

struct Remove: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Move the app and its approved leftovers to Trash.")

    @OptionGroup var options: AppOptions
    @Flag(help: "Show what would be moved to Trash and stop.") var dryRun = false
    @Flag(help: "Skip the confirmation prompt. Safety checks still apply.") var yes = false

    func run() throws {
        guard getuid() != 0, geteuid() != 0 else { throw RemovalError.runningAsRoot }
        let (result, context) = try options.scan()
        Output.printScan(result)

        let approved = result.removalTargets(deselected: [])
        guard !approved.isEmpty else {
            print("\nNothing is approved for removal.")
            return
        }
        if dryRun {
            print("\nDry run: nothing was moved.")
            return
        }
        let identity = result.app.identity
        if identity.allBundleIDs.contains(where: Remover.isRunningOnSystem) {
            throw RemovalError.appRunning(identity.name)
        }
        guard try confirm(count: approved.count, yes: yes) else { return }

        let records = try Remover.live(context: context).remove(appURL: result.app.url, targets: approved)
        Output.printRecords(records)
        if records.contains(where: { $0.result != .trashed }) {
            throw ExitCode(1)
        }
    }
}

struct Leftovers: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Find files left behind by apps that are already deleted. Moves nothing unless --trash; remembers installed apps so later deletions are recognized.")

    @Flag(help: "Print machine-readable JSON.") var json = false
    @Flag(help: "Move the ready items to Trash.") var trash = false
    @Flag(help: "With --trash: also move review items (places command-line tools write to as well).") var includeReview = false
    @Flag(help: "With --trash: show what would be moved and stop.") var dryRun = false
    @Flag(help: "With --trash: skip the confirmation prompt. Safety checks still apply.") var yes = false
    @Flag(help: "Also list blocked items.") var showBlocked = false

    func validate() throws {
        if !trash, includeReview || dryRun || yes {
            throw ValidationError("--include-review, --dry-run and --yes only apply with --trash")
        }
        if trash, json { throw ValidationError("--json is read-only; drop it to use --trash") }
    }

    func run() throws {
        guard getuid() != 0, geteuid() != 0 else { throw RemovalError.runningAsRoot }
        let context = CleanupContext.current()
        let scan = LeftoverScanner.scan(context: context, index: .current(context: context, log: .default(home: context.home), remember: true))
        if json {
            print(try Output.json(scan))
            return
        }
        Output.printLeftovers(scan, showBlocked: showBlocked)
        guard trash else { return }

        let targets = scan.removalTargets(deselected: includeReview ? [] : scan.defaultDeselection)
        guard !targets.isEmpty else {
            print("\nNothing selected for removal.")
            return
        }
        if dryRun {
            print("\nDry run: would move \(targets.count) items; nothing was moved.")
            return
        }
        guard try confirm(count: targets.count, yes: yes) else { return }
        let records = try Remover.live(context: context).removeLeftovers(targets: targets)
        Output.printRecords(records)
        if records.contains(where: { $0.result != .trashed }) {
            throw ExitCode(1)
        }
    }
}

/// Prompts on a terminal unless --yes; refuses to guess when stdin isn't one.
func confirm(count: Int, yes: Bool) throws -> Bool {
    if yes { return true }
    guard isatty(STDIN_FILENO) == 1 else {
        throw CLIError("stdin is not a terminal; re-run with --yes to confirm non-interactively")
    }
    print("\nMove these \(count) items to Trash? [y/N] ", terminator: "")
    guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased(), answer == "y" || answer == "yes" else {
        print("Cancelled.")
        return false
    }
    return true
}

/// A plain failure message; ValidationError would also print usage, which is noise here.
struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct History: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show past removals from the audit log.")

    @Flag(help: "Print machine-readable JSON.") var json = false
    @Option(help: "Show only the most recent N records.") var limit: Int?

    func run() throws {
        let log = TransactionLog.default(home: CleanupContext.current().home)
        var records = try log.readAll()
        if let limit { records = Array(records.suffix(limit)) }
        if json {
            print(try Output.json(records))
        } else if records.isEmpty {
            print("No history yet (\(log.url.path)).")
        } else {
            Output.printRecords(records)
        }
    }
}
