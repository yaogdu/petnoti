import AppKit
import Foundation
import PetNotiCore
import SwiftUI

/// Isolated high-frequency ticker so 20fps progress updates ONLY re-render the 2pt hairline bar,
/// never invalidating SettingsWindowView or app list rows.
@MainActor
final class AutoFoldTicker: ObservableObject {
    @Published var progress: Double = 1.0
}

@MainActor
final class AppState: ObservableObject {
    @Published var config: PersistedConfig {
        didSet {
            if config.autoFoldSeconds == 0 && autoFoldTimer != nil {
                stopAutoFoldTimer()
                foldTicker.progress = 1.0
            }
            scheduleSaveConfig()
        }
    }

    @Published var queue: [NotificationItem] = []
    @Published var activeIndex: Int = 0
    @Published var quietItems: [NotificationItem] = []
    @Published var bubbleFolded: Bool = false
    @Published var quickPopoverOpen: Bool = false {
        didSet { handleQuickPopoverChange() }
    }
    @Published var petPaused: Bool = false
    @Published var fdaStatus: UsernotedAccessStatus = .authorized
    @Published var isUpdatingNativeBanner: Bool = false
    @Published var bannerActionError: String? = nil
    @Published var arrivalPulseToken: Int = 0
    @Published var quietWhisperText: String? = nil
    @Published var isHoveringBubble: Bool = false {
        didSet { handleHoverChange() }
    }
    @Published var statusMessage: String? = nil
    @Published var iconsByBundleId: [String: CGImage] = [:]

    let foldTicker = AutoFoldTicker()

    private let configKey = "com.toby.petnoti.config.v1"
    private let seenRequestIdsKey = "com.toby.petnoti.seenRequestIds.v2"
    private let watcher = UsernotedWatcher()
    private var observedStyles: [String: Int] = [:]
    /// Rolling 24h cache of delivered Calendar/Reminders event keys (`bundleId::iden::title::subtitle::body -> timestamp`)
    /// so macOS Calendar all-day events re-posted on iCloud sync / usernoted restart never spam the user repeatedly.
    private var seenRequestIds: [String: TimeInterval] = [:]
    private var inFlightBannerUpdates: [String: (bundleId: String, silenced: Bool, updateTrackedList: Bool)] = [:]
    private var pendingBannerUpdates: [String: (bundleId: String, silenced: Bool, updateTrackedList: Bool)] = [:]
    private var inFlightIconBundleIds: Set<String> = []
    private var completedIconBundleIds: Set<String> = []
    private var bannerUpdateGeneration: Int = 0
    private var hasAppliedStartupAutoSilence = false
    private var isDisplayAsleep = false
    private var workspaceActivateObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var autoFoldTimer: Timer?
    private var autoFoldRemaining: TimeInterval = 0
    private var autoFoldTickInterval: TimeInterval = 0.05
    private var saveTask: Task<Void, Never>?
    private var iconLoadTasks: [UUID: Task<Void, Never>] = [:]
    private var bannerUpdateTask: Task<Void, Never>?
    private var syncAppsTask: Task<Void, Never>?
    private var refreshPrefsTask: Task<Void, Never>?
    private var whisperTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    var onOpenSettings: (() -> Void)?
    var onAnchorOrLayoutChanged: (() -> Void)?
    var onMenuBarBadgeChanged: ((Int, PetKind) -> Void)?

    init() {
        if let data = UserDefaults.standard.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(PersistedConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = PersistedConfig.defaultConfig()
        }

        if let seenData = UserDefaults.standard.data(forKey: seenRequestIdsKey),
           let decodedSeen = try? JSONDecoder().decode([String: TimeInterval].self, from: seenData) {
            let cutoff = Date().timeIntervalSince1970 - 86_400
            self.seenRequestIds = decodedSeen.filter { $0.value >= cutoff }
        }

        // Check FDA synchronously on startup (<0.2ms) so onboarding never races against async watcher init
        self.fdaStatus = UsernotedDatabaseReader().checkAccess()

        setupWatcher()
        setupActiveAppObserver()
        syncMachineAppsAutomatically()
    }

    func shutdown() {
        watcher.stop()
        stopAutoFoldTimer()
        for task in iconLoadTasks.values { task.cancel() }
        iconLoadTasks.removeAll()
        bannerUpdateTask?.cancel()
        bannerUpdateTask = nil
        syncAppsTask?.cancel()
        refreshPrefsTask?.cancel()
        whisperTask?.cancel()
        toastTask?.cancel()
        pendingBannerUpdates.removeAll()
        if let obs = workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceActivateObserver = nil
        }
        if let obs = screenSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            screenSleepObserver = nil
        }
        if let obs = screenWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            screenWakeObserver = nil
        }

        // Atomically fence out any cancelled/stray silence tasks under NcPrefsReader.writeLock
        // and restore ALL apps PetNoti silenced (including any in-flight tasks that may have already written disk).
        var restoreIds = Set(config.silencedByPetNotiIds.map { $0.lowercased() })
        for (lower, _) in inFlightBannerUpdates {
            restoreIds.insert(lower)
        }
        inFlightBannerUpdates.removeAll()

        let restored = try? NcPrefsReader.markShuttingDownAndRestore(
            bundleIds: Array(restoreIds),
            restoreFlagsByLowerId: config.originalFlagsByBundleId,
            reloadDaemon: true
        )
        if restored != nil {
            if !restoreIds.isEmpty {
                var updatedRules = config.appRules
                for idx in updatedRules.indices where restoreIds.contains(updatedRules[idx].id) {
                    if updatedRules[idx].nativeHealth == .silent {
                        updatedRules[idx].nativeHealth = .doublePopBanner
                    }
                }
                config.appRules = updatedRules
            }
            config.silencedByPetNotiIds = []
            config.originalFlagsByBundleId = [:]
        }
        flushPendingSaveSynchronously()
    }

    func flushPendingSaveSynchronously() {
        saveTask?.cancel()
        saveTask = nil
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
        persistSeenRequestIds()
    }

    private func requestDedupeKey(for record: RawNotificationRecord) -> String? {
        NotificationRuleEngine.persistentDedupeKey(for: record)
    }

    private func recordSeenRequestId(for record: RawNotificationRecord) {
        guard let key = requestDedupeKey(for: record) else { return }
        let now = Date().timeIntervalSince1970
        seenRequestIds[key] = now
        pruneSeenRequestIdsIfNeeded(now: now)
        persistSeenRequestIds()
    }

    private func pruneSeenRequestIdsIfNeeded(now: TimeInterval) {
        guard seenRequestIds.count > 500 else { return }
        let cutoff = now - 86_400
        seenRequestIds = seenRequestIds.filter { $0.value >= cutoff }
        if seenRequestIds.count > 500 {
            let newest = seenRequestIds.sorted { $0.value > $1.value }.prefix(400)
            seenRequestIds = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
    }

    private func persistSeenRequestIds() {
        if let data = try? JSONEncoder().encode(seenRequestIds) {
            UserDefaults.standard.set(data, forKey: seenRequestIdsKey)
        }
    }

    private func handleQuickPopoverChange() {
        if quickPopoverOpen {
            isHoveringBubble = false
            autoFoldTimer?.invalidate()
            autoFoldTimer = nil
        } else if !bubbleFolded && !queue.isEmpty && config.autoFoldSeconds > 0 {
            startAutoFoldTimer()
        }
    }

    /// Preloads app icons on a background thread without cancelling earlier in-flight batches
    /// and only marks IDs completed after their lookup finishes.
    func preloadIconsInBackground(for rules: [AppRule]) {
        let missing = rules
            .filter {
                iconsByBundleId[$0.id] == nil
                    && !completedIconBundleIds.contains($0.id)
                    && !inFlightIconBundleIds.contains($0.id)
            }
            .map { ($0.id, $0.bundleId) }
        guard !missing.isEmpty else { return }

        let batchIds = missing.map { $0.0 }
        for lower in batchIds {
            inFlightIconBundleIds.insert(lower)
        }

        let taskId = UUID()
        let task = Task.detached(priority: .utility) {
            var loaded: [String: CGImage] = [:]
            for (lower, bid) in missing {
                if Task.isCancelled { return }
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid),
                   let cg = Self.rasterizeSmallIcon(forAppPath: url.path, pixelSize: 52) {
                    loaded[lower] = cg
                }
            }
            let snapshot = loaded
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.iconLoadTasks.removeValue(forKey: taskId)
                for lower in batchIds {
                    self.inFlightIconBundleIds.remove(lower)
                    self.completedIconBundleIds.insert(lower)
                }
                if !snapshot.isEmpty {
                    self.iconsByBundleId.merge(snapshot) { current, _ in current }
                }
            }
        }
        iconLoadTasks[taskId] = task
    }

    /// Pre-decodes & downscales an app's .icns into a flat 52x52px (2x Retina 26pt) RGBA CGImage on a background thread
    /// so scrolling 120+ rows never decodes multi-MB 1024x1024 .icns representations on the Main Thread.
    nonisolated private static func rasterizeSmallIcon(forAppPath path: String, pixelSize: Int) -> CGImage? {
        let icon = NSWorkspace.shared.icon(forFile: path)
        var proposed = NSRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize))
        guard let src = icon.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            return nil
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return src
        }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        return ctx.makeImage() ?? src
    }

    func togglePetPaused(_ paused: Bool) {
        petPaused = paused
        if paused {
            bubbleFolded = true
            isHoveringBubble = false
            stopAutoFoldTimer()
            // Cancel any queued silences and restore both tracked and currently-silencing apps
            for (lower, pending) in pendingBannerUpdates where pending.silenced {
                pendingBannerUpdates.removeValue(forKey: lower)
            }
            var toRestore = Set(config.silencedByPetNotiIds.map { $0.lowercased() })
            for (lower, active) in inFlightBannerUpdates where active.silenced {
                toRestore.insert(lower)
            }
            if !toRestore.isEmpty {
                setNativeBannersSilenced(false, for: Array(toRestore), updateTrackedList: false)
            }
        } else {
            if config.autoSilenceMasterEnabled {
                let previouslySilenced = Set(config.silencedByPetNotiIds.map { $0.lowercased() })
                let targets = config.appRules
                    .filter {
                        $0.takenOver
                            && $0.nativeHealth != .disabled
                            && ($0.nativeHealth == .doublePopBanner || previouslySilenced.contains($0.id) || needsSilenceOnTakeover($0))
                    }
                    .map { $0.bundleId }
                if !targets.isEmpty {
                    setNativeBannersSilenced(true, for: targets, updateTrackedList: true)
                }
            }
        }
        onAnchorOrLayoutChanged?()
    }

    /// When the user switches to an app (via Cmd+Tab, Dock, or clicking the pet bubble),
    /// automatically clear all unread pet alerts belonging to that app.
    private func setupActiveAppObserver() {
        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.dismissAll(forBundleId: bid)
            }
        }
        screenSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = true
            }
        }
        screenWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
            }
        }
    }

    var currentItem: NotificationItem? {
        guard !queue.isEmpty else { return nil }
        let idx = min(max(0, activeIndex), queue.count - 1)
        return queue[idx]
    }

    var currentMood: AlertLevel? {
        guard let item = currentItem else { return nil }
        return item.level
    }

    var conflictAppCount: Int {
        guard !petPaused else { return 0 }
        return config.appRules.filter { $0.takenOver && $0.nativeHealth == .doublePopBanner }.count
    }

    /// Master switch: silences native banners for ALL taken-over apps in one click (zero Shortcuts, zero popups),
    /// and cleanly restores ONLY the apps PetNoti silenced when turned off!
    func setAutoSilenceMasterEnabled(_ enable: Bool) {
        config.autoSilenceMasterEnabled = enable

        if enable {
            guard !petPaused else {
                showToast("防双弹总开关已开启（恢复值守后生效）")
                return
            }
            let targets = config.appRules
                .filter { $0.takenOver && $0.nativeHealth == .doublePopBanner }
                .map { $0.bundleId }
            if targets.isEmpty {
                showToast("防双弹总开关已开启 · 当前所有接管应用均已静默")
                return
            }
            setNativeBannersSilenced(true, for: targets, updateTrackedList: true)
        } else {
            for (lower, pending) in pendingBannerUpdates where pending.silenced {
                pendingBannerUpdates.removeValue(forKey: lower)
            }
            var toRestore = Set(config.silencedByPetNotiIds.map { $0.lowercased() })
            for (lower, active) in inFlightBannerUpdates where active.silenced {
                toRestore.insert(lower)
            }
            if toRestore.isEmpty {
                showToast("防双弹总开关已关闭")
                return
            }
            setNativeBannersSilenced(false, for: Array(toRestore), updateTrackedList: true)
        }
    }

    private func isSilencedOrSilencing(_ lower: String) -> Bool {
        config.silencedByPetNotiIds.contains(where: { $0.lowercased() == lower })
            || pendingBannerUpdates[lower]?.silenced == true
            || inFlightBannerUpdates[lower]?.silenced == true
    }

    private func needsSilenceOnTakeover(_ rule: AppRule) -> Bool {
        let lower = rule.id
        return rule.nativeHealth == .doublePopBanner
            || pendingBannerUpdates[lower]?.silenced == false
            || inFlightBannerUpdates[lower]?.silenced == false
    }

    /// Bulk-toggles takeover for a set of apps in one click (and batch-silences/restores native banners
    /// doing only one plist write + one usernoted reload). Restores silenced apps on untakeover even if
    /// Master Switch is OFF so notifications can never be black-holed.
    func setTakeoverForApps(ids: [String], takenOver: Bool) {
        let idSet = Set(ids.map { $0.lowercased() })
        guard !idSet.isEmpty else { return }

        var updated = config.appRules
        var toSilence: [String] = []
        var toRestore: [String] = []

        for idx in updated.indices where idSet.contains(updated[idx].id) {
            let lower = updated[idx].id
            if updated[idx].takenOver != takenOver {
                updated[idx].takenOver = takenOver
            }
            if petPaused {
                // Native banners are already restored while paused; clean up tracking so shutdown() never touches untaken apps
                if !takenOver {
                    config.silencedByPetNotiIds.removeAll { $0.lowercased() == lower }
                    config.originalFlagsByBundleId.removeValue(forKey: lower)
                }
                continue
            }
            if takenOver {
                if config.autoSilenceMasterEnabled {
                    if pendingBannerUpdates[lower]?.silenced == false && inFlightBannerUpdates[lower] == nil {
                        pendingBannerUpdates.removeValue(forKey: lower)
                    } else if needsSilenceOnTakeover(updated[idx]) {
                        toSilence.append(updated[idx].bundleId)
                    }
                }
            } else {
                // ALWAYS restore native banners when untaking an app that PetNoti silenced or is silencing
                if pendingBannerUpdates[lower]?.silenced == true
                    && inFlightBannerUpdates[lower]?.silenced != true
                    && !config.silencedByPetNotiIds.contains(where: { $0.lowercased() == lower }) {
                    pendingBannerUpdates.removeValue(forKey: lower)
                } else if isSilencedOrSilencing(lower) {
                    toRestore.append(updated[idx].bundleId)
                }
            }
        }

        config.appRules = updated

        if takenOver && !toSilence.isEmpty {
            setNativeBannersSilenced(true, for: toSilence)
        } else if !takenOver && !toRestore.isEmpty {
            setNativeBannersSilenced(false, for: toRestore)
        } else {
            showToast(takenOver ? "已一键接管 \(idSet.count) 个应用" : "已取消接管 \(idSet.count) 个应用")
        }
    }

    /// Called when an individual app's takeover toggle changes in Settings.
    /// Handles rapid ON->OFF / OFF->ON toggles against in-flight and queued updates so notifications are never black-holed.
    func handleAppTakeoverToggled(bundleId: String, nowTakenOver: Bool) {
        let lower = bundleId.lowercased()
        if petPaused {
            // Native banners are already restored while paused; drop tracking so shutdown() never overwrites an untaken app
            if !nowTakenOver {
                config.silencedByPetNotiIds.removeAll { $0.lowercased() == lower }
                config.originalFlagsByBundleId.removeValue(forKey: lower)
            }
            return
        }

        if nowTakenOver {
            guard config.autoSilenceMasterEnabled else { return }
            if pendingBannerUpdates[lower]?.silenced == false && inFlightBannerUpdates[lower] == nil {
                pendingBannerUpdates.removeValue(forKey: lower)
                return
            }
            if let rule = config.appRules.first(where: { $0.id == lower }), needsSilenceOnTakeover(rule) {
                setNativeBannersSilenced(true, for: [bundleId], updateTrackedList: true)
            }
        } else {
            // ALWAYS restore native banners if PetNoti silenced or is actively silencing this app (even if Master Switch is OFF)
            if pendingBannerUpdates[lower]?.silenced == true
                && inFlightBannerUpdates[lower]?.silenced != true
                && !config.silencedByPetNotiIds.contains(where: { $0.lowercased() == lower }) {
                pendingBannerUpdates.removeValue(forKey: lower)
                return
            }
            if isSilencedOrSilencing(lower) {
                setNativeBannersSilenced(false, for: [bundleId], updateTrackedList: true)
            }
        }
    }

    /// Automatically silences (or restores) native macOS banners by updating group.com.apple.usernoted.plist
    /// and restarting usernoted. Mutates silencedByPetNotiIds/originalFlagsByBundleId ONLY after write succeeds.
    func setNativeBannersSilenced(_ silenced: Bool, for bundleIds: [String], updateTrackedList: Bool = true) {
        guard !bundleIds.isEmpty else { return }
        if silenced && petPaused {
            showToast("小宠物已暂停值守，恢复值守后再静默原横幅")
            return
        }

        if isUpdatingNativeBanner {
            for bid in bundleIds {
                pendingBannerUpdates[bid.lowercased()] = (bundleId: bid, silenced: silenced, updateTrackedList: updateTrackedList)
            }
            return
        }

        isUpdatingNativeBanner = true
        bannerUpdateGeneration += 1
        bannerActionError = nil
        inFlightBannerUpdates = Dictionary(
            bundleIds.map { ($0.lowercased(), (bundleId: $0, silenced: silenced, updateTrackedList: updateTrackedList)) },
            uniquingKeysWith: { _, new in new }
        )

        let restoreFlagsSnapshot = silenced ? [:] : config.originalFlagsByBundleId

        bannerUpdateTask = Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return }
            do {
                let result = try NcPrefsReader.setNativeBannerSilenced(
                    silenced,
                    for: bundleIds,
                    restoreFlagsByLowerId: restoreFlagsSnapshot,
                    reloadDaemon: true
                )
                try? await Task.sleep(for: .milliseconds(350))
                if Task.isCancelled { return }
                let freshPrefs = NcPrefsReader.readAll()

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.inFlightBannerUpdates.removeAll()
                    self.bannerUpdateTask = nil
                    self.bannerUpdateGeneration += 1

                    if updateTrackedList {
                        if silenced {
                            var tracked = Set(self.config.silencedByPetNotiIds.map { $0.lowercased() })
                            for (lower, prevFlags) in result.previousFlagsByLowerId {
                                tracked.insert(lower)
                                // Preserve the earliest original flags (e.g. Calendar style=2) across silence cycles
                                if self.config.originalFlagsByBundleId[lower] == nil {
                                    self.config.originalFlagsByBundleId[lower] = prevFlags
                                }
                            }
                            self.config.silencedByPetNotiIds = Array(tracked)
                        } else {
                            let restoreSet = Set(bundleIds.map { $0.lowercased() })
                            self.config.silencedByPetNotiIds.removeAll { restoreSet.contains($0.lowercased()) }
                            for lower in restoreSet {
                                self.config.originalFlagsByBundleId.removeValue(forKey: lower)
                            }
                        }
                    }

                    for bid in bundleIds {
                        self.observedStyles.removeValue(forKey: bid.lowercased())
                    }
                    var updated = self.config.appRules
                    var changed = false
                    for idx in updated.indices {
                        let lower = updated[idx].id
                        let newHealth: NativeBannerHealth
                        if let info = freshPrefs[lower] {
                            newHealth = info.health
                        } else if bundleIds.contains(where: { $0.lowercased() == lower }) {
                            newHealth = silenced ? .silent : .doublePopBanner
                        } else {
                            continue
                        }
                        if updated[idx].nativeHealth != newHealth {
                            updated[idx].nativeHealth = newHealth
                            changed = true
                        }
                    }
                    if changed {
                        self.config.appRules = updated
                    }
                    self.isUpdatingNativeBanner = false
                    self.showToast(silenced ? "已自动静默 \(result.modifiedCount) 个应用的原生横幅" : "已恢复 \(result.modifiedCount) 个应用的原生横幅")
                    self.drainPendingBannerUpdates()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.inFlightBannerUpdates.removeAll()
                    self.bannerUpdateTask = nil
                    self.bannerUpdateGeneration += 1
                    self.isUpdatingNativeBanner = false
                    self.bannerActionError = error.localizedDescription
                    self.showToast("自动修改失败：\(error.localizedDescription)")
                    self.drainPendingBannerUpdates()
                }
            }
        }
    }

    private func drainPendingBannerUpdates() {
        guard !isUpdatingNativeBanner, !pendingBannerUpdates.isEmpty else { return }
        let items = Array(pendingBannerUpdates.values)
        guard let first = items.first else { return }

        // Only batch items with identical (silenced, updateTrackedList) semantics so pause-restore never corrupts untakeover tracking
        let batch = items.filter { $0.silenced == first.silenced && $0.updateTrackedList == first.updateTrackedList }
        for item in batch {
            pendingBannerUpdates.removeValue(forKey: item.bundleId.lowercased())
        }
        setNativeBannersSilenced(
            first.silenced,
            for: batch.map { $0.bundleId },
            updateTrackedList: first.updateTrackedList
        )
    }

    func silenceAllConflictingApps() {
        guard !petPaused else {
            showToast("小宠物已暂停值守，恢复值守后再静默原横幅")
            return
        }
        let targets = config.appRules
            .filter { $0.takenOver && $0.nativeHealth == .doublePopBanner }
            .map { $0.bundleId }
        setNativeBannersSilenced(true, for: targets)
    }

    // MARK: - Automatic Machine-Wide App Discovery (Zero Manual Adding)

    /// Automatically discovers all real notification-capable apps on this Mac off the main thread from:
    /// 1) Live usernoted / ncprefs registry (apps that actually registered for macOS notifications)
    /// 2) Installed apps in /Applications & ~/Applications
    /// Filters out internal system daemons (_system_center_ etc.) and preserves user customizations.
    func syncMachineAppsAutomatically() {
        let takeOverUnknown = config.takeOverUnknownAppsByDefault
        let observedSnapshot = observedStyles
        let startBannerGen = bannerUpdateGeneration
        syncAppsTask?.cancel()
        syncAppsTask = Task.detached(priority: .utility) {
            struct DiscoveredApp: Sendable {
                let bundleId: String
                let displayName: String
                let takenOverByDefault: Bool
                let nativeHealth: NativeBannerHealth
                let colorHex: String
            }

            let prefs = NcPrefsReader.readAll()
            if Task.isCancelled { return }

            func isRealUserApp(bundleId: String, appPath: String?) -> Bool {
                let lower = bundleId.lowercased()
                if lower.isEmpty || lower == "com.toby.petnoti" { return false }
                if lower.hasPrefix("_system_center_:") || lower.hasPrefix("com.apple.system") { return false }
                if lower.contains("agent") || lower.contains("helper") || lower.contains("daemon") || lower.contains("xpc") {
                    return false
                }
                if let p = appPath, p.hasSuffix(".app") { return true }
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId),
                   url.path.hasSuffix(".app") {
                    return true
                }
                return false
            }

            func resolveName(bundleId: String) -> String {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId),
                   let bundle = Bundle(url: url),
                   let name = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) {
                    return name
                }
                return NotificationRuleEngine.prettyName(from: bundleId)
            }

            var seen = Set<String>()
            var discovered: [DiscoveredApp] = []

            for (lower, info) in prefs {
                if Task.isCancelled { return }
                guard isRealUserApp(bundleId: info.bundleId, appPath: info.path) else { continue }
                seen.insert(lower)
                let health = NcPrefsReader.classifyHealth(
                    auth: info.auth,
                    flags: info.flags,
                    observedStyle: observedSnapshot[lower]
                )
                discovered.append(DiscoveredApp(
                    bundleId: info.bundleId,
                    displayName: resolveName(bundleId: info.bundleId),
                    takenOverByDefault: takeOverUnknown && health != .disabled,
                    nativeHealth: health,
                    colorHex: Self.deterministicColorHex(for: lower)
                ))
            }

            let fm = FileManager.default
            let appDirs = [
                "/Applications",
                (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
            ]
            for dir in appDirs {
                if Task.isCancelled { return }
                guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for item in items where item.hasSuffix(".app") {
                    if Task.isCancelled { return }
                    let fullPath = (dir as NSString).appendingPathComponent(item)
                    guard let bundle = Bundle(path: fullPath),
                          let bid = bundle.bundleIdentifier, !bid.isEmpty else { continue }
                    let lower = bid.lowercased()
                    if seen.contains(lower) || lower == "com.toby.petnoti" { continue }
                    seen.insert(lower)
                    let name = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                        ?? (item as NSString).deletingPathExtension
                    discovered.append(DiscoveredApp(
                        bundleId: bid,
                        displayName: name,
                        takenOverByDefault: false,
                        nativeHealth: .unknown,
                        colorHex: Self.deterministicColorHex(for: lower)
                    ))
                }
            }

            // Re-read fresh prefs after slow /Applications scan so we never clobber recent banner edits
            let finalPrefs = NcPrefsReader.readAll()
            let finalDiscovered = discovered
            await MainActor.run { [weak self] in
                guard let self else { return }
                var existingById: [String: Int] = [:]
                for (idx, rule) in self.config.appRules.enumerated() {
                    existingById[rule.id] = idx
                }
                var updated = self.config.appRules

                // Update health for existing rules ONLY if no banner update ran during the scan
                if self.bannerUpdateGeneration == startBannerGen && !self.isUpdatingNativeBanner {
                    for idx in updated.indices {
                        let lower = updated[idx].id
                        let style = self.observedStyles[lower]
                        if let info = finalPrefs[lower] {
                            updated[idx].nativeHealth = NcPrefsReader.classifyHealth(
                                auth: info.auth,
                                flags: info.flags,
                                observedStyle: style
                            )
                        } else if let style {
                            updated[idx].nativeHealth = style == 0 ? .silent : .doublePopBanner
                        }
                    }
                }

                // Append newly discovered apps without touching user customizations
                for item in finalDiscovered {
                    let lower = item.bundleId.lowercased()
                    guard existingById[lower] == nil else { continue }
                    let rule = AppRule(
                        bundleId: item.bundleId,
                        displayName: item.displayName,
                        takenOver: item.takenOverByDefault,
                        mode: .normal,
                        nativeHealth: item.nativeHealth,
                        colorHex: item.colorHex
                    )
                    existingById[lower] = updated.count
                    updated.append(rule)
                }

                if updated != self.config.appRules {
                    self.config.appRules = updated
                }
                self.preloadIconsInBackground(for: self.config.appRules)

                // On first launch sync, automatically re-silence taken-over apps restored on previous clean quit.
                // Check live finalPrefs directly so a concurrent banner update never causes startup auto-silence to be skipped.
                if !self.hasAppliedStartupAutoSilence && self.fdaStatus == .authorized {
                    self.hasAppliedStartupAutoSilence = true
                    if self.config.autoSilenceMasterEnabled && !self.petPaused {
                        let targets = self.config.appRules
                            .filter { rule in
                                guard rule.takenOver else { return false }
                                let liveHealth = finalPrefs[rule.id]?.health ?? rule.nativeHealth
                                return liveHealth == .doublePopBanner
                            }
                            .map { $0.bundleId }
                        if !targets.isEmpty {
                            self.setNativeBannersSilenced(true, for: targets, updateTrackedList: true)
                        }
                    }
                }
            }
        }
    }

    nonisolated private static func deterministicColorHex(for lowerId: String) -> String {
        let palette = ["#2b63c9", "#22a055", "#d94e34", "#7c4dff", "#c97d1d", "#2488d8"]
        var hash = 0
        for scalar in lowerId.unicodeScalars {
            hash = (hash &* 31 &+ Int(scalar.value)) & 0x7fffffff
        }
        return palette[hash % palette.count]
    }

    // MARK: - Watcher & System Sync

    private func setupWatcher() {
        watcher.onAccessChange = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.fdaStatus != status
                self.fdaStatus = status
                if changed && status == .authorized {
                    self.syncMachineAppsAutomatically()
                }
            }
        }

        watcher.onNewRecords = { [weak self] records, styles in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observedStyles.merge(styles) { _, new in new }
                self.refreshNcPrefsHealth()
                for record in records {
                    self.ingest(rawRecord: record)
                }
            }
        }

        watcher.onSeedBaselineRecords = { [weak self] records in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date().timeIntervalSince1970
                var added = false
                for record in records {
                    if let key = self.requestDedupeKey(for: record), self.seenRequestIds[key] == nil {
                        self.seenRequestIds[key] = now
                        added = true
                    }
                }
                if added {
                    self.pruneSeenRequestIdsIfNeeded(now: now)
                    self.persistSeenRequestIds()
                }
            }
        }

        watcher.onManualPreviewRecords = { [weak self] records, styles in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observedStyles.merge(styles) { _, new in new }
                self.refreshNcPrefsHealth()
                for record in records {
                    self.ingest(rawRecord: record, isManualPreview: true)
                }
            }
        }

        watcher.start(primeWithRecentCount: 0)
    }

    func recheckPermissionsAndRefresh() {
        watcher.triggerManualRefresh(pullRecentCount: 0)
        syncMachineAppsAutomatically()
    }

    func pullLatestRealNotificationsForPreview() {
        guard fdaStatus == .authorized else {
            showToast("请先授予完全磁盘访问权限后再拉取通知")
            return
        }
        guard !petPaused else {
            showToast("小宠物已暂停值守，请先点击小宠物恢复值守")
            return
        }
        watcher.triggerManualRefresh(pullRecentCount: 3)
        showToast("已拉取最近 3 条本机通知记录")
    }

    func refreshNcPrefsHealth() {
        let startBannerGen = bannerUpdateGeneration
        refreshPrefsTask?.cancel()
        refreshPrefsTask = Task.detached(priority: .utility) {
            let prefs = NcPrefsReader.readAll()
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                // Never overwrite nativeHealth with a pre-edit snapshot if a banner write ran while reading
                guard self.bannerUpdateGeneration == startBannerGen, !self.isUpdatingNativeBanner else { return }
                guard !prefs.isEmpty || !self.observedStyles.isEmpty else { return }

                var updated = self.config.appRules
                for idx in updated.indices {
                    let lower = updated[idx].id
                    let style = self.observedStyles[lower]
                    if let info = prefs[lower] {
                        updated[idx].nativeHealth = NcPrefsReader.classifyHealth(
                            auth: info.auth,
                            flags: info.flags,
                            observedStyle: style
                        )
                    } else if let style {
                        updated[idx].nativeHealth = style == 0 ? .silent : .doublePopBanner
                    }
                }
                if updated != self.config.appRules {
                    self.config.appRules = updated
                }
                self.preloadIconsInBackground(for: self.config.appRules)
            }
        }
    }

    // MARK: - Ingestion

    func ingest(rawRecord: RawNotificationRecord, isManualPreview: Bool = false) {
        guard !petPaused else { return }
        // Dynamically register unknown app into config list if user sees it for the first time
        let lower = rawRecord.bundleId.lowercased()
        if !lower.hasPrefix("_system_center_:"),
           !config.appRules.contains(where: { $0.id == lower }) {
            let name = resolveAppDisplayName(bundleId: rawRecord.bundleId)
            let health: NativeBannerHealth = rawRecord.style == 0 ? .silent : (rawRecord.style == nil ? .unknown : .doublePopBanner)
            let rule = AppRule(
                bundleId: rawRecord.bundleId,
                displayName: name,
                takenOver: config.takeOverUnknownAppsByDefault,
                mode: .normal,
                nativeHealth: health
            )
            config.appRules.append(rule)
            if config.autoSilenceMasterEnabled && rule.takenOver && rule.nativeHealth == .doublePopBanner {
                setNativeBannersSilenced(true, for: [rule.bundleId])
            }
        }

        // If user is actively focused inside this app with a visible window (and screen is awake & unlocked), skip redundant pet alerts
        if !isManualPreview
            && config.suppressWhenAppIsFrontmost
            && isAppFrontmostWithVisibleWindow(bundleId: rawRecord.bundleId) {
            return
        }

        let decision = NotificationRuleEngine.evaluate(
            record: rawRecord,
            appRules: config.appRules,
            keywordRules: config.keywordRules,
            takeOverUnknownApps: config.takeOverUnknownAppsByDefault
        )

        // Deduplicate repeated Calendar/Reminders event re-posts ONLY after confirming the app isn't .ignored
        switch decision {
        case .ignored:
            break
        case .quiet(let item):
            if !isManualPreview, isDuplicatePersistentEvent(rawRecord) {
                return
            }
            quietItems.insert(item, at: 0)
            if quietItems.count > 50 { quietItems = Array(quietItems.prefix(50)) }
            showQuietWhisper("已静默 · \(item.appName)")
        case .deliver(let item):
            if !isManualPreview, isDuplicatePersistentEvent(rawRecord) {
                return
            }
            // Deduplicate by recId when recId > 0
            if item.recId > 0, queue.contains(where: { $0.recId == item.recId }) {
                return
            }
            queue.insert(item, at: 0)
            if queue.count > 50 { queue = Array(queue.prefix(50)) }
            activeIndex = 0
            bubbleFolded = false
            quickPopoverOpen = false
            arrivalPulseToken += 1
            startAutoFoldTimer()
            notifyBadgeChanged()
            onAnchorOrLayoutChanged?()
        }
    }

    private func isDuplicatePersistentEvent(_ record: RawNotificationRecord) -> Bool {
        guard let dedupeKey = requestDedupeKey(for: record) else { return false }
        let now = Date().timeIntervalSince1970
        if let lastSeen = seenRequestIds[dedupeKey], (now - lastSeen) < 86_400 {
            return true
        }
        recordSeenRequestId(for: record)
        return false
    }

    /// Sends a test notification directly through keyword rules so "试弹效果" always works visibly
    /// even if the user currently has 0 taken-over apps or paused takeover.
    func sendTestNotification(bundleId: String = "com.electron.lark", title: String? = nil, body: String? = nil) {
        let testTitle = title ?? "测试消息 · 桌面小宠物"
        let testBody = body ?? "当前规则已生效：\(config.autoFoldSeconds > 0 ? "\(config.autoFoldSeconds) 秒无操作会自动暂收成未读角标" : "手动收起模式")，鼠标放上来会暂停倒计时。"
        let raw = RawNotificationRecord(
            recId: -Int64(Date().timeIntervalSince1970 * 1000),
            bundleId: bundleId,
            title: testTitle,
            body: testBody,
            deliveredAt: Date(),
            style: 0
        )

        // Ensure test rule evaluates even if the target app is currently untaken
        var testAppRules = config.appRules
        let lower = bundleId.lowercased()
        if let idx = testAppRules.firstIndex(where: { $0.id == lower }) {
            testAppRules[idx].takenOver = true
        } else {
            testAppRules.append(AppRule(bundleId: bundleId, displayName: "测试应用", takenOver: true, mode: .normal))
        }

        let decision = NotificationRuleEngine.evaluate(
            record: raw,
            appRules: testAppRules,
            keywordRules: config.keywordRules,
            takeOverUnknownApps: true
        )
        switch decision {
        case .ignored:
            break
        case .quiet(let item):
            quietItems.insert(item, at: 0)
            showQuietWhisper("已静默 · \(item.appName)")
        case .deliver(let item):
            queue.insert(item, at: 0)
            if queue.count > 50 { queue = Array(queue.prefix(50)) }
            activeIndex = 0
            bubbleFolded = false
            quickPopoverOpen = false
            arrivalPulseToken += 1
            startAutoFoldTimer()
            notifyBadgeChanged()
            onAnchorOrLayoutChanged?()
        }
    }

    // MARK: - User Actions on Notifications

    func foldBubble() {
        bubbleFolded = true
        isHoveringBubble = false
        stopAutoFoldTimer()
        onAnchorOrLayoutChanged?()
    }

    func toggleUnreadExpansion() {
        guard !queue.isEmpty else {
            quickPopoverOpen.toggle()
            onAnchorOrLayoutChanged?()
            return
        }
        quickPopoverOpen = false
        bubbleFolded.toggle()
        if !bubbleFolded {
            startAutoFoldTimer()
        } else {
            isHoveringBubble = false
            stopAutoFoldTimer()
        }
        onAnchorOrLayoutChanged?()
    }

    func dismissCurrent() {
        guard let item = currentItem else { return }
        queue.removeAll { $0.id == item.id }
        if activeIndex >= queue.count {
            activeIndex = max(0, queue.count - 1)
        }
        if queue.isEmpty {
            isHoveringBubble = false
            stopAutoFoldTimer()
        } else if !bubbleFolded {
            startAutoFoldTimer()
        }
        notifyBadgeChanged()
        onAnchorOrLayoutChanged?()
    }

    func clearAllUnread() {
        queue.removeAll()
        activeIndex = 0
        isHoveringBubble = false
        stopAutoFoldTimer()
        notifyBadgeChanged()
        onAnchorOrLayoutChanged?()
    }

    func clearQuietHistory() {
        quietItems.removeAll()
    }

    func nextNotification() {
        guard queue.count > 1 else { return }
        activeIndex = (activeIndex + 1) % queue.count
        startAutoFoldTimer()
        onAnchorOrLayoutChanged?()
    }

    func dismissAll(forBundleId bundleId: String) {
        let lower = bundleId.lowercased()
        guard queue.contains(where: { $0.bundleId.lowercased() == lower }) else { return }
        queue.removeAll { $0.bundleId.lowercased() == lower }
        if activeIndex >= queue.count {
            activeIndex = max(0, queue.count - 1)
        }
        if queue.isEmpty {
            isHoveringBubble = false
            stopAutoFoldTimer()
        } else if !bubbleFolded {
            startAutoFoldTimer()
        }
        notifyBadgeChanged()
        onAnchorOrLayoutChanged?()
    }

    func jumpToCurrentApp() {
        guard let item = currentItem else { return }
        let targetBundleId = item.bundleId

        // Prefer deep link URL if valid and using a safe non-file scheme (e.g. ical://, https://)
        let blockedSchemes: Set<String> = ["file", "javascript", "data", "smb", "afp", "ftp", "ssh", "tel"]
        if let durl = item.deepLinkURL,
           let url = URL(string: durl),
           let scheme = url.scheme?.lowercased(),
           !blockedSchemes.contains(scheme),
           NSWorkspace.shared.open(url) {
            dismissAll(forBundleId: targetBundleId)
            return
        }

        // Otherwise activate app by bundle identifier and clear ALL unread alerts from that same app
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundleId) {
            let openCfg = NSWorkspace.OpenConfiguration()
            openCfg.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: openCfg) { _, _ in }
        } else if let running = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleId).first {
            running.activate(options: [.activateAllWindows])
        } else {
            showToast("未找到应用：\(item.appName)")
        }
        dismissAll(forBundleId: targetBundleId)
    }

    // MARK: - Pet & Anchor Changes

    func setPet(_ pet: PetKind) {
        config.pet = pet
        arrivalPulseToken += 1
        notifyBadgeChanged()
        onAnchorOrLayoutChanged?()
    }

    func setAnchor(_ anchor: PerchAnchor, deskPoint: CGPoint? = nil) {
        config.anchor = anchor
        if let pt = deskPoint {
            config.deskX = pt.x
            config.deskY = pt.y
        } else if anchor == .desk && (config.deskX == nil || config.deskY == nil) {
            config.deskX = nil
            config.deskY = nil
        }
        arrivalPulseToken += 1
        onAnchorOrLayoutChanged?()
    }

    func openSystemFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Auto-Fold Timer

    func startAutoFoldTimer() {
        stopAutoFoldTimer()
        guard config.autoFoldSeconds > 0, !queue.isEmpty, !bubbleFolded, !quickPopoverOpen else {
            foldTicker.progress = 1.0
            return
        }
        autoFoldRemaining = TimeInterval(config.autoFoldSeconds)
        foldTicker.progress = 1.0
        guard !isHoveringBubble else { return }
        scheduleTimerLoop()
    }

    private func handleHoverChange() {
        if isHoveringBubble {
            autoFoldTimer?.invalidate()
            autoFoldTimer = nil
        } else if config.autoFoldSeconds > 0, !queue.isEmpty, !bubbleFolded, !quickPopoverOpen, autoFoldRemaining > 0 {
            scheduleTimerLoop()
        }
    }

    private func scheduleTimerLoop() {
        autoFoldTimer?.invalidate()
        let total = max(1.0, TimeInterval(config.autoFoldSeconds))
        autoFoldTimer = Timer.scheduledTimer(withTimeInterval: autoFoldTickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.isHoveringBubble, !self.quickPopoverOpen, !self.bubbleFolded else { return }
                self.autoFoldRemaining -= self.autoFoldTickInterval
                self.foldTicker.progress = max(0, self.autoFoldRemaining / total)
                if self.autoFoldRemaining <= 0 {
                    self.foldBubble()
                }
            }
        }
    }

    func stopAutoFoldTimer() {
        autoFoldTimer?.invalidate()
        autoFoldTimer = nil
        autoFoldRemaining = 0
    }

    // MARK: - Ephemeral Feedback & Persistence

    private func showQuietWhisper(_ text: String) {
        quietWhisperText = text
        onAnchorOrLayoutChanged?()
        whisperTask?.cancel()
        whisperTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.quietWhisperText = nil
            self?.onAnchorOrLayoutChanged?()
        }
    }

    func showToast(_ text: String) {
        statusMessage = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    private func notifyBadgeChanged() {
        onMenuBarBadgeChanged?(queue.count, config.pet)
    }

    private func scheduleSaveConfig() {
        let snapshot = config
        let key = configKey
        saveTask?.cancel()
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private func isAppFrontmostWithVisibleWindow(bundleId: String) -> Bool {
        // Never suppress notifications while the display is asleep or the user session is locked/off-console
        guard !isDisplayAsleep else { return false }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            if (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true {
                return false
            }
            if let onConsole = (session["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue, !onConsole {
                return false
            }
        }

        guard let front = NSWorkspace.shared.frontmostApplication,
              let frontId = front.bundleIdentifier,
              frontId.lowercased() == bundleId.lowercased() else {
            return false
        }
        // Verify the focused app actually has a visible normal-layer window on screen
        // (avoids suppressing messages when the user pressed ⌘W to close the window; fails open if window list is unavailable)
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let targetPID = front.processIdentifier
        for info in infoList {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid == targetPID else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.05 else { continue }
            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict),
               rect.width > 50, rect.height > 50 {
                return true
            }
        }
        return false
    }

    private func resolveAppDisplayName(bundleId: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId),
           let bundle = Bundle(url: url),
           let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) {
            return name
        }
        return NotificationRuleEngine.prettyName(from: bundleId)
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xff) / 255.0
            g = Double((int >> 8) & 0xff) / 255.0
            b = Double(int & 0xff) / 255.0
        } else {
            r = 0.2; g = 0.45; b = 0.8
        }
        self.init(red: r, green: g, blue: b)
    }
}
