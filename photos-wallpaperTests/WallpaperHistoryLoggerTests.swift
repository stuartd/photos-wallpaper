import Foundation
import AppKit
import Photos
import ServiceManagement
import Testing
@testable import photos_wallpaper

extension PhotosWallpaperTests {
    @Test func logRefreshSkipsHiddenWindowsAndResumesAfterRestoration() async throws {
        let clock = FakeLogRefreshClock()
        let refresher = PlainTextLogRefresher(waitForRefresh: { try await clock.waitForRefresh() })
        defer {
            refresher.stop()
            clock.resumePendingWaits()
        }
        let reads = LockedValue(0)
        var isVisible = false
        var updates: [String] = []
        refresher.follow({
            reads.set(reads.get() + 1)
            return "latest log"
        }, isVisible: { isVisible }, update: { updates.append($0) })

        let started = await waitForCondition { clock.pendingWaitCount == 1 }
        try #require(started)
        for tick in 1...3 {
            clock.advance()
            let stillFollowing = await waitForCondition { clock.waitCount == tick + 1 }
            try #require(stillFollowing)
            #expect(reads.get() == 0)
            #expect(updates.isEmpty)
        }

        isVisible = true
        clock.advance()
        let resumed = await waitForCondition { updates == ["latest log"] }
        #expect(resumed)
        #expect(reads.get() == 1)

        isVisible = false
        clock.advance()
        let hiddenAgain = await waitForCondition { clock.waitCount == 6 }
        try #require(hiddenAgain)
        #expect(reads.get() == 1)
        isVisible = true
        clock.advance()
        let resumedAgain = await waitForCondition { updates.count == 2 }
        #expect(resumedAgain)
        #expect(reads.get() == 2)
    }

    @Test func closingLogStopsPendingRefreshEvenIfWindowBecomesVisibleAgain() async throws {
        let clock = FakeLogRefreshClock()
        let refresher = PlainTextLogRefresher(waitForRefresh: { try await clock.waitForRefresh() })
        defer {
            refresher.stop()
            clock.resumePendingWaits()
        }
        let reads = LockedValue(0)
        var isVisible = false
        var updates: [String] = []
        refresher.follow({
            reads.set(reads.get() + 1)
            return "log"
        }, isVisible: { isVisible }, update: { updates.append($0) })
        let started = await waitForCondition { clock.pendingWaitCount == 1 }
        try #require(started)

        refresher.stop()
        isVisible = true
        clock.advance()
        let cancelled = await waitForCondition { clock.cancelledWaitCount == 1 }
        #expect(cancelled)
        #expect(reads.get() == 0)
        #expect(updates.isEmpty)
        #expect(clock.pendingWaitCount == 0)
    }

    @Test func boundedLogFileCreatesMissingFileAndAppendsText() throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("runtime.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let logFile = BoundedLogFile(logURL: logURL, maxSizeBytes: 1_024, retainedLineCount: 10)

        try logFile.append("first\n")
        try logFile.append("second\n")

        let text = try String(contentsOf: logURL, encoding: .utf8)
        #expect(text == "first\nsecond\n")
    }

    @Test func boundedLogFileTrimsToRecentTailBeforeAppendingWhenSizeLimitWouldBeExceeded() throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("wallpaper-history.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let logFile = BoundedLogFile(logURL: logURL, maxSizeBytes: 15, retainedLineCount: 2)

        try logFile.append("one\n")
        try logFile.append("two\n")
        try logFile.append("three\n")
        try logFile.append("four\n")

        let text = try String(contentsOf: logURL, encoding: .utf8)
        #expect(text == "two\nthree\nfour\n")
    }

    @Test func datedLogHeaderUsesLocalTimeInTheRequestedFormat() throws {
        let header = DatedLogHeader("Example log")
        let london = try #require(TimeZone(identifier: "Europe/London"))
        let winter = try Date("2027-01-01T18:00:00Z", strategy: .iso8601)
        let summer = try Date("2027-07-01T18:05:00Z", strategy: .iso8601)

        #expect(header.line(.created, at: winter, timeZone: london) ==
                "\(header.prefix)created 1 January 2027 at 6PM (GMT)\n")
        #expect(header.line(.truncated, at: summer, timeZone: london) ==
                "\(header.prefix)truncated 1 July 2027 at 7:05PM (BST)\n")
    }

    @Test func datedLogFileTrimsOversizedLegacyLogOnStartup() throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.log")
        let header = DatedLogHeader("Example log")
        let file = BoundedLogFile(logURL: url, maxSizeBytes: 128, retainedLineCount: 2, headerPrefix: header.prefix)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (String(repeating: "x", count: 128) + "\nolder\nrecent\nlatest\n").write(to: url, atomically: true, encoding: .utf8)
        let timestamp = Date(timeIntervalSince1970: 1_798_826_400)

        try file.prepareDatedHeader(header, now: timestamp)

        let rolled = try String(contentsOf: url, encoding: .utf8)
        #expect(rolled == header.line(.truncated, at: timestamp) + "recent\nlatest\n")
        #expect(rolled.utf8.count <= 128)
    }

    @Test func runtimeLoggerAddsHeaderToLegacyLogAndKeepsItAcrossLaunches() async throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("runtime.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "yesterday\n".write(to: logURL, atomically: true, encoding: .utf8)

        let updated = AppRuntimeLogger(logURL: logURL)
        let text = try #require(await updated.readDisplayText())
        #expect(text.hasPrefix(AppRuntimeLogger.header.prefix + "created "))
        #expect(text.split(separator: "\n").dropFirst() == ["yesterday"])
        let relaunched = AppRuntimeLogger(logURL: logURL)
        #expect(await relaunched.readDisplayText() == text)
    }

    @Test func runtimeLoggerWritesHumanReadableLocalTimestamps() async throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("runtime.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let logger = AppRuntimeLogger(logURL: logURL)
        let timestamp = Date(timeIntervalSince1970: 1_717_974_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .current
        formatter.dateFormat = "d MMMM yyyy 'at' HH:mm:ss z"
        let header = try #require(await logger.readDisplayText())
        #expect(header.hasPrefix(AppRuntimeLogger.header.prefix + "created "))

        logger.record("hello", timestamp: timestamp)

        let expected = header + "[\(formatter.string(from: timestamp))] hello\n"
        #expect(await logger.readDisplayText() == expected)
        #expect(try String(contentsOf: logURL, encoding: .utf8) == expected)
    }

    @Test func wallpaperHistoryLoggerAddsHeaderToLegacyLog() async throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("wallpaper-history.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacyEntry = "Photo ID OLD-ID/L0/001 was set as the wallpaper on 9 June 2026 at 13:16:18\n"
        try legacyEntry.write(to: logURL, atomically: true, encoding: .utf8)
        let logger = WallpaperHistoryLogger(logURL: logURL)

        let text = try #require(await logger.readDisplayText())
        #expect(text.hasPrefix(WallpaperHistoryLogger.header.prefix + "created "))
        #expect(text.hasSuffix("\n" + legacyEntry))
    }

    @Test func wallpaperHistoryLoggerDisplaysFileHeaderAndEntries() async throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("wallpaper-history.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let logger = WallpaperHistoryLogger(logURL: logURL)
        let timestamp = Date(timeIntervalSince1970: 1_717_974_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMMM yyyy 'at' HH:mm:ss"
        let header = try #require(await logger.readDisplayText())
        #expect(header.hasPrefix(WallpaperHistoryLogger.header.prefix + "created "))

        logger.recordWallpaperChange(photoName: "IMG_0001.HEIC created 1 Jan 2024 at 12:00:00, id: FIRST-ID/L0/001",
                                      screenName: "Screen 1",
                                      screenCount: 1,
                                      timestamp: timestamp)
        let expectedHistoryText = "Photo ID FIRST-ID/L0/001 was set as the wallpaper on \(formatter.string(from: timestamp)) (IMG_0001.HEIC created 1 Jan 2024 at 12:00:00)\n"
        #expect(await logger.readDisplayText() == header + expectedHistoryText)
        #expect(try String(contentsOf: logURL, encoding: .utf8) == header + expectedHistoryText)
    }

    @Test func historyAndRuntimeLogsRollAtOneMegabyteAndKeepTenRecentLines() async throws {
        let directory = temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtimeURL = directory.appendingPathComponent("runtime.log")
        let historyURL = directory.appendingPathComponent("wallpaper-history.log")
        let runtime = AppRuntimeLogger(logURL: runtimeURL)
        let history = WallpaperHistoryLogger(logURL: historyURL)
        let limit = 1024 * 1024
        let priorLines = (1...12).map { "Previous line \($0)" }
        let tail = priorLines.joined(separator: "\n") + "\n"
        for url in [runtimeURL, historyURL] {
            let header = try String(contentsOf: url, encoding: .utf8)
            let padding = String(repeating: "x", count: limit - header.utf8.count - tail.utf8.count - 1)
            try (header + padding + "\n" + tail).write(to: url, atomically: true, encoding: .utf8)
        }

        let beforeRollover = Date()
        runtime.record("new runtime entry")
        history.recordWallpaperDetails(photoName: "new-history-photo", screenName: "Screen 1",
                                       screenCount: 1, timestamp: beforeRollover)
        let runtimeText = try #require(await runtime.readDisplayText())
        let historyText = try #require(await history.readDisplayText())
        let afterRollover = Date()

        for (text, header) in [(runtimeText, AppRuntimeLogger.header), (historyText, WallpaperHistoryLogger.header)] {
            let lines = text.split(separator: "\n").map(String.init)
            let first = try #require(lines.first)
            let expectedHeaders = [beforeRollover, afterRollover].map { String(header.line(.truncated, at: $0).dropLast()) }
            #expect(expectedHeaders.contains(first))
            #expect(lines.dropFirst().dropLast() == priorLines.suffix(10))
            #expect(text.utf8.count <= limit)
        }
        #expect(runtimeText.split(separator: "\n").last?.hasSuffix("new runtime entry") == true)
        #expect(historyText.split(separator: "\n").last?.contains("new-history-photo") == true)
        let relaunchedRuntime = AppRuntimeLogger(logURL: runtimeURL)
        let relaunchedHistory = WallpaperHistoryLogger(logURL: historyURL)
        #expect(await relaunchedRuntime.readDisplayText() == runtimeText)
        #expect(await relaunchedHistory.readDisplayText() == historyText)
    }

    @Test func wallpaperHistoryEntryFormatterBuildsExpectedMultipleScreenLine() {
        let photoDescription = PhotoHistoryAssetDescriptionFormatter.string(filename: "IMG_4501.JPG",
                                                                            creationDateText: "22 Dec 2015 at 11:58:17",
                                                                            localIdentifier: "A43B9DD7-D57E-4B0A-A748-D46A11F7A839/L0/001")

        let line = WallpaperHistoryEntryFormatter.line(photoDescription: photoDescription,
                                                       screenName: "Screen 1",
                                                       screenCount: 2,
                                                       shownAtText: "10 June 2026 at 13:16:18")

        #expect(line == "Photo ID A43B9DD7-D57E-4B0A-A748-D46A11F7A839/L0/001 was set as the wallpaper for screen 1 on 10 June 2026 at 13:16:18 (IMG_4501.JPG created 22 Dec 2015 at 11:58:17)")
    }

    @Test func wallpaperHistoryEntryFormatterBuildsExpectedSingleScreenLine() {
        let photoDescription = PhotoHistoryAssetDescriptionFormatter.string(filename: "IMG_4501.JPG",
                                                                            creationDateText: "22 Dec 2015 at 11:58:17",
                                                                            localIdentifier: "A43B9DD7-D57E-4B0A-A748-D46A11F7A839/L0/001")

        let line = WallpaperHistoryEntryFormatter.line(photoDescription: photoDescription,
                                                       screenName: "Screen 1",
                                                       screenCount: 1,
                                                       shownAtText: "10 June 2026 at 13:16:18")

        #expect(line == "Photo ID A43B9DD7-D57E-4B0A-A748-D46A11F7A839/L0/001 was set as the wallpaper on 10 June 2026 at 13:16:18 (IMG_4501.JPG created 22 Dec 2015 at 11:58:17)")
    }

    @Test func photoHistoryAssetDescriptionFormatterIncludesFilenameCreationDateAndIdentifier() {
        let singleDigitDay = PhotoHistoryAssetDescriptionFormatter.string(filename: "DSCN2550.jpg",
                                                                          creationDateText: "1 May 2004 at 14:42:08",
                                                                          localIdentifier: "7")
        let twoDigitDay = PhotoHistoryAssetDescriptionFormatter.string(filename: "DSCN2550.jpg",
                                                                       creationDateText: "11 May 2004 at 14:42:08",
                                                                       localIdentifier: "7")

        #expect(singleDigitDay == "DSCN2550.jpg created 1 May 2004 at 14:42:08, id: 7")
        #expect(twoDigitDay == "DSCN2550.jpg created 11 May 2004 at 14:42:08, id: 7")
    }

    @Test func wallpaperHistoryLoggerSnapshotsCurrentWallpaperIdentifiersByScreen() {
        let logURL = temporaryTestDirectory().appendingPathComponent("wallpaper-history.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let logger = WallpaperHistoryLogger(logURL: logURL)
        let timestamp = Date(timeIntervalSince1970: 0)

        logger.recordWallpaperChange(photoName: "IMG_0002.HEIC created 2 Jan 2024 at 12:00:00, id: SECOND-ID/L0/001",
                                      screenName: "Screen 2",
                                      screenCount: 2,
                                      timestamp: timestamp)
        logger.recordWallpaperChange(photoName: "IMG_0001.HEIC created 1 Jan 2024 at 12:00:00, id: FIRST-ID/L0/001",
                                      screenName: "Screen 1",
                                      screenCount: 2,
                                      timestamp: timestamp)
        logger.recordWallpaperChange(photoName: "IMG_DUPLICATE.HEIC created 3 Jan 2024 at 12:00:00, id: FIRST-ID/L0/001",
                                      screenName: "Screen 3",
                                      screenCount: 3,
                                      timestamp: timestamp)

        #expect(logger.currentWallpaperIdentifiersSnapshot() == ["FIRST-ID/L0/001", "SECOND-ID/L0/001"])
        #expect(logger.currentWallpaperIdentifiersSnapshot(forScreenNumbers: [2]) == ["SECOND-ID/L0/001"])

        logger.recordWallpaperChange(photoName: "IMG_SINGLE.HEIC created 4 Jan 2024 at 12:00:00, id: SINGLE-ID/L0/001",
                                      screenName: "Screen 1",
                                      screenCount: 1,
                                      timestamp: timestamp)

        #expect(logger.currentWallpaperIdentifiersSnapshot() == ["SINGLE-ID/L0/001"])
    }

    @Test func wallpaperHistoryLoggerRestoresCurrentWallpaperIdentifiersFromPreviousSession() throws {
        let logURL = temporaryTestDirectory().appendingPathComponent("wallpaper-history.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let timestamp = Date(timeIntervalSince1970: 0)

        let firstSessionLogger = WallpaperHistoryLogger(logURL: logURL)
        firstSessionLogger.recordWallpaperChange(photoName: "IMG_0002.HEIC created 2 Jan 2024 at 12:00:00, id: SECOND-ID/L0/001",
                                                 screenName: "Screen 2",
                                                 screenCount: 2,
                                                 timestamp: timestamp)
        firstSessionLogger.recordWallpaperChange(photoName: "IMG_0001.HEIC created 1 Jan 2024 at 12:00:00, id: FIRST-ID/L0/001",
                                                 screenName: "Screen 1",
                                                 screenCount: 2,
                                                 timestamp: timestamp)

        let previousLog = try String(contentsOf: logURL, encoding: .utf8)
        let restoredLogger = WallpaperHistoryLogger(logURL: logURL)

        #expect(restoredLogger.currentWallpaperIdentifiersSnapshot() == ["FIRST-ID/L0/001", "SECOND-ID/L0/001"])
        #expect(restoredLogger.currentSessionWallpaperIdentifiersSnapshot().isEmpty)
        #expect(try String(contentsOf: logURL, encoding: .utf8) == previousLog)
    }

    @Test func wallpaperHistoryLoggerSnapshotsOnlyWallpapersSetInTheCurrentSession() {
        let logURL = temporaryTestDirectory().appendingPathComponent("wallpaper-history.log")
        defer { try? FileManager.default.removeItem(at: logURL.deletingLastPathComponent()) }
        let timestamp = Date(timeIntervalSince1970: 0)

        let firstSessionLogger = WallpaperHistoryLogger(logURL: logURL)
        firstSessionLogger.recordWallpaperChange(photoName: "IMG_OLD.HEIC created 1 Jan 2024 at 12:00:00, id: OLD-ID/L0/001",
                                                 screenName: "Screen 1",
                                                 screenCount: 1,
                                                 timestamp: timestamp)
        let currentSessionLogger = WallpaperHistoryLogger(logURL: logURL)
        currentSessionLogger.recordWallpaperChange(photoName: "IMG_NEW.HEIC created 2 Jan 2024 at 12:00:00, id: NEW-ID/L0/001",
                                                   screenName: "Screen 1",
                                                   screenCount: 1,
                                                   timestamp: timestamp)

        #expect(currentSessionLogger.currentWallpaperIdentifiersSnapshot() == ["NEW-ID/L0/001"])
        #expect(currentSessionLogger.currentSessionWallpaperIdentifiersSnapshot() == ["NEW-ID/L0/001"])
    }

}
