import Foundation
import AppKit

@MainActor
protocol WallpaperHistoryLogging {
    func rememberAppliedWallpaper(localIdentifier: String, displayIdentifier: String)
    func recordWallpaperDetails(photoName: String, screenName: String, screenCount: Int, timestamp: Date)
    func recordWallpaperChange(photoName: String, screenName: String, screenCount: Int, timestamp: Date)
    func openHistoryLog()
}

nonisolated struct PhotoHistoryAssetDescriptionFormatter {
    private init() {}

    private static let localIdentifierRegex = try! NSRegularExpression(
        pattern: #"(?:^|,\s*)id:\s*(\S+)\s*$"#
    )

    static func string(filename: String, creationDate: Date?, localIdentifier: String, dateFormatter: DateFormatter) -> String {
        string(filename: filename,
               creationDateText: creationDate.map { dateFormatter.string(from: $0) },
               localIdentifier: localIdentifier)
    }

    static func string(filename: String, creationDateText: String?, localIdentifier: String) -> String {
        let identifierText = "id: \(localIdentifier)"
        if let creationDateText {
            return "\(filename) created \(creationDateText), \(identifierText)"
        }
        return "\(filename), \(identifierText)"
    }

    static func localIdentifier(in photoDescription: String) -> String? {
        let matchRange = NSRange(photoDescription.startIndex..., in: photoDescription)
        if let match = localIdentifierRegex.firstMatch(in: photoDescription, range: matchRange),
           let identifierRange = Range(match.range(at: 1), in: photoDescription) {
            return normalizedIdentifier(String(photoDescription[identifierRange]))
        }

        return normalizedIdentifier(photoDescription)
    }

    private static func normalizedIdentifier(_ identifier: String) -> String? {
        let trimmedIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIdentifier.isEmpty else { return nil }
        guard trimmedIdentifier.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return trimmedIdentifier
    }
}

nonisolated struct WallpaperHistoryEntryFormatter {
    private init() {}

    private static let identifierMarker = "id:"

    static func line(photoDescription: String, screenName: String, screenCount: Int, timestamp: Date, dateFormatter: DateFormatter) -> String {
        line(photoDescription: photoDescription,
             screenName: screenName,
             screenCount: screenCount,
             shownAtText: dateFormatter.string(from: timestamp))
    }

    static func line(photoDescription: String, screenName: String, screenCount: Int, shownAtText: String) -> String {
        let components = photoComponents(from: photoDescription)
        let screenText = screenCount > 1 ? " for \(screenName.lowercased())" : ""
        let detailsText = components.details.map { " (\($0))" } ?? ""
        return "Photo ID \(components.identifier) was set as the wallpaper\(screenText) on \(shownAtText)\(detailsText)"
    }

    private static func photoComponents(from photoDescription: String) -> (identifier: String, details: String?) {
        guard let markerRange = photoDescription.range(of: identifierMarker) else {
            return (identifier: photoDescription, details: nil)
        }

        let identifier = photoDescription[markerRange.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let details = photoDescription[..<markerRange.lowerBound]
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        return (identifier: identifier, details: details.isEmpty ? nil : details)
    }
}

nonisolated func debugLog(_ message: @autoclosure () -> String, failure: AppFailure? = nil, error: Error? = nil) {
    let text = message()
    AppRuntimeLogger.shared.record(text)
    if let failure { AppErrorLogger.shared.record(failure, error: error) }

    #if DEBUG
    print(text)
    #endif
}

nonisolated struct DatedLogHeader {
    enum Event: String, Sendable {
        case created, truncated
    }

    let prefix: String

    init(_ title: String) {
        prefix = "\(title) - "
    }

    func line(_ event: Event, at date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        let minute = formatter.calendar.dateComponents(in: timeZone, from: date).minute
        let timeFormat = minute == 0 ? "ha" : "h:mma"
        formatter.dateFormat = "d MMMM yyyy 'at' \(timeFormat) (z)"
        let localTimestamp = formatter.string(from: date).replacingOccurrences(of: "(GMT+0)", with: "(GMT)")
        return "\(prefix)\(event.rawValue) \(localTimestamp)\n"
    }
}

/// Appends to a plain-text log file and keeps only a bounded recent tail before it grows without bound.
nonisolated final class BoundedLogFile {
    static let defaultMaxSizeBytes: UInt64 = 1024 * 1024
    static let defaultRetainedLineCount = 10

    private let logURL: URL
    private let fileManager: FileManager
    private let maxSizeBytes: UInt64
    private let retainedLineCount: Int
    private let headerPrefix: String?

    init(logURL: URL, fileManager: FileManager = .default, maxSizeBytes: UInt64,
         retainedLineCount: Int, headerPrefix: String? = nil) {
        self.logURL = logURL
        self.fileManager = fileManager
        self.maxSizeBytes = maxSizeBytes
        self.retainedLineCount = max(0, retainedLineCount)
        self.headerPrefix = headerPrefix
    }

    func append(_ text: String, initialContents: @autoclosure () -> String = "",
                rolloverHeader: @autoclosure () -> String = "") throws {
        try ensureLogFileExists(initialContents: initialContents())
        guard !text.isEmpty else { return }

        let data = Data(text.utf8)
        if try currentLogSize() + UInt64(data.count) > maxSizeBytes {
            try rotateAndAppend(data, header: rolloverHeader())
            return
        }
        let handle = try FileHandle(forWritingTo: logURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func rotateAndAppend(_ data: Data, header: String) throws {
        var rolled = Data(header.utf8)
        let requiredBytes = UInt64(rolled.count) + UInt64(data.count)
        guard requiredBytes <= maxSizeBytes else { return }

        var lines = try logLines()[...]
        if let headerPrefix, lines.first?.hasPrefix(headerPrefix) == true {
            lines.removeFirst()
        }
        var remainingBytes = maxSizeBytes - requiredBytes
        var retained: [Substring] = []
        for line in lines.suffix(retainedLineCount).reversed() {
            let lineBytes = UInt64(line.utf8.count) + 1
            guard lineBytes <= remainingBytes else { break }
            retained.append(line)
            remainingBytes -= lineBytes
        }
        for line in retained.reversed() {
            rolled.append(contentsOf: line.utf8)
            rolled.append(0x0A)
        }
        rolled.append(data)
        try rolled.write(to: logURL, options: .atomic)
    }

    func ensureLogFileExists(initialContents: @autoclosure () -> String = "") throws {
        let directoryURL = logURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: logURL.path) {
            try initialContents().write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    func prepareDatedHeader(_ header: DatedLogHeader, now: Date = Date(),
                            reformatLegacyHeader: ((Substring) -> String?)? = nil) throws {
        try ensureLogFileExists(initialContents: header.line(.created, at: now))
        let attributes = try fileManager.attributesOfItem(atPath: logURL.path)
        let size = attributes[.size] as? UInt64 ?? 0
        if size > maxSizeBytes {
            try rotateAndAppend(Data(), header: header.line(.truncated, at: now))
            return
        }

        // Earlier versions used a different header or wrote entries without one.
        let prefix = Data(header.prefix.utf8)
        let handle = try FileHandle(forReadingFrom: logURL)
        defer { try? handle.close() }
        guard try handle.read(upToCount: prefix.count) != prefix else { return }

        let existing = try Data(contentsOf: logURL)
        var contents: Data
        if let reformatLegacyHeader,
           let newline = existing.firstIndex(of: 0x0A),
           let firstLine = String(data: existing[..<newline], encoding: .utf8),
           let reformatted = reformatLegacyHeader(firstLine[...]) {
            contents = Data(reformatted.utf8)
            contents.append(existing[existing.index(after: newline)...])
        } else {
            let originalDate = attributes[.creationDate] as? Date
            let creationDate = size > 0 ? originalDate ?? now : now
            contents = Data(header.line(.created, at: creationDate).utf8)
            contents.append(existing)
        }
        if UInt64(contents.count) > maxSizeBytes {
            try rotateAndAppend(Data(), header: header.line(.truncated, at: now))
            return
        }
        try contents.write(to: logURL, options: .atomic)
    }

    private func logLines() throws -> [Substring] {
        let text = try String(contentsOf: logURL, encoding: .utf8)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private func currentLogSize() throws -> UInt64 {
        guard fileManager.fileExists(atPath: logURL.path) else { return 0 }
        let attributes = try fileManager.attributesOfItem(atPath: logURL.path)
        return attributes[.size] as? UInt64 ?? 0
    }
}

nonisolated enum AppLogStorage {
    static func directoryURL(fileManager: FileManager) -> URL {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return fileManager.temporaryDirectory
                .appendingPathComponent("photos-wallpaper-tests-\(getpid())", isDirectory: true)
                .appendingPathComponent("photos-wallpaper", isDirectory: true)
        }

        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
        return applicationSupport.appendingPathComponent("photos-wallpaper", isDirectory: true)
    }
}

/// Keeps refreshing an open log without reading it while its window is hidden or minimized.
@MainActor
final class PlainTextLogRefresher {
    private let waitForRefresh: @Sendable () async throws -> Void
    private var refreshTask: Task<Void, Never>?

    init(waitForRefresh: @escaping @Sendable () async throws -> Void = {
        try await Task.sleep(for: .seconds(1))
    }) {
        self.waitForRefresh = waitForRefresh
    }

    deinit {
        refreshTask?.cancel()
    }

    func follow(_ load: @escaping @Sendable () async -> String?,
                isVisible: @escaping () -> Bool,
                update: @escaping (String) -> Void) {
        stop()
        refreshTask = Task { [waitForRefresh] in
            while !Task.isCancelled {
                do { try await waitForRefresh() } catch { return }
                guard !Task.isCancelled else { return }
                // Visibility can return after minimization; only closing stops the follower.
                guard isVisible() else { continue }
                if let text = await load(), !Task.isCancelled { update(text) }
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }
}

@MainActor
private final class SearchableLogWindow: NSWindow, NSToolbarDelegate {
    private static let findItemIdentifier = NSToolbarItem.Identifier("Find")
    private let findMenu = NSMenu(title: "Find")

    func addFindToolbar(for textView: NSTextView) {
        findMenu.items = [
            findCommand("Find…", action: .showFindInterface, key: "f", target: textView),
            findCommand("Find Next", action: .nextMatch, key: "g", target: textView),
            // AppKit displays an uppercase key equivalent with the Shift modifier.
            findCommand("Find Previous", action: .previousMatch, key: "G", target: textView)
        ]

        let toolbar = NSToolbar(identifier: "LogWindow")
        toolbar.delegate = self
        self.toolbar = toolbar
        toolbarStyle = .unifiedCompact
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        findMenu.performKeyEquivalent(with: event) || super.performKeyEquivalent(with: event)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.findItemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.findItemIdentifier,
              let find = findMenu.item(withTag: NSTextFinder.Action.showFindInterface.rawValue) else { return nil }

        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = findMenu.title
        item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: findMenu.title)
        item.toolTip = "\(findMenu.title) (⌘F)"
        item.menu = findMenu
        item.showsIndicator = true
        item.target = find.target
        item.action = find.action
        item.tag = find.tag
        return item
    }

    private func findCommand(_ title: String, action: NSTextFinder.Action, key: String,
                             target: NSTextView) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: key)
        item.tag = action.rawValue
        item.target = target
        return item
    }
}

/// Shows plain-text app logs in a read-only window owned by Photos Wallpaper.
@MainActor
final class PlainTextLogWindow: NSObject, NSWindowDelegate {
    private let title: String
    private var window: NSWindow?
    private weak var textView: NSTextView?
    private let refresher = PlainTextLogRefresher()

    var isVisible: Bool { window?.isVisible == true }

    func follow(_ load: @escaping @Sendable () async -> String?) {
        refresher.follow(load,
                         isVisible: { [weak self] in self?.isVisible == true },
                         update: { [weak self] in self?.update(with: $0) })
    }

    func windowWillClose(_ notification: Notification) {
        refresher.stop()
    }

    init(title: String) {
        self.title = title
        super.init()
    }

    @MainActor
    func show(_ text: String) {
        if let window, window.isVisible, textView != nil {
            update(with: text)
            bringToFront(window)
            return
        }

        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let textView = makeTextView(text: text, font: font)
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView

        let window = SearchableLogWindow(contentViewController: NSViewController())
        window.title = title
        window.delegate = self
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentView = scrollView
        window.initialFirstResponder = textView
        window.addFindToolbar(for: textView)
        window.setContentSize(Self.windowSize(for: text, font: font))
        window.center()
        window.isReleasedWhenClosed = false
        bringToFront(window)

        self.textView = textView
        self.window = window
        scrollToBottomAfterLayout(textView)
    }

    @MainActor
    func update(with text: String) {
        guard let textView, window?.isVisible == true else { return }
        updateTextView(textView, with: text)
    }

    #if DEBUG
    @MainActor
    var displayedTextForTesting: String? {
        textView?.string
    }
    #endif

    private func makeTextView(text: String, font: NSFont) -> NSTextView {
        let textView = NSTextView()
        textView.string = text
        textView.font = font
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width, .height]
        return textView
    }

    @MainActor
    private func updateTextView(_ textView: NSTextView, with text: String) {
        let previousText = textView.string
        guard text != previousText else { return }
        let shouldFollowTail = textView.enclosingScrollView?.isFindBarVisible != true && isScrolledNearBottom(textView)
        let previousFirstVisibleCharacterIndex = firstVisibleCharacterIndex(in: textView)

        if text.hasPrefix(previousText) {
            let appendedText = String(text.dropFirst(previousText.count))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: textView.font ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.textColor
            ]
            textView.textStorage?.append(NSAttributedString(string: appendedText, attributes: attributes))
        } else {
            textView.string = text
        }

        if let textContainer = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: textContainer)
        }

        if shouldFollowTail {
            scrollToBottom(textView)
        } else if let previousFirstVisibleCharacterIndex {
            let characterIndex = min(previousFirstVisibleCharacterIndex, max((textView.string as NSString).length - 1, 0))
            textView.scrollRangeToVisible(NSRange(location: characterIndex, length: 0))
        }
    }

    @MainActor
    private func scrollToBottomAfterLayout(_ textView: NSTextView) {
        scrollToBottom(textView)
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            self.scrollToBottom(textView)
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                self.scrollToBottom(textView)
            }
        }
    }

    @MainActor
    private func scrollToBottom(_ textView: NSTextView) {
        if let textContainer = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: textContainer)
        }
        textView.scrollToEndOfDocument(nil)
        if let scrollView = textView.enclosingScrollView {
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    @MainActor
    private func isScrolledNearBottom(_ textView: NSTextView) -> Bool {
        let visibleRect = textView.visibleRect
        let distanceFromBottom = textView.bounds.maxY - visibleRect.maxY
        return distanceFromBottom < 40
    }

    @MainActor
    private func firstVisibleCharacterIndex(in textView: NSTextView) -> Int? {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }

        let glyphRange = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: textContainer)
        guard glyphRange.location != NSNotFound else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyphRange.location)
    }

    @MainActor
    private func bringToFront(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
    }

    @MainActor
    private static func windowSize(for text: String, font: NSFont) -> NSSize {
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1100, height: 800)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let longestLineWidth = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { NSString(string: String($0)).size(withAttributes: attributes).width }
            .max() ?? 0

        let desiredWidth = longestLineWidth + 80
        let width = min(max(desiredWidth, 760), visibleFrame.width - 80)
        let height = min(max(520, visibleFrame.height * 0.55), visibleFrame.height - 120)
        return NSSize(width: width, height: height)
    }
}

/// Appends a plain-text runtime log for diagnosing what the app did while running.
nonisolated final class AppRuntimeLogger: @unchecked Sendable {
    static let shared = AppRuntimeLogger()
    static let header = DatedLogHeader("Runtime log")

    private let logURL: URL
    private let readLog: @Sendable (URL) -> String?
    private let logFile: BoundedLogFile
    private let dateFormatter: DateFormatter
    @MainActor private var logWindow: PlainTextLogWindow?
    private let writeQueue = DispatchQueue(label: "photos-wallpaper.runtime-log")

    convenience init(fileManager: FileManager = .default,
                     maxLogSizeBytes: UInt64 = BoundedLogFile.defaultMaxSizeBytes,
                     retainedLineCount: Int = BoundedLogFile.defaultRetainedLineCount) {
        let directoryURL = AppLogStorage.directoryURL(fileManager: fileManager)
        let logURL = directoryURL.appendingPathComponent("runtime.log")
        self.init(logURL: logURL, fileManager: fileManager, maxLogSizeBytes: maxLogSizeBytes, retainedLineCount: retainedLineCount)
    }

    init(logURL: URL, fileManager: FileManager = .default,
         maxLogSizeBytes: UInt64 = BoundedLogFile.defaultMaxSizeBytes,
         retainedLineCount: Int = BoundedLogFile.defaultRetainedLineCount,
         readLog: @escaping @Sendable (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }) {
        self.logURL = logURL
        self.readLog = readLog
        self.logFile = BoundedLogFile(logURL: logURL, fileManager: fileManager, maxSizeBytes: maxLogSizeBytes,
                                      retainedLineCount: retainedLineCount, headerPrefix: Self.header.prefix)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .current
        formatter.dateFormat = "d MMMM yyyy 'at' HH:mm:ss z"
        self.dateFormatter = formatter

        do {
            try logFile.prepareDatedHeader(Self.header)
        } catch {
            #if DEBUG
            print("AppRuntimeLogger: failed to prepare the runtime log: \(error).")
            #endif
        }
    }

    func record(_ message: String, timestamp: Date = Date()) {
        writeQueue.async {
            self.write("[\(self.dateFormatter.string(from: timestamp))] \(message)\n")
        }
    }

    @MainActor
    func openRuntimeLog() {
        if logWindow == nil { logWindow = PlainTextLogWindow(title: "Photos Wallpaper Runtime Log") }
        Task { [self] in
            guard let text = await readDisplayText() else { return }
            logWindow?.show(text)
            logWindow?.follow { [weak self] in await self?.readDisplayText() }
        }
    }

    func readDisplayText() async -> String? {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                continuation.resume(returning: self.readLog(self.logURL))
            }
        }
    }

    #if DEBUG
    @MainActor
    var displayedRuntimeLogTextForTesting: String? {
        logWindow?.displayedTextForTesting
    }
    #endif

    private func write(_ text: String) {
        do {
            try logFile.append(text, initialContents: Self.header.line(.created),
                               rolloverHeader: Self.header.line(.truncated))
        } catch {
            #if DEBUG
            print("AppRuntimeLogger: failed to write to the runtime log: \(error).")
            #endif
        }
    }
}

/// Appends a plain-text history of wallpaper changes across app sessions.
nonisolated final class WallpaperHistoryLogger: @unchecked Sendable, WallpaperHistoryLogging {
    static let header = DatedLogHeader("Wallpaper history log")

    private let logURL: URL
    private let readLog: @Sendable (URL) -> String?
    private let logFile: BoundedLogFile
    private let currentWallpapersURL: URL
    private let fileManager: FileManager
    private let dateFormatter: DateFormatter
    private var currentWallpaperIdentifiersByScreen = [String: String]()
    private var currentSessionWallpaperIdentifiersByScreen = [String: String]()
    private let writeQueue = DispatchQueue(label: "photos-wallpaper.history-log")
    @MainActor private var historyWindow: PlainTextLogWindow?

    convenience init(fileManager: FileManager = .default,
                     maxLogSizeBytes: UInt64 = BoundedLogFile.defaultMaxSizeBytes,
                     retainedLineCount: Int = BoundedLogFile.defaultRetainedLineCount) {
        let directoryURL = AppLogStorage.directoryURL(fileManager: fileManager)
        let logURL = directoryURL.appendingPathComponent("wallpaper-history.log")
        let currentWallpapersURL = directoryURL.appendingPathComponent("current-wallpapers.json")
        self.init(logURL: logURL,
                  currentWallpapersURL: currentWallpapersURL,
                  fileManager: fileManager,
                  maxLogSizeBytes: maxLogSizeBytes,
                  retainedLineCount: retainedLineCount)
    }

    init(logURL: URL,
         currentWallpapersURL: URL? = nil,
         fileManager: FileManager = .default,
         maxLogSizeBytes: UInt64 = BoundedLogFile.defaultMaxSizeBytes,
         retainedLineCount: Int = BoundedLogFile.defaultRetainedLineCount,
         readLog: @escaping @Sendable (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }) {
        self.logURL = logURL
        self.readLog = readLog
        self.logFile = BoundedLogFile(logURL: logURL, fileManager: fileManager, maxSizeBytes: maxLogSizeBytes,
                                      retainedLineCount: retainedLineCount, headerPrefix: Self.header.prefix)
        self.currentWallpapersURL = currentWallpapersURL
            ?? logURL.deletingLastPathComponent().appendingPathComponent("current-wallpapers.json")
        self.fileManager = fileManager

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMMM yyyy 'at' HH:mm:ss"
        self.dateFormatter = formatter

        do {
            try logFile.prepareDatedHeader(Self.header)
        } catch {
            debugLog("WallpaperHistoryLogger: failed to prepare the history log: \(error).",
                     failure: .historyLogSetup, error: error)
        }
        loadPersistedCurrentWallpapers()
    }

    /// Kept for legacy history import/tests. Live applications use structured state plus details.
    func recordWallpaperChange(photoName: String, screenName: String, screenCount: Int, timestamp: Date) {
        writeQueue.sync {
            writeWallpaperChange(photoName: photoName, screenName: screenName, screenCount: screenCount, timestamp: timestamp)
            rememberCurrentWallpaper(photoName: photoName, screenName: screenName, screenCount: screenCount)
        }
    }

    func rememberAppliedWallpaper(localIdentifier: String, displayIdentifier: String) {
        writeQueue.sync {
            currentWallpaperIdentifiersByScreen[displayIdentifier] = localIdentifier
            currentSessionWallpaperIdentifiersByScreen[displayIdentifier] = localIdentifier
        }
        writeQueue.async { self.persistCurrentWallpapers() }
    }

    /// Metadata enrichment must never mutate the operational current-wallpaper state.
    func recordWallpaperDetails(photoName: String, screenName: String, screenCount: Int, timestamp: Date) {
        writeQueue.async {
            self.writeWallpaperChange(photoName: photoName, screenName: screenName,
                                      screenCount: screenCount, timestamp: timestamp)
        }
    }

    func currentWallpaperIdentifiersSnapshot() -> [String] {
        writeQueue.sync {
            identifiersSnapshot(from: currentWallpaperIdentifiersByScreen)
        }
    }

    func currentWallpaperIdentifiersSnapshot(forScreenNumbers screenNumbers: Set<Int>) -> [String] {
        writeQueue.sync {
            let identifiersByScreen = currentWallpaperIdentifiersByScreen.filter { screenName, _ in
                guard let screenNumber = Self.screenNumber(in: screenName) else { return false }
                return screenNumbers.contains(screenNumber)
            }
            return identifiersSnapshot(from: identifiersByScreen)
        }
    }

    func currentSessionWallpaperIdentifiersSnapshot() -> [String] {
        writeQueue.sync {
            identifiersSnapshot(from: currentSessionWallpaperIdentifiersByScreen)
        }
    }

    private func rememberCurrentWallpaper(photoName: String, screenName: String, screenCount: Int) {
        guard let identifier = PhotoHistoryAssetDescriptionFormatter.localIdentifier(in: photoName) else {
            debugLog("WallpaperHistoryLogger: could not remember current wallpaper identifier for \(screenName).")
            return
        }

        currentWallpaperIdentifiersByScreen = currentWallpaperIdentifiersByScreen.filter { screenName, _ in
            guard let screenNumber = Self.screenNumber(in: screenName) else { return true }
            return screenNumber <= screenCount
        }
        currentSessionWallpaperIdentifiersByScreen = currentSessionWallpaperIdentifiersByScreen.filter { screenName, _ in
            guard let screenNumber = Self.screenNumber(in: screenName) else { return true }
            return screenNumber <= screenCount
        }
        currentWallpaperIdentifiersByScreen[screenName] = identifier
        currentSessionWallpaperIdentifiersByScreen[screenName] = identifier
        persistCurrentWallpapers()
    }

    private func identifiersSnapshot(from identifiersByScreen: [String: String]) -> [String] {
        var seenIdentifiers = Set<String>()
        var identifiers: [String] = []
        for screenName in identifiersByScreen.keys.sorted(by: screenSortOrder) {
            guard let identifier = identifiersByScreen[screenName],
                  !seenIdentifiers.contains(identifier) else { continue }
            identifiers.append(identifier)
            seenIdentifiers.insert(identifier)
        }
        return identifiers
    }

    private func screenSortOrder(_ lhs: String, _ rhs: String) -> Bool {
        switch (Self.screenNumber(in: lhs), Self.screenNumber(in: rhs)) {
        case let (left?, right?):
            return left < right
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhs < rhs
        }
    }

    private static func screenNumber(in screenName: String) -> Int? {
        screenName
            .components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap(Int.init)
            .first
    }

    private func writeWallpaperChange(photoName: String, screenName: String, screenCount: Int, timestamp: Date) {
        do {
            let line = WallpaperHistoryEntryFormatter.line(photoDescription: photoName,
                                                           screenName: screenName,
                                                           screenCount: screenCount,
                                                           timestamp: timestamp,
                                                           dateFormatter: dateFormatter) + "\n"
            try logFile.append(line, initialContents: Self.header.line(.created),
                               rolloverHeader: Self.header.line(.truncated))
        } catch {
            debugLog("WallpaperHistoryLogger: failed to write a history entry: \(error).",
                     failure: .historyWrite, error: error)
        }
    }

    private func loadPersistedCurrentWallpapers() {
        do {
            guard fileManager.fileExists(atPath: currentWallpapersURL.path) else { return }
            let data = try Data(contentsOf: currentWallpapersURL)
            let persistedWallpapers = try JSONDecoder().decode([PersistedCurrentWallpaper].self, from: data)
            var identifiersByScreen = [String: String]()
            for wallpaper in persistedWallpapers {
                let screenName = wallpaper.screenName.trimmingCharacters(in: .whitespacesAndNewlines)
                let identifier = wallpaper.localIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !screenName.isEmpty, !identifier.isEmpty else { continue }
                identifiersByScreen[screenName] = identifier
            }
            currentWallpaperIdentifiersByScreen = identifiersByScreen
        } catch {
            debugLog("WallpaperHistoryLogger: failed to load the current wallpaper identifiers: \(error).",
                     failure: .currentWallpaperRead, error: error)
        }
    }

    private func persistCurrentWallpapers() {
        do {
            let directoryURL = currentWallpapersURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let wallpapers = currentWallpaperIdentifiersByScreen.keys
                .sorted(by: screenSortOrder)
                .compactMap { screenName -> PersistedCurrentWallpaper? in
                    guard let identifier = currentWallpaperIdentifiersByScreen[screenName] else { return nil }
                    return PersistedCurrentWallpaper(screenName: screenName, localIdentifier: identifier)
                }
            let data = try JSONEncoder().encode(wallpapers)
            try data.write(to: currentWallpapersURL, options: .atomic)
        } catch {
            debugLog("WallpaperHistoryLogger: failed to save the current wallpaper identifiers: \(error).",
                     failure: .currentWallpaperWrite, error: error)
        }
    }

    @MainActor
    func openHistoryLog() {
        if historyWindow == nil { historyWindow = PlainTextLogWindow(title: "Photos Wallpaper History") }
        Task { [self] in
            guard let text = await readDisplayText() else { return }
            historyWindow?.show(text)
            historyWindow?.follow { [weak self] in await self?.readDisplayText() }
        }
    }

    func readDisplayText() async -> String? {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                continuation.resume(returning: self.readLog(self.logURL))
            }
        }
    }

    #if DEBUG
    @MainActor
    var displayedHistoryTextForTesting: String? {
        historyWindow?.displayedTextForTesting
    }
    #endif
}

nonisolated private struct PersistedCurrentWallpaper: Codable {
    let screenName: String
    let localIdentifier: String
}
