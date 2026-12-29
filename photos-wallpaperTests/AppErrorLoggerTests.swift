import AppKit
import Foundation
import SwiftUI
import Testing
@testable import photos_wallpaper

extension PhotosWallpaperTests {
    @Test func newErrorLogRecordsCreationTimeOnce() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let logger = AppErrorLogger(directory: directory)
        logger.beginSession(now: createdAt)

        let url = directory.appendingPathComponent("errors.log")
        let initial = try String(contentsOf: url, encoding: .utf8)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss z"
        #expect(initial.hasPrefix("Error log file created at \(formatter.string(from: createdAt))"))
        formatter.dateFormat = "d MMMM yyyy"
        #expect(initial.hasSuffix(" on the \(formatter.string(from: createdAt))\n"))
        #expect(initial.split(separator: "\n").count == 1)

        logger.endSession()
        let relaunched = AppErrorLogger(directory: directory)
        relaunched.beginSession(now: createdAt.addingTimeInterval(86_400))
        #expect(await relaunched.readDisplayText() == initial)
    }

    @Test func firstErrorCanCreateLogBeforeSessionStarts() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = AppErrorLogger(directory: directory)
        logger.record(.imageRequest)

        let entries = await logger.readDisplayText().split(separator: "\n")
        try #require(entries.count == 2)
        #expect(entries[0].hasPrefix("Error log file created at "))
        #expect(entries[1].hasSuffix(AppFailure.imageRequest.rawValue))
    }

    @Test func errorsSurviveCleanRelaunchWithoutPrivateDetails() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let versions = LogVersions(app: "2.1", build: "12", system: "15.1")
        let logger = AppErrorLogger(directory: directory, versions: versions)
        let center = NotificationCenter()
        var subscribed = false
        logger.startMonitoring(center: center) { subscribed = $0 === logger }
        #expect(subscribed)
        let error = NSError(domain: "private-domain", code: 1234,
                            userInfo: [NSFilePathErrorKey: "/Users/example/private.jpg",
                                       NSLocalizedDescriptionKey: "asset ABC/L0/1 could not be loaded"])
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        logger.record(.imageRequest, error: error, timestamp: timestamp)
        center.post(name: NSApplication.willTerminateNotification, object: nil)

        let relaunched = AppErrorLogger(directory: directory)
        relaunched.beginSession()
        let text = await relaunched.readDisplayText()
        #expect(text.split(separator: "\n").count == 2)
        #expect(text.contains(timestamp.ISO8601Format()))
        #expect(text.contains(versions.app) && text.contains(versions.build) && text.contains(versions.system))
        #expect(text.contains(AppFailure.imageRequest.rawValue))
        #expect(text.contains("1234"))
        #expect(!text.contains("private") && !text.contains("/Users") && !text.contains("ABC"))
    }

    @Test func unexpectedExitIsDetectedOnceAndDistinctFromReportedCrash() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let previous = LogVersions(app: "2.0", build: "10", system: "14.6")
        let current = LogVersions(app: "2.1", build: "11", system: "15.1")
        AppErrorLogger(directory: directory, versions: previous).beginSession()
        let logger = AppErrorLogger(directory: directory, versions: current)
        let detected = Date(timeIntervalSince1970: 1_800_000_000)
        logger.beginSession(now: detected)
        let exit = await logger.readDisplayText()
        #expect(exit.contains(detected.ISO8601Format()))
        #expect(exit.contains("\(previous.app) (\(previous.build)), macOS \(previous.system)"))
        #expect(!exit.contains(current.app))
        #expect(exit.contains("unexpected exit"))
        #expect(!exit.localizedCaseInsensitiveContains("crash"))

        let crash = CrashSummary(reportPeriodEnd: detected.addingTimeInterval(-100),
                                 versions: LogVersions(app: "1.8", build: "42", system: "14.6"),
                                 signal: 11, exceptionType: 1, exceptionCode: 255)
        let received = detected.addingTimeInterval(5)
        logger.record(crash, receivedAt: received)
        logger.endSession()
        let next = AppErrorLogger(directory: directory)
        next.beginSession()
        let entries = await next.readDisplayText().split(separator: "\n")
        try #require(entries.count == 3)
        #expect(entries.dropLast().elementsEqual(exit.split(separator: "\n")))
        let recordedCrash = entries[2]
        #expect(recordedCrash.hasPrefix("[\(received.ISO8601Format())]"))
        #expect(recordedCrash.contains("report period ended \(crash.reportPeriodEnd.ISO8601Format())"))
        #expect(recordedCrash.contains(crash.versions.app) && recordedCrash.contains(crash.versions.system))
        #expect(recordedCrash.contains("signal 11") && recordedCrash.contains("exception 1"))
        #expect(recordedCrash.contains("0xff"))
    }

    @Test(arguments: [Data(), Data("invalid marker".utf8)])
    func markerWithoutVersionStillReportsPreviousExit(markerData: Data) async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try markerData.write(to: directory.appendingPathComponent("session-running"))

        let current = LogVersions(app: "2.1", build: "11", system: "15.1")
        let logger = AppErrorLogger(directory: directory, versions: current)
        logger.beginSession()
        let text = await logger.readDisplayText()
        let unknown = LogVersions.unknown
        #expect(text.contains("\(unknown.app) (\(unknown.build)), macOS \(unknown.system)"))
        #expect(!text.contains(current.app))
        #expect(text.contains("unexpected exit"))
    }

    @Test func persistentLogKeepsWholeUTF8LinesWithinByteLimit() throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("bounded.log")
        let file = BoundedLogFile(logURL: url, maxSizeBytes: 17, retainedLineCount: 2, headerPrefix: "Log ")
        try file.append("🥝\n", initialContents: "Log new\n")
        try file.append("pear\n", rolloverHeader: "Log cut\n")
        try file.append("1\n")
        try file.append("🍏\n", rolloverHeader: "Log cut 2\n")
        try file.append("oversized entry\n", rolloverHeader: "Log cut 3\n")
        #expect(try String(contentsOf: url, encoding: .utf8) == "Log cut 2\n1\n🍏\n")
    }

    @Test(arguments: [nil, "created", "truncated"] as [String?])
    func errorLogRotatesAtOneMegabyteWithFreshHeaderAndTenEntries(previousHeaderAction: String?) async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = AppErrorLogger(directory: directory)
        let oldDate = Date(timeIntervalSince1970: 946_684_800)
        logger.beginSession(now: oldDate)
        let url = directory.appendingPathComponent("errors.log")
        let originalHeader = await logger.readDisplayText()
        let priorEntries = (1...12).map { "Previous error \($0)" }
        let tail = priorEntries.joined(separator: "\n") + "\n"
        let header = previousHeaderAction.map { originalHeader.replacingOccurrences(of: "created", with: $0) } ?? ""
        let padding = String(repeating: "x", count: Int(AppErrorLogger.maxSizeBytes) - header.utf8.count - tail.utf8.count - 1)
        let fullLog = header + padding + "\n" + tail
        try fullLog.write(to: url, atomically: true, encoding: .utf8)
        let beforeRollover = Date()
        logger.record(.cycleTimeout, timestamp: oldDate)

        let text = await logger.readDisplayText()
        let entries = text.split(separator: "\n")
        try #require(entries.count == 12)
        #expect(entries[0].hasPrefix("Error log file truncated at "))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .current
        formatter.dateFormat = "d MMMM yyyy"
        let rolloverDates = [beforeRollover, Date()].map { formatter.string(from: $0) }
        #expect(rolloverDates.contains { entries[0].hasSuffix($0) })
        #expect(entries.dropFirst().dropLast().map(String.init) == Array(priorEntries.suffix(10)))
        #expect(entries[11].hasSuffix(AppFailure.cycleTimeout.rawValue))
        #expect(text.utf8.count <= AppErrorLogger.maxSizeBytes)
    }

    @Test func appKitErrorCommandIsOptionAlternateOfRuntimeCommand() throws {
        let menu = NSMenu()
        let runtime = menu.addItem(withTitle: DiagnosticLogCommands.runtimeTitle, action: nil, keyEquivalent: "")
        let errors = menu.addItem(withTitle: DiagnosticLogCommands.errorTitle, action: nil, keyEquivalent: "")
        DiagnosticLogCommands.prepareAlternate(in: menu)
        #expect(!runtime.isAlternate)
        #expect(errors.isAlternate)
        #expect(errors.keyEquivalentModifierMask == .option)
    }

    @available(macOS 15, *)
    @Test func swiftUIErrorCommandIsOptionAlternateAndOpensItsOwnLog() throws {
        _ = NSApplication.shared
        var opened: [String] = []
        let menu = NSHostingMenu(rootView: DiagnosticLogCommands(
            showRuntime: { opened.append("runtime") }, showErrors: { opened.append("errors") }))
        menu.update()
        let runtime = try #require(menu.item(withTitle: DiagnosticLogCommands.runtimeTitle))
        let errors = try #require(menu.item(withTitle: DiagnosticLogCommands.errorTitle))
        #expect(!runtime.isAlternate)
        #expect(errors.isAlternate)
        #expect(errors.keyEquivalentModifierMask == .option)
        menu.performActionForItem(at: menu.index(of: runtime))
        menu.performActionForItem(at: menu.index(of: errors))
        #expect(opened == ["runtime", "errors"])
    }

    @available(macOS 15, *)
    @Test func logSubmenuReservesWidthForBothModifierStates() throws {
        _ = NSApplication.shared
        let root = NSHostingMenu(rootView: Menu("Diagnostics") {
            Button("Wallpaper changes") {}
            DiagnosticLogCommands(showRuntime: {}, showErrors: {})
        })
        root.update()
        let submenu = try #require(root.items.first?.submenu)
        submenu.update()

        let appearance = MenuShortcutAppearance(title: "Unrelated shortcut", shortcut: .defaultShortcut,
                                                notificationCenter: NotificationCenter())
        appearance.prepare(root)

        for alternateTitle in [DiagnosticLogCommands.runtimeTitle, DiagnosticLogCommands.errorTitle] {
            let displayed = NSMenu()
            displayed.items = try submenu.items.filter { $0.title != alternateTitle }.map { item in
                let copy = try #require(item.copy() as? NSMenuItem)
                copy.isAlternate = false
                return copy
            }
            #expect(submenu.minimumWidth >= displayed.size.width)
        }
        #expect(root.minimumWidth == 0)
    }
}
