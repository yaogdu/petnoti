import Foundation

public struct NcPrefsAppInfo: Equatable, Sendable {
    public let bundleId: String
    public let path: String?
    public let auth: Int?
    public let flags: Int64
    public let health: NativeBannerHealth

    public init(bundleId: String, path: String?, auth: Int?, flags: Int64, health: NativeBannerHealth) {
        self.bundleId = bundleId
        self.path = path
        self.auth = auth
        self.flags = flags
        self.health = health
    }
}

public enum NcPrefsError: LocalizedError {
    case fileNotReadable(String)
    case invalidPlistFormat
    case appNotFound(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotReadable(let p): return "无法读取通知配置文件：\(p)（请确认已授予完全磁盘访问权限）"
        case .invalidPlistFormat: return "通知配置文件格式无法解析"
        case .appNotFound(let id): return "通知配置中未找到应用：\(id)"
        case .writeFailed(let msg): return "写入通知配置失败：\(msg)"
        }
    }
}

public struct NcPrefsUpdateResult: Equatable, Sendable {
    public let modifiedCount: Int
    public let previousFlagsByLowerId: [String: Int64]

    public init(modifiedCount: Int, previousFlagsByLowerId: [String: Int64]) {
        self.modifiedCount = modifiedCount
        self.previousFlagsByLowerId = previousFlagsByLowerId
    }
}

public enum NcPrefsReader {
    private static let writeLock = NSLock()
    // Guarded exclusively by writeLock; prevents cancelled background tasks from silencing after shutdown()
    private nonisolated(unsafe) static var isShuttingDown = false
    // Guarded exclusively by writeLock; captures pre-silence flags synchronously at write time so mid-flight
    // shutdown() always restores exact original banner/alert bits (e.g. Calendar style=2) even before AppState wakes up.
    private nonisolated(unsafe) static var sessionOriginalFlagsByLowerId: [String: Int64] = [:]

    /// Live notification preferences path on macOS 15 Sequoia / macOS 26 Tahoe+
    public static var liveContainerPlistPath: String {
        (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist")
    }

    /// Legacy path (macOS 14 Sonoma and earlier)
    public static var legacyPrefsPath: String {
        (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Preferences/com.apple.ncprefs.plist")
    }

    /// Selects the authoritative notification preferences plist for the current OS version.
    /// On macOS 15+, NEVER falls back to legacy com.apple.ncprefs.plist when TCC hides the group container.
    public static var activePrefsPath: String {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15 {
            return liveContainerPlistPath
        }
        return legacyPrefsPath
    }

    /// Bitmask verified empirically on macOS 26.4.1 group.com.apple.usernoted.plist:
    /// - bit 13 (0x00002000): Show in Notification Center (keeps writing to db2/db!)
    /// - bit 25 (0x02000000): Native Banner/Alert display ON (1 = double-pop, 0 = style=0 silent)
    /// - bit 4  (0x00000010): Persistent Alert style (style=2)
    /// Observed real values:
    /// - net.nutstore.osxapp     (style=0): auth=7,   flags=0x0080200e (bit 25 = 0)
    /// - com.tencent.xinWeChat   (style=0): auth=7,   flags=0x1080200e (bit 25 = 0)
    /// - com.electron.lark       (style=1): auth=7,   flags=0x1280200e (bit 25 = 1)
    /// - com.apple.iCal          (style=2): auth=263, flags=0x72882016 (bit 25 = 1, bit 4 = 1)
    public static let showInNCBit: Int64 = 0x00002000
    public static let bannerDisplayBit: Int64 = 0x02000000
    public static let bannerStyleBit: Int64 = 0x00000008
    public static let alertStyleBit: Int64 = 0x00000010
    /// Only these banner/alert/NC bits are managed by PetNoti; all other user preferences (Sounds, Badges, Lock Screen, Show Previews) are preserved untouched.
    public static let managedBannerMask: Int64 = showInNCBit | bannerDisplayBit | bannerStyleBit | alertStyleBit

    /// Classifies banner health with live plist auth/flags taking priority over historical DB observedStyle.
    public static func classifyHealth(auth: Int?, flags: Int64, observedStyle: Int? = nil) -> NativeBannerHealth {
        // When Allow Notifications is OFF in System Settings, macOS sets auth <= 1 (even if stale sub-option bits remain in flags)
        if let auth, auth <= 1 {
            return .disabled
        }

        if (flags & bannerDisplayBit) != 0 || (flags & alertStyleBit) != 0 {
            return .doublePopBanner
        }

        if (flags & showInNCBit) != 0 {
            return .silent
        }

        if let observedStyle {
            if observedStyle == 0 {
                return .silent
            } else if observedStyle == 1 || observedStyle == 2 {
                return .doublePopBanner
            }
        }

        return .unknown
    }

    /// Pure flag transformer: silences native banner (style=0) while keeping Notification Center db2 writes active,
    /// or restores native temporary banner (style=1).
    public static func updatedFlags(from flags: Int64, silenceNativeBanner: Bool) -> Int64 {
        if silenceNativeBanner {
            // Clear banner display bit (0x02000000) and alert bit (0x10), preserve Notification Center delivery (0x2000)
            return (flags & ~bannerDisplayBit & ~alertStyleBit) | showInNCBit
        } else {
            // Restore banner display bit + Notification Center delivery; ensure valid style bit if neither banner nor alert is set
            var restored = flags | bannerDisplayBit | showInNCBit
            if (restored & (bannerStyleBit | alertStyleBit)) == 0 {
                restored |= bannerStyleBit
            }
            return restored
        }
    }

    public static func readAll(from path: String? = nil) -> [String: NcPrefsAppInfo] {
        let targetPath = path ?? activePrefsPath
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: targetPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let apps = plist["apps"] as? [[String: Any]] else {
            return [:]
        }

        var result: [String: NcPrefsAppInfo] = [:]
        for entry in apps {
            guard let bundleId = entry["bundle-id"] as? String, !bundleId.isEmpty else { continue }
            let path = entry["path"] as? String
            let auth = entry["auth"] as? Int
            let flags = (entry["flags"] as? NSNumber)?.int64Value ?? 0
            let health = classifyHealth(auth: auth, flags: flags)
            result[bundleId.lowercased()] = NcPrefsAppInfo(
                bundleId: bundleId,
                path: path,
                auth: auth,
                flags: flags,
                health: health
            )
        }
        return result
    }

    /// Atomically fences out any subsequent silence writes and restores all given bundle IDs during app termination.
    @discardableResult
    public static func markShuttingDownAndRestore(
        bundleIds: [String],
        restoreFlagsByLowerId: [String: Int64] = [:],
        at path: String? = nil,
        reloadDaemon: Bool = true
    ) throws -> NcPrefsUpdateResult {
        writeLock.lock()
        defer { writeLock.unlock() }
        isShuttingDown = true
        guard !bundleIds.isEmpty else {
            return NcPrefsUpdateResult(modifiedCount: 0, previousFlagsByLowerId: [:])
        }
        return try setNativeBannerSilencedLocked(
            false,
            for: bundleIds,
            restoreFlagsByLowerId: restoreFlagsByLowerId,
            at: path,
            reloadDaemon: reloadDaemon
        )
    }

    /// Automatically silences (or restores) native macOS banners for the given bundle IDs
    /// by updating group.com.apple.usernoted.plist (with backup) and reloading usernoted cleanly.
    /// Restores exact saved original flags when provided (preserving style=2 Alerts).
    @discardableResult
    public static func setNativeBannerSilenced(
        _ silenced: Bool,
        for bundleIds: [String],
        restoreFlagsByLowerId: [String: Int64] = [:],
        at path: String? = nil,
        reloadDaemon: Bool = true
    ) throws -> NcPrefsUpdateResult {
        writeLock.lock()
        defer { writeLock.unlock() }
        if silenced && isShuttingDown {
            return NcPrefsUpdateResult(modifiedCount: 0, previousFlagsByLowerId: [:])
        }
        return try setNativeBannerSilencedLocked(
            silenced,
            for: bundleIds,
            restoreFlagsByLowerId: restoreFlagsByLowerId,
            at: path,
            reloadDaemon: reloadDaemon
        )
    }

    private static func setNativeBannerSilencedLocked(
        _ silenced: Bool,
        for bundleIds: [String],
        restoreFlagsByLowerId: [String: Int64],
        at path: String?,
        reloadDaemon: Bool
    ) throws -> NcPrefsUpdateResult {

        let targetPath = path ?? activePrefsPath
        let url = URL(fileURLWithPath: targetPath)
        guard let data = try? Data(contentsOf: url) else {
            throw NcPrefsError.fileNotReadable(targetPath)
        }
        guard var plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              var apps = plist["apps"] as? [[String: Any]] else {
            throw NcPrefsError.invalidPlistFormat
        }

        let targetSet = Set(bundleIds.map { $0.lowercased() })
        var modifiedCount = 0
        var previousFlags: [String: Int64] = [:]
        var newlyCapturedOriginals: [String: Int64] = [:]
        var restoredLowerIds: [String] = []

        for idx in apps.indices {
            guard let bid = apps[idx]["bundle-id"] as? String else { continue }
            let lower = bid.lowercased()
            if targetSet.contains(lower) {
                // Never modify or corrupt an app whose notifications are disabled in System Settings (auth <= 1)
                if silenced, let auth = apps[idx]["auth"] as? Int, auth <= 1 {
                    continue
                }
                let currentFlags = (apps[idx]["flags"] as? NSNumber)?.int64Value ?? 0
                previousFlags[lower] = currentFlags
                let newFlags: Int64
                if silenced {
                    if sessionOriginalFlagsByLowerId[lower] == nil {
                        newlyCapturedOriginals[lower] = currentFlags
                    }
                    newFlags = updatedFlags(from: currentFlags, silenceNativeBanner: true)
                } else if let savedOriginal = restoreFlagsByLowerId[lower] ?? sessionOriginalFlagsByLowerId[lower] {
                    // Restore ONLY the banner/alert/NC bits so user changes to Sounds/Badges/Previews are never clobbered
                    newFlags = (currentFlags & ~managedBannerMask) | (savedOriginal & managedBannerMask)
                } else {
                    newFlags = updatedFlags(from: currentFlags, silenceNativeBanner: false)
                }
                if newFlags != currentFlags {
                    apps[idx]["flags"] = NSNumber(value: newFlags)
                    modifiedCount += 1
                }
                if !silenced {
                    restoredLowerIds.append(lower)
                }
            }
        }

        guard modifiedCount > 0 else {
            if !silenced {
                for lower in restoredLowerIds {
                    sessionOriginalFlagsByLowerId.removeValue(forKey: lower)
                }
            }
            return NcPrefsUpdateResult(modifiedCount: 0, previousFlagsByLowerId: previousFlags)
        }

        // Create a one-time backup copy before our first edit
        let backupPath = targetPath + ".petnoti.bak"
        if !FileManager.default.fileExists(atPath: backupPath) {
            try? data.write(to: URL(fileURLWithPath: backupPath), options: .atomic)
        }

        plist["apps"] = apps
        do {
            let outData = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            try outData.write(to: url, options: .atomic)
        } catch {
            throw NcPrefsError.writeFailed(error.localizedDescription)
        }

        // Commit session-level fallback cache ONLY after atomic disk write succeeds (still under writeLock)
        if silenced {
            for (lower, orig) in newlyCapturedOriginals where sessionOriginalFlagsByLowerId[lower] == nil {
                sessionOriginalFlagsByLowerId[lower] = orig
            }
        } else {
            for lower in restoredLowerIds {
                sessionOriginalFlagsByLowerId.removeValue(forKey: lower)
            }
        }

        if reloadDaemon {
            if targetPath == legacyPrefsPath {
                importLegacyPrefsIntoCfprefsd(from: targetPath)
            }
            restartUsernoted()
        }
        return NcPrefsUpdateResult(modifiedCount: modifiedCount, previousFlagsByLowerId: previousFlags)
    }

    private static func importLegacyPrefsIntoCfprefsd(from path: String) {
        // On macOS 14 Sonoma, sync com.apple.ncprefs directly into cfprefsd so its cache doesn't overwrite our edit
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = ["import", "com.apple.ncprefs", path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            // Never call waitUntilExit() if Process failed to launch
        }
    }

    private static func restartUsernoted() {
        // Use SIGKILL so dying usernoted cannot flush stale in-memory prefs back over disk;
        // launchd immediately respawns usernoted cleanly from the newly written plist (SQLite WAL is crash-safe).
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["-9", "usernoted"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            // Never call waitUntilExit() if Process failed to launch
        }
    }
}
