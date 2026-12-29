//
//  photos_wallpaperApp.swift
//  photos-wallpaper
//
//  Created by Stuart on 28/04/2026.
//

import SwiftUI
import Photos
import AppKit
import Combine
import Darwin

@MainActor
protocol AppModalWindowProviding {
    var hasModalWindow: Bool { get }
}

struct AppKitModalWindowProvider: AppModalWindowProviding {
    var hasModalWindow: Bool {
        NSApp.modalWindow != nil
    }
}

@MainActor
protocol FirstRunWelcomeScheduling {
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void)
}

struct MainQueueFirstRunWelcomeScheduler: FirstRunWelcomeScheduling {
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Task { @MainActor in
                action()
            }
        }
    }
}

@MainActor
final class FirstRunStartupController: ObservableObject {
    private static let initialWelcomeDelay: TimeInterval = 1
    private static let modalRetryDelay: TimeInterval = 0.5

    private let firstRunNotifier: FirstRunNotifier
    private let modalWindowProvider: AppModalWindowProviding
    private let welcomeScheduler: FirstRunWelcomeScheduling
    private var didScheduleWelcome = false

    init(firstRunNotifier: FirstRunNotifier? = nil,
         modalWindowProvider: AppModalWindowProviding? = nil,
         welcomeScheduler: FirstRunWelcomeScheduling? = nil) {
        self.firstRunNotifier = firstRunNotifier ?? FirstRunNotifier()
        self.modalWindowProvider = modalWindowProvider ?? AppKitModalWindowProvider()
        self.welcomeScheduler = welcomeScheduler ?? MainQueueFirstRunWelcomeScheduler()
    }

    func scheduleWelcomeIfNeeded() {
        guard !didScheduleWelcome else { return }
        didScheduleWelcome = true

        debugLog("FirstRunStartupController: scheduling first-run welcome.")
        scheduleWelcomeAttempt(after: Self.initialWelcomeDelay)
    }

    func dismissWelcomeIfPresented() {
        firstRunNotifier.dismissWelcomeIfPresented()
    }

    private func scheduleWelcomeAttempt(after delay: TimeInterval) {
        welcomeScheduler.schedule(after: delay) { [weak self] in
            self?.presentWelcomeWhenReady()
        }
    }

    private func presentWelcomeWhenReady() {
        guard !modalWindowProvider.hasModalWindow else {
            debugLog("FirstRunStartupController: delaying first-run welcome because a modal window is open.")
            scheduleWelcomeAttempt(after: Self.modalRetryDelay)
            return
        }

        firstRunNotifier.notifyIfNeeded()
    }
}

struct DiagnosticLogCommands: View {
    static let runtimeTitle = "Show Runtime Log"
    static let errorTitle = "Show Error Log"
    let showRuntime: () -> Void
    let showErrors: () -> Void

    var body: some View {
        let runtime = Button(Self.runtimeTitle, action: showRuntime)
        let errors = Button(Self.errorTitle, action: showErrors)
        if #available(macOS 15, *) {
            runtime.modifierKeyAlternate(.option) { errors }
        } else {
            runtime
            errors
        }
    }

    static func prepare(in menu: NSMenu) {
        if #unavailable(macOS 15) {
            prepareAlternate(in: menu)
        }
        guard menu.item(withTitle: errorTitle)?.isAlternate == true else { return }

        // The alternate's Option indicator needs space even before AppKit displays it.
        let width = menu.size.width
        if menu.minimumWidth < width {
            menu.minimumWidth = width
        }
    }

    // On macOS 14 SwiftUI builds both rows. Let AppKit swap them while Option
    // is held, keeping SwiftUI's original actions and enabled state.
    static func prepareAlternate(in menu: NSMenu) {
        guard let index = menu.items.firstIndex(where: { $0.title == runtimeTitle }),
              index + 1 < menu.numberOfItems, let alternate = menu.item(at: index + 1),
              alternate.title == errorTitle else { return }
        alternate.keyEquivalentModifierMask = .option
        alternate.isAlternate = true
    }
}

@main
/// The app is just a menu bar extra plus a long-lived controller.
///
/// `@StateObject` means SwiftUI creates the controller once for the app lifetime rather than
/// recreating it every time the menu UI is redrawn.
///
/// Quick SwiftUI glossary:
/// - `App`: the SwiftUI entry point, roughly comparable to the app delegate/bootstrap layer.
/// - `@StateObject`: "SwiftUI owns this reference-type object and should keep it alive for me."
/// - `Binding`: a two-way value connection, so UI changes update the model and model changes update
///   the UI.
struct photos_wallpaperApp: App {
    static let changeWallpaperMenuTitle = "Change Wallpaper Now"
    static let findCurrentWallpaperMenuTitle = "Find Current Wallpaper in Photos…"

    /// Retains the POSIX lock for the app lifetime.
    private let singleInstanceLock: SingleInstanceLock?
    @StateObject private var firstRunStartupController: FirstRunStartupController
    @StateObject private var cycleController: WallpaperCycleController
    @StateObject private var currentWallpaperAlbumController: CurrentWallpaperAlbumController
    @StateObject private var loginItemManager = LoginItemManager()
    @State private var pendingStartAtLoginPromptFrequency: CycleFrequency?
    @State private var isStartAtLoginPromptRetryScheduled = false
    private let historyLogger: WallpaperHistoryLogger
    private let runtimeLogger: AppRuntimeLogger
    private let documentOpener = AppDocumentOpener()
    @StateObject private var shortcutController: WallpaperShortcutController

    init() {
        self.singleInstanceLock = Self.acquireSingleInstanceLock()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            AppErrorLogger.shared.startMonitoring()
        }
        self.runtimeLogger = AppRuntimeLogger.shared

        let firstRunStartupController = FirstRunStartupController()
        let historyLogger = WallpaperHistoryLogger()
        let currentWallpaperAlbumController = CurrentWallpaperAlbumController(historyLogger: historyLogger)
        let cycleController = WallpaperCycleController(historyLogger: historyLogger)
        let shortcutController = WallpaperShortcutController(
            menuTitle: Self.changeWallpaperMenuTitle) { [weak firstRunStartupController, weak cycleController] in
                firstRunStartupController?.dismissWelcomeIfPresented()
                cycleController?.triggerNow()
            }
        _shortcutController = StateObject(wrappedValue: shortcutController)
        _firstRunStartupController = StateObject(wrappedValue: firstRunStartupController)
        self.historyLogger = historyLogger
        _currentWallpaperAlbumController = StateObject(wrappedValue: currentWallpaperAlbumController)
        _cycleController = StateObject(wrappedValue: cycleController)
        AppleScriptCommandCoordinator.shared.configure(
            currentWallpaperAlbumController: currentWallpaperAlbumController)
        firstRunStartupController.scheduleWelcomeIfNeeded()
    }

    private static func acquireSingleInstanceLock() -> SingleInstanceLock? {
        switch SingleInstanceLock.acquire() {
        case .acquired(let lock):
            debugLog("photos_wallpaperApp: acquired single-instance lock at \(lock.lockURL.path).")
            return lock
        case .alreadyLocked:
            ExistingAppInstanceActivator().activateExistingInstance()
            Darwin.exit(EXIT_SUCCESS)
        case .failed(let error):
            // Fail closed: shared logs/cache must never have two writers.
            NSLog("Photos Wallpaper could not acquire its instance lock: %@", error.localizedDescription)
            Darwin.exit(EXIT_FAILURE)
        }
    }

    var body: some Scene {
        MenuBarExtra("Photos Wallpaper", systemImage: "photo") {
            Button(Self.changeWallpaperMenuTitle) {
                prepareForUserInitiatedSurface()
                cycleController.triggerNow()
            }
            .keyboardShortcut(shortcutController.shortcut.keyEquivalent,
                              modifiers: shortcutController.shortcut.swiftUIModifiers)
            .disabled(isMenuInteractionDisabled)

            Picker("Set Schedule", selection: frequencyBinding) {
                Text("No Schedule").tag(Optional<CycleFrequency>.none)
                ForEach(CycleFrequency.allCases) { freq in
                    Text(freq.displayName).tag(Optional(freq))
                }
            }
            .pickerStyle(.menu)
            .disabled(isMenuInteractionDisabled)
            .onAppear {
                prepareForUserInitiatedSurface()
                loginItemManager.refreshStatus()
                promptToEnableStartAtLoginIfNeeded(for: cycleController.frequency)
            }
            .onChange(of: cycleController.isWaitingForPhotoAuthorization) { _, isWaiting in
                guard !isWaiting else { return }
                guard pendingStartAtLoginPromptFrequency != nil else { return }
                promptToEnableStartAtLoginIfNeeded(for: cycleController.frequency)
            }

            Divider()

            Button(Self.findCurrentWallpaperMenuTitle) {
                prepareForUserInitiatedSurface()
                currentWallpaperAlbumController.addCurrentWallpapersToAlbum()
            }
            .disabled(isMenuInteractionDisabled)

            Divider()

            Toggle("Start at Login", isOn: startAtLoginBinding)
                .disabled(isMenuInteractionDisabled)

            Button("Change Keyboard Shortcut…") {
                prepareForUserInitiatedSurface()
                shortcutController.showSettings()
            }
            .disabled(isMenuInteractionDisabled)

            Divider()

            Menu("Logs") {
                Button("Show Wallpaper History") {
                    prepareForUserInitiatedSurface()
                    historyLogger.openHistoryLog()
                }

                DiagnosticLogCommands {
                    prepareForUserInitiatedSurface()
                    runtimeLogger.openRuntimeLog()
                } showErrors: {
                    prepareForUserInitiatedSurface()
                    AppErrorLogger.shared.openErrorLog()
                }
            }
            .disabled(isMenuInteractionDisabled)

            Menu("Help") {
                Button("Contact Support…") {
                    prepareForUserInitiatedSurface()
                    documentOpener.openSupportPage()
                }

                Button("Privacy Policy") {
                    prepareForUserInitiatedSurface()
                    documentOpener.openPrivacyDocument()
                }
            }
            .disabled(isMenuInteractionDisabled)

            Button(AppAbout.title) {
                prepareForUserInitiatedSurface()
                documentOpener.openAboutPanel()
            }
            .disabled(isMenuInteractionDisabled)

            Divider()

            Button("Quit Photos Wallpaper") {
                NSApplication.shared.terminate(nil)
            }
            .disabled(isMenuInteractionDisabled)
        }
    }

    private var isMenuInteractionDisabled: Bool {
        currentWallpaperAlbumController.isBusy
            || currentWallpaperAlbumController.isPresentingAlert
            || currentWallpaperAlbumController.isWaitingForAuthorization
    }

    private var frequencyBinding: Binding<CycleFrequency?> {
        Binding(
            get: { cycleController.frequency },
            set: { newFrequency in
                prepareForUserInitiatedSurface()
                cycleController.frequency = newFrequency
                promptToEnableStartAtLoginIfNeeded(for: cycleController.frequency)
            }
        )
    }

    private var startAtLoginBinding: Binding<Bool> {
        Binding(
            get: { loginItemManager.isEnabled },
            set: { isEnabled in
                prepareForUserInitiatedSurface()
                loginItemManager.setEnabled(isEnabled)
            }
        )
    }

    private func prepareForUserInitiatedSurface() {
        firstRunStartupController.dismissWelcomeIfPresented()
    }

    private func promptToEnableStartAtLoginIfNeeded(for frequency: CycleFrequency?) {
        guard !cycleController.isWaitingForPhotoAuthorization else {
            pendingStartAtLoginPromptFrequency = frequency
            scheduleStartAtLoginPromptRetry()
            return
        }
        pendingStartAtLoginPromptFrequency = nil
        DispatchQueue.main.async {
            prepareForUserInitiatedSurface()
            loginItemManager.promptToEnableStartAtLogin(forSchedule: frequency?.rawValue)
        }
    }

    private func scheduleStartAtLoginPromptRetry() {
        guard !isStartAtLoginPromptRetryScheduled else { return }
        isStartAtLoginPromptRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            isStartAtLoginPromptRetryScheduled = false
            guard pendingStartAtLoginPromptFrequency != nil else { return }
            promptToEnableStartAtLoginIfNeeded(for: cycleController.frequency)
        }
    }
}
