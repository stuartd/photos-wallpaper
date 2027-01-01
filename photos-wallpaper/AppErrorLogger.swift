import AppKit
import Foundation
import MetricKit

/// Only fixed descriptions and numeric error codes may cross from the session log
/// into persistent storage. Even a system error's description can contain a photo URL.
nonisolated enum AppFailure: String, Sendable {
    case imageRequest = "Photos did not return a wallpaper image."
    case imageEncoding = "Could not encode the wallpaper as JPEG."
    case wallpaperFilename = "Could not create a wallpaper filename."
    case wallpaperUpdate = "Could not save or apply the wallpaper."
    case cycleTimeout = "Wallpaper change timed out."
    case cacheCleanup = "Could not remove a stale wallpaper."
    case classification = "Image classification failed."
    case classificationCache = "Could not save the image classification cache."
    case albumUpdate = "Could not add a wallpaper to the Photos album."
    case albumOpen = "Could not open the Photos album."
    case photosOpen = "Could not open Photos."
    case historyWrite = "Could not write wallpaper history."
    case historyLogSetup = "Could not prepare the wallpaper history log."
    case currentWallpaperRead = "Could not load the current wallpaper state."
    case currentWallpaperWrite = "Could not save the current wallpaper state."
    case loginItem = "Could not update Start at Login."
    case loginSession = "Could not identify the login session for scheduling."
    case shortcut = "Could not register the keyboard shortcut."
    case notification = "Could not schedule a notification."
    case privacySettings = "Could not open Photos privacy settings."
    case privacyDocument = "Could not load the privacy policy."
    case supportPage = "Could not open the support page."
}

nonisolated struct LogVersions: Codable, Sendable {
    let app: String
    let build: String
    let system: String

    static let unknown = Self(app: "?", build: "?", system: "?")

    static let current: Self = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return Self(app: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
                    system: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }()
}

/// MetricKit can deliver reports for an earlier build. Keep its versions and
/// numeric crash details, never the raw payload, call stack or exception text.
nonisolated struct CrashSummary: Sendable {
    let reportPeriodEnd: Date
    let versions: LogVersions
    let signal: Int?
    let exceptionType: Int?
    let exceptionCode: UInt64?

    var description: String {
        var fields = ["Crash reported by macOS", "report period ended \(reportPeriodEnd.ISO8601Format())"]
        if let signal { fields.append("signal \(signal)") }
        if let exceptionType { fields.append("exception \(exceptionType)") }
        if let exceptionCode { fields.append("code 0x\(String(exceptionCode, radix: 16))") }
        return fields.joined(separator: ", ")
    }
}

nonisolated final class AppErrorLogger: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = AppErrorLogger(directory: AppLogStorage.directoryURL(fileManager: .default))
    static let maxSizeBytes = BoundedLogFile.defaultMaxSizeBytes
    static let header = DatedLogHeader("Error log")
    private static let legacyHeaderPrefix = "Error log file "
    private let logURL: URL
    private let markerURL: URL
    private let file: BoundedLogFile
    private let versions: LogVersions
    private let queue = DispatchQueue(label: "photos-wallpaper.error-log")
    private var didPrepareLog = false
    @MainActor private var window: PlainTextLogWindow?

    init(directory: URL, versions: LogVersions = .current) {
        self.versions = versions
        logURL = directory.appendingPathComponent("errors.log")
        markerURL = directory.appendingPathComponent("session-running")
        file = BoundedLogFile(logURL: logURL, maxSizeBytes: Self.maxSizeBytes,
                              retainedLineCount: BoundedLogFile.defaultRetainedLineCount, headerPrefix: Self.header.prefix)
    }

    /// Only the instance holding the app lock starts a session. The shared logger
    /// lives until process exit, including during AppKit's termination notification.
    @MainActor
    func startMonitoring(center: NotificationCenter = .default,
                         subscribe: (MXMetricManagerSubscriber) -> Void = { MXMetricManager.shared.add($0) }) {
        beginSession()
        center.addObserver(self, selector: #selector(willTerminate(_:)),
                           name: NSApplication.willTerminateNotification, object: nil)
        subscribe(self)
    }

    func beginSession(now: Date = Date()) {
        queue.sync {
            do {
                try prepareLog(at: now)
                let previousVersions: LogVersions?
                if FileManager.default.fileExists(atPath: markerURL.path) {
                    // Earlier builds wrote an empty marker, so their version is unknown.
                    previousVersions = (try? JSONDecoder().decode(LogVersions.self, from: Data(contentsOf: markerURL)))
                        ?? .unknown
                } else {
                    previousVersions = nil
                }
                try JSONEncoder().encode(versions).write(to: markerURL, options: .atomic)
                if let previousVersions {
                    // This is the time of detection. Force Quit and power loss can also leave a marker.
                    try append("Detected an unexpected exit of the previous session.", at: now, versions: previousVersions)
                }
            } catch {
                debugLog("AppErrorLogger: could not start error logging: \(error).")
            }
        }
    }

    @objc private func willTerminate(_ notification: Notification) {
        endSession()
    }

    func endSession() {
        // Drain queued errors before marking the shutdown as clean.
        queue.sync {
            do { try FileManager.default.removeItem(at: markerURL) }
            catch { debugLog("AppErrorLogger: could not clear the session marker: \(error).") }
        }
    }

    func record(_ failure: AppFailure, error: Error? = nil, timestamp: Date = Date()) {
        let code = error.map { " (error \(($0 as NSError).code))" } ?? ""
        enqueue("Error: \(failure.rawValue)\(code)", at: timestamp, versions: versions)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                let metadata = crash.metaData
                let versions = LogVersions(app: crash.applicationVersion, build: metadata.applicationBuildVersion,
                                           system: metadata.osVersion)
                record(CrashSummary(reportPeriodEnd: payload.timeStampEnd, versions: versions,
                                    signal: crash.signal?.intValue, exceptionType: crash.exceptionType?.intValue,
                                    exceptionCode: crash.exceptionCode?.uint64Value))
            }
        }
    }

    func record(_ crash: CrashSummary, receivedAt: Date = Date()) {
        enqueue(crash.description, at: receivedAt, versions: crash.versions)
    }

    private func enqueue(_ message: String, at timestamp: Date, versions: LogVersions) {
        queue.async { [self] in
            do { try append(message, at: timestamp, versions: versions) }
            catch { debugLog("AppErrorLogger: could not write an entry: \(error).") }
        }
    }

    private func append(_ message: String, at timestamp: Date, versions: LogVersions) throws {
        if !didPrepareLog { try prepareLog(at: Date()) }
        try file.append("[\(timestamp.ISO8601Format())] [\(versions.app) (\(versions.build)), macOS \(versions.system)] \(message)\n",
                        initialContents: Self.header.line(.created),
                        rolloverHeader: Self.header.line(.truncated))
    }

    private func prepareLog(at now: Date) throws {
        try file.prepareDatedHeader(Self.header, now: now) { line in
            Self.reformatLegacyHeader(line, fallbackDate: now)
        }
        didPrepareLog = true
    }

    private static func reformatLegacyHeader(_ line: Substring, fallbackDate: Date) -> String? {
        guard line.hasPrefix(legacyHeaderPrefix) else { return nil }
        let fields = line.dropFirst(legacyHeaderPrefix.count).split(separator: " ", maxSplits: 2)
        guard fields.count == 3, fields[1] == "at",
              let event = DatedLogHeader.Event(rawValue: String(fields[0])) else { return nil }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss z 'on the' d MMMM yyyy"
        let date = formatter.date(from: String(fields[2])) ?? fallbackDate
        return header.line(event, at: date)
    }

    @MainActor
    func openErrorLog() {
        if window == nil { window = PlainTextLogWindow(title: "Photos Wallpaper Error Log") }
        Task { [self] in
            window?.show(await readDisplayText())
            window?.follow { [weak self] in await self?.readDisplayText() }
        }
    }

    func readDisplayText() async -> String {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let text = try? String(contentsOf: logURL, encoding: .utf8)
                continuation.resume(returning: text.map { $0.isEmpty ? "No errors recorded." : $0 }
                                    ?? "Could not read the error log.")
            }
        }
    }
}
