import AppKit
import Foundation
import SwiftUI
import Testing
@testable import photos_wallpaper

extension PhotosWallpaperTests {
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
        logger.record(.wallpaperUpdate, error: error, timestamp: timestamp)
        center.post(name: NSApplication.willTerminateNotification, object: nil)

        let relaunched = AppErrorLogger(directory: directory)
        relaunched.beginSession()
        let text = await relaunched.readDisplayText()
        #expect(text.split(separator: "\n").count == 1)
        #expect(text.contains(timestamp.ISO8601Format()))
        #expect(text.contains(versions.app) && text.contains(versions.build) && text.contains(versions.system))
        #expect(text.contains(AppFailure.wallpaperUpdate.rawValue))
        #expect(text.contains("1234"))
        #expect(!text.contains("private") && !text.contains("/Users") && !text.contains("ABC"))
    }

    @Test func unexpectedExitIsDetectedOnceAndDistinctFromReportedCrash() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        AppErrorLogger(directory: directory).beginSession()
        let logger = AppErrorLogger(directory: directory)
        let detected = Date(timeIntervalSince1970: 1_800_000_000)
        logger.beginSession(now: detected)
        let exit = await logger.readDisplayText()
        #expect(exit.contains(detected.ISO8601Format()))
        #expect(exit.contains("unexpected exit"))
        #expect(!exit.localizedCaseInsensitiveContains("crash"))

        let crash = CrashSummary(timestamp: detected.addingTimeInterval(-100),
                                 versions: LogVersions(app: "1.8", build: "42", system: "14.6"),
                                 signal: 11, exceptionType: 1, exceptionCode: 255)
        logger.record(crash)
        logger.endSession()
        let next = AppErrorLogger(directory: directory)
        next.beginSession()
        let entries = await next.readDisplayText().split(separator: "\n")
        try #require(entries.count == 2)
        #expect(entries[0] == exit.trimmingCharacters(in: .newlines))
        #expect(entries[1].contains(crash.timestamp.ISO8601Format()))
        #expect(entries[1].contains(crash.versions.app) && entries[1].contains(crash.versions.system))
        #expect(entries[1].contains("signal 11") && entries[1].contains("exception 1"))
        #expect(entries[1].contains("0xff"))
    }

    @Test func persistentLogKeepsWholeUTF8LinesWithinByteLimit() throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("bounded.log")
        let file = BoundedLogFile(logURL: url, maxSizeBytes: 10)
        try file.append("🥝\n")
        try file.append("pear\n")
        try file.append("lime\n")
        #expect(try String(contentsOf: url, encoding: .utf8) == "pear\nlime\n")
        try file.append("🍏🍏\n")
        try file.append("oversized entry\n")
        #expect(try String(contentsOf: url, encoding: .utf8) == "🍏🍏\n")
        try file.append("1\n")
        #expect(try String(contentsOf: url, encoding: .utf8) == "1\n")
    }

    @Test func errorLogRotatesAtOneMegabyte() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = AppErrorLogger(directory: directory)
        logger.beginSession()
        let url = directory.appendingPathComponent("errors.log")
        let line = String(repeating: "x", count: 255) + "\n"
        let fullLog = "first\n" + String(repeating: line, count: 4095) + String(repeating: "y", count: 249) + "\n"
        try fullLog.write(to: url, atomically: true, encoding: .utf8)
        logger.record(.cycleTimeout)
        let text = await logger.readDisplayText()
        #expect(text.utf8.count <= 1024 * 1024)
        #expect(text.hasSuffix(AppFailure.cycleTimeout.rawValue + "\n"))
        #expect(text.utf8.count > 900 * 1024)
        #expect(text.hasPrefix(line))
        #expect(text.contains("yyy\n"))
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
}
