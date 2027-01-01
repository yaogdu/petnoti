import Foundation
import SQLite3
import Testing
@testable import PetNotiCore

@Test func parsesBinaryPlistPayloadWithTitleBodyAndDeepLink() throws {
    let payload: [String: Any] = [
        "app": "com.apple.iCal",
        "styl": 2,
        "date": 820375745.0,
        "req": [
            "iden": "com.apple.calendar.notifications.TimeTriggeredEvent/evt-1?o=820425600;alarm-1",
            "titl": "5 分钟后 · 评审会",
            "body": "会议室 3B",
            "durl": "ical://ekevent/12345"
        ]
    ]
    let blob = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)

    let parsed = NotificationParser.parseRecord(
        recId: 42,
        appIdentifier: "com.apple.ical",
        plistData: blob,
        deliveredDateCocoa: 820375745.0,
        style: 2
    )

    #expect(parsed != nil)
    #expect(parsed?.recId == 42)
    #expect(parsed?.requestIdentifier == "com.apple.calendar.notifications.TimeTriggeredEvent/evt-1?o=820425600;alarm-1")
    #expect(parsed?.title == "5 分钟后 · 评审会")
    #expect(parsed?.body == "会议室 3B")
    #expect(parsed?.deepLinkURL == "ical://ekevent/12345")
    #expect(parsed?.style == 2)
}

@Test func ruleEngineRespectsAppToggleKeywordOverrideAndWeChatMask() {
    let config = PersistedConfig.defaultConfig()

    // 1. WeChat masked preview (empty title) -> normal deliver with privacy flag
    let wechatRecord = RawNotificationRecord(
        recId: 101,
        bundleId: "com.tencent.xinwechat",
        title: "",
        body: "你收到了一条新消息（点击查看详情）",
        style: 0
    )
    let wechatDecision = NotificationRuleEngine.evaluate(
        record: wechatRecord,
        appRules: config.appRules,
        keywordRules: config.keywordRules,
        takeOverUnknownApps: true
    )
    guard case .deliver(let wxItem) = wechatDecision else {
        Issue.record("Expected WeChat notification to be delivered")
        return
    }
    #expect(wxItem.isWeChatMaskedPreview == true)
    #expect(wxItem.level == .normal)

    // 2. Nutstore sync -> quiet (never pops loudly)
    let nutRecord = RawNotificationRecord(
        recId: 102,
        bundleId: "net.nutstore.osxapp",
        title: "坚果云",
        body: "同步完成 3 个文件",
        style: 0
    )
    let nutDecision = NotificationRuleEngine.evaluate(
        record: nutRecord,
        appRules: config.appRules,
        keywordRules: config.keywordRules,
        takeOverUnknownApps: true
    )
    guard case .quiet(let nutItem) = nutDecision else {
        Issue.record("Expected Nutstore sync to be routed to quiet")
        return
    }
    #expect(nutItem.level == .quiet)

    // 3. WeRead is disabled by default -> ignored
    let wereadRecord = RawNotificationRecord(
        recId: 103,
        bundleId: "com.tencent.weread",
        title: "微信读书",
        body: "今日推荐书单",
        style: 0
    )
    let wereadDecision = NotificationRuleEngine.evaluate(
        record: wereadRecord,
        appRules: config.appRules,
        keywordRules: config.keywordRules,
        takeOverUnknownApps: true
    )
    #expect(wereadDecision == .ignored)

    // 4. Keyword rule upgrades normal app message to urgent
    let urgentWechat = RawNotificationRecord(
        recId: 104,
        bundleId: "com.tencent.xinwechat",
        title: "产品群",
        body: "紧急：三点半评审提前了",
        style: 0
    )
    let urgentDecision = NotificationRuleEngine.evaluate(
        record: urgentWechat,
        appRules: config.appRules,
        keywordRules: config.keywordRules,
        takeOverUnknownApps: true
    )
    guard case .deliver(let urgentItem) = urgentDecision else {
        Issue.record("Expected keyword-matched WeChat message to deliver")
        return
    }
    #expect(urgentItem.level == .urgent)
    #expect(urgentItem.triageTag.contains("紧急"))
}

@Test func ncPrefsHealthClassificationMatchesRealMacOS26Bitmasks() {
    // Verified live macOS 26.4.1 group.com.apple.usernoted.plist bitmasks:
    // WeChat (style=0 silent banner, still writes to db2): auth=7, flags=0x1080200e (bit 25 = 0)
    #expect(NcPrefsReader.classifyHealth(auth: 7, flags: 0x1080200e) == .silent)
    // Nutstore (style=0 silent): auth=7, flags=0x0080200e (bit 25 = 0)
    #expect(NcPrefsReader.classifyHealth(auth: 7, flags: 0x0080200e) == .silent)
    // Lark (style=1 banner ON): auth=7, flags=0x1280200e (bit 25 = 1)
    #expect(NcPrefsReader.classifyHealth(auth: 7, flags: 0x1280200e) == .doublePopBanner)
    // Generic banner app (style=1 banner ON): auth=7, flags=0x0280200e (bit 25 = 1)
    #expect(NcPrefsReader.classifyHealth(auth: 7, flags: 0x0280200e) == .doublePopBanner)
    // Calendar (style=2 alert ON): auth=263, flags=0x72882016 (bit 25 = 1, bit 4 = 1)
    #expect(NcPrefsReader.classifyHealth(auth: 263, flags: 0x72882016) == .doublePopBanner)
    // Mail with notifications off: auth=1, even if stale showInNCBit/bannerDisplayBit remain in flags
    #expect(NcPrefsReader.classifyHealth(auth: 1, flags: 0x1280000e) == .disabled)
    #expect(NcPrefsReader.classifyHealth(auth: 1, flags: 0x1280200e) == .disabled)
    #expect(NcPrefsReader.classifyHealth(auth: 0, flags: 0x0080200e) == .disabled)
    // Live plist flags take priority over stale historical DB observedStyle
    #expect(NcPrefsReader.classifyHealth(auth: 7, flags: 0x1080200e, observedStyle: 1) == .silent)
    #expect(NcPrefsReader.classifyHealth(auth: 1, flags: 0x1280000e, observedStyle: 1) == .disabled)
    // observedStyle is used only as fallback when plist flags carry no signal
    #expect(NcPrefsReader.classifyHealth(auth: nil, flags: 0, observedStyle: 0) == .silent)
    #expect(NcPrefsReader.classifyHealth(auth: nil, flags: 0, observedStyle: 1) == .doublePopBanner)
}

@Test func ncPrefsAutoSilenceAndRestoreRoundTripPreservesStyle2AlertsAndUserChanges() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("petnoti-ncprefs-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    let plistPath = dir.appendingPathComponent("group.com.apple.usernoted.plist").path
    let initial: [String: Any] = [
        "version": 1,
        "apps": [
            ["bundle-id": "com.electron.lark", "auth": 7, "flags": NSNumber(value: Int64(0x1280200e))],
            ["bundle-id": "com.apple.iCal", "auth": 263, "flags": NSNumber(value: Int64(0x72882016))],
            ["bundle-id": "com.tencent.xinWeChat", "auth": 7, "flags": NSNumber(value: Int64(0x1080200e))],
            ["bundle-id": "com.apple.mail", "auth": 1, "flags": NSNumber(value: Int64(0x1280200e))]
        ]
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: initial, format: .binary, options: 0)
    try data.write(to: URL(fileURLWithPath: plistPath))

    // 1. Auto-silence Lark, Calendar, and disabled Mail -> disabled Mail must be skipped untouched!
    let silenceResult = try NcPrefsReader.setNativeBannerSilenced(
        true,
        for: ["com.electron.lark", "com.apple.iCal", "com.apple.mail"],
        at: plistPath,
        reloadDaemon: false
    )
    #expect(silenceResult.modifiedCount == 2)
    #expect(silenceResult.previousFlagsByLowerId["com.apple.ical"] == 0x72882016)
    #expect(silenceResult.previousFlagsByLowerId["com.apple.mail"] == nil)
    #expect(fm.fileExists(atPath: plistPath + ".petnoti.bak"))

    // 2. Simulate user changing an unrelated notification bit (e.g., Sounds/Badges/Previews bit 0x00000100) in System Settings while silenced
    let midData = try Data(contentsOf: URL(fileURLWithPath: plistPath))
    var midPlist = try PropertyListSerialization.propertyList(from: midData, options: [], format: nil) as! [String: Any]
    var midApps = midPlist["apps"] as! [[String: Any]]
    for idx in midApps.indices where (midApps[idx]["bundle-id"] as? String) == "com.apple.iCal" {
        let cur = (midApps[idx]["flags"] as! NSNumber).int64Value
        midApps[idx]["flags"] = NSNumber(value: cur | 0x00000100)
    }
    midPlist["apps"] = midApps
    try PropertyListSerialization.data(fromPropertyList: midPlist, format: .binary, options: 0)
        .write(to: URL(fileURLWithPath: plistPath))

    // 3. Restore Lark & Calendar -> Calendar keeps style=2 bits AND preserves the user's new 0x100 bit!
    let restoreResult = try NcPrefsReader.setNativeBannerSilenced(
        false,
        for: ["com.electron.lark", "com.apple.iCal"],
        restoreFlagsByLowerId: silenceResult.previousFlagsByLowerId,
        at: plistPath,
        reloadDaemon: false
    )
    #expect(restoreResult.modifiedCount == 2)
    let afterRestore = NcPrefsReader.readAll(from: plistPath)
    #expect(afterRestore["com.electron.lark"]?.flags == 0x1280200e)
    let expectedCalFlags: Int64 = 0x72882016 | 0x00000100
    #expect(afterRestore["com.apple.ical"]?.flags == expectedCalFlags)
    #expect(afterRestore["com.apple.mail"]?.health == .disabled)

    // 4. Mid-flight quit race: silence Calendar again, then restore with EMPTY caller map ([:]) ->
    // NcPrefsReader's writeLock session cache must STILL restore exact style=2 bits!
    _ = try NcPrefsReader.setNativeBannerSilenced(true, for: ["com.apple.iCal"], at: plistPath, reloadDaemon: false)
    let fallbackRestore = try NcPrefsReader.setNativeBannerSilenced(
        false,
        for: ["com.apple.iCal"],
        restoreFlagsByLowerId: [:],
        at: plistPath,
        reloadDaemon: false
    )
    #expect(fallbackRestore.modifiedCount == 1)
    let afterFallback = NcPrefsReader.readAll(from: plistPath)
    #expect(afterFallback["com.apple.ical"]?.flags == expectedCalFlags)
}

@Test func databaseReaderParsesRealSQLiteWalDatabaseAndRespectsWatermark() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("petnoti-sqltest-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    let dbPath = dir.appendingPathComponent("db").path
    var db: OpaquePointer?
    #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }

    let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR);
        CREATE TABLE record (rec_id INTEGER PRIMARY KEY, app_id INTEGER, data BLOB, delivered_date REAL, style INTEGER);
        INSERT INTO app VALUES (1, 'com.electron.lark');
        INSERT INTO app VALUES (2, 'com.tencent.xinwechat');
    """
    #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

    func insertRecord(recId: Int64, appId: Int64, appIdent: String, title: String, body: String, style: Int) throws {
        var req: [String: Any] = ["body": body]
        if !title.isEmpty { req["titl"] = title }
        let plist: [String: Any] = ["app": appIdent, "styl": style, "date": 820390000.0, "req": req]
        let blob = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "INSERT INTO record VALUES (?, ?, ?, ?, ?);", -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, recId)
        sqlite3_bind_int64(stmt, 2, appId)
        blob.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(stmt, 3, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        sqlite3_bind_double(stmt, 4, 820390000.0)
        sqlite3_bind_int(stmt, 5, Int32(style))
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
    }

    try insertRecord(recId: 10, appId: 1, appIdent: "com.electron.lark", title: "飞书评审", body: "@了你 看下新稿", style: 1)
    try insertRecord(recId: 11, appId: 2, appIdent: "com.tencent.xinwechat", title: "", body: "你收到了一条新消息", style: 0)

    let reader = UsernotedDatabaseReader(dbPath: dbPath)
    #expect(reader.checkAccess() == .authorized)

    let snap1 = try reader.fetchLatestSnapshot(afterRecId: 0, limit: 10).get()
    #expect(snap1.maxRecId == 11)
    #expect(snap1.records.count == 2)
    #expect(snap1.observedStylesByApp["com.electron.lark"] == 1)
    #expect(snap1.observedStylesByApp["com.tencent.xinwechat"] == 0)

    let snap2 = try reader.fetchLatestSnapshot(afterRecId: 10, limit: 10).get()
    #expect(snap2.records.count == 1)
    #expect(snap2.records.first?.recId == 11)
    #expect(snap2.records.first?.bundleId == "com.tencent.xinwechat")
    #expect(snap2.hasMore == false)

    // 3. Burst exceeding batch limit must advance maxRecId only to scanned row & report hasMore=true
    try insertRecord(recId: 12, appId: 1, appIdent: "com.electron.lark", title: "Burst 1", body: "Msg 1", style: 0)
    try insertRecord(recId: 13, appId: 1, appIdent: "com.electron.lark", title: "Burst 2", body: "Msg 2", style: 0)
    try insertRecord(recId: 14, appId: 1, appIdent: "com.electron.lark", title: "Burst 3", body: "Msg 3", style: 0)

    let batch1 = try reader.fetchLatestSnapshot(afterRecId: 11, limit: 2).get()
    #expect(batch1.records.map(\.recId) == [12, 13])
    #expect(batch1.maxRecId == 13)
    #expect(batch1.hasMore == true)

    let batch2 = try reader.fetchLatestSnapshot(afterRecId: batch1.maxRecId, limit: 2).get()
    #expect(batch2.records.map(\.recId) == [14])
    #expect(batch2.maxRecId == 14)
    #expect(batch2.hasMore == false)

    // 4. Scheduled future notification (delivered_date IS NULL) must NOT fire early,
    // and MUST be caught later when updated in place to delivered_date != NULL!
    let schedPlist: [String: Any] = ["app": "com.apple.iCal", "styl": 2, "req": ["titl": "下午评审", "body": "3B 会议室"]]
    let schedBlob = try PropertyListSerialization.data(fromPropertyList: schedPlist, format: .binary, options: 0)
    var sStmt: OpaquePointer?
    #expect(sqlite3_prepare_v2(db, "INSERT INTO record VALUES (15, 1, ?, NULL, 2);", -1, &sStmt, nil) == SQLITE_OK)
    schedBlob.withUnsafeBytes { raw in
        _ = sqlite3_bind_blob(sStmt, 1, raw.baseAddress, Int32(schedBlob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    #expect(sqlite3_step(sStmt) == SQLITE_DONE)
    sqlite3_finalize(sStmt)

    // Another normal notification arrives (rec_id=16) while rec_id=15 is still pending
    try insertRecord(recId: 16, appId: 1, appIdent: "com.electron.lark", title: "普通消息", body: "已收到", style: 0)
    let beforeFire = try reader.fetchLatestSnapshot(afterRecId: batch2.maxRecId, afterDeliveredDate: batch2.maxDeliveredDate, limit: 10).get()
    #expect(beforeFire.records.map(\.recId) == [16])

    // Now the scheduled meeting (rec_id=15) actually fires in place with a newer delivered_date!
    #expect(sqlite3_exec(db, "UPDATE record SET delivered_date = 820399999.0 WHERE rec_id = 15;", nil, nil, nil) == SQLITE_OK)
    let afterFire = try reader.fetchLatestSnapshot(afterRecId: beforeFire.maxRecId, afterDeliveredDate: beforeFire.maxDeliveredDate, limit: 10).get()
    #expect(afterFire.records.map(\.recId) == [15])

    // 5. Deleting latest row in same DB (user clearing NC) must NOT replay old records;
    // whereas DB replacement (databaseReplaced: true) with lower rec_id MUST recover!
    #expect(sqlite3_exec(db, "DELETE FROM record WHERE rec_id = 16;", nil, nil, nil) == SQLITE_OK)
    let afterDelete = try reader.fetchLatestSnapshot(afterRecId: 16, afterDeliveredDate: 820399999.0, databaseReplaced: false, limit: 10).get()
    #expect(afterDelete.didResetDatabase == false)
    #expect(afterDelete.records.isEmpty)

    let afterReplace = try reader.fetchLatestSnapshot(afterRecId: 9999, afterDeliveredDate: 820399999.0, databaseReplaced: true, limit: 10).get()
    #expect(afterReplace.didResetDatabase == true)
    #expect(!afterReplace.records.isEmpty)
}

@Test func ruleEngineRespectsCalendarDeliveryModeSelection() {
    let calRecord = RawNotificationRecord(
        recId: 200,
        bundleId: "com.apple.iCal",
        title: "设计评审",
        body: "3B 房间",
        style: 0
    )

    // Quiet mode must silence Calendar
    let quietRule = [AppRule(bundleId: "com.apple.iCal", displayName: "日历", takenOver: true, mode: .quiet)]
    if case .quiet(let item) = NotificationRuleEngine.evaluate(record: calRecord, appRules: quietRule, keywordRules: [], takeOverUnknownApps: true) {
        #expect(item.level == .quiet)
    } else {
        Issue.record("Expected Calendar set to .quiet to be quiet")
    }

    // Normal mode delivers as normal bubble
    let normalRule = [AppRule(bundleId: "com.apple.iCal", displayName: "日历", takenOver: true, mode: .normal)]
    if case .deliver(let item) = NotificationRuleEngine.evaluate(record: calRecord, appRules: normalRule, keywordRules: [], takeOverUnknownApps: true) {
        #expect(item.level == .normal)
    } else {
        Issue.record("Expected Calendar set to .normal to deliver normal")
    }

    // Priority mode delivers with Calendar brass bell level
    let priorityRule = [AppRule(bundleId: "com.apple.iCal", displayName: "日历", takenOver: true, mode: .priority)]
    if case .deliver(let item) = NotificationRuleEngine.evaluate(record: calRecord, appRules: priorityRule, keywordRules: [], takeOverUnknownApps: true) {
        #expect(item.level == .calendar)
    } else {
        Issue.record("Expected Calendar set to .priority to deliver calendar bell")
    }
}

@Test func persistentDedupeKeyScopesToCalendarEventsAndIncludesContent() {
    let cal1 = RawNotificationRecord(
        recId: 100,
        bundleId: "com.apple.iCal",
        requestIdentifier: "com.apple.calendar.notifications.TimeTriggeredEvent/evt1?o=820425600;alarm1",
        title: "元旦",
        body: "今天"
    )
    let cal1Repost = RawNotificationRecord(
        recId: 199,
        bundleId: "com.apple.ical",
        requestIdentifier: "com.apple.calendar.notifications.TimeTriggeredEvent/evt1?o=820425600;alarm1",
        title: "元旦",
        body: "今天"
    )
    let cal1Edited = RawNotificationRecord(
        recId: 200,
        bundleId: "com.apple.ical",
        requestIdentifier: "com.apple.calendar.notifications.TimeTriggeredEvent/evt1?o=820425600;alarm1",
        title: "元旦（已改期）",
        body: "今天"
    )
    let slackThread = RawNotificationRecord(
        recId: 201,
        bundleId: "com.tinyspeck.slackmacgap",
        requestIdentifier: "thread-42",
        title: "Alice",
        body: "Are you free?"
    )

    let k1 = NotificationRuleEngine.persistentDedupeKey(for: cal1)
    let k2 = NotificationRuleEngine.persistentDedupeKey(for: cal1Repost)
    let k3 = NotificationRuleEngine.persistentDedupeKey(for: cal1Edited)
    #expect(k1 != nil)
    #expect(k1 == k2)
    #expect(k1 != k3)
    #expect(NotificationRuleEngine.persistentDedupeKey(for: slackThread) == nil)
}

@Test func persistedConfigUpgradeDecoderDefaultsAutoSilenceToTrue() throws {
    let legacyJSON = """
    {"pet":"poko","anchor":"desk","autoFoldSeconds":8}
    """.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(PersistedConfig.self, from: legacyJSON)
    #expect(decoded.pet == .poko)
    #expect(decoded.anchor == .desk)
    #expect(decoded.autoFoldSeconds == 8)
    #expect(decoded.suppressWhenAppIsFrontmost == true)
    #expect(decoded.autoSilenceMasterEnabled == true)
    #expect(decoded.silencedByPetNotiIds.isEmpty)
}

@Test func watcherStartStopAndManualRefreshPreserveWatermarkSafely() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("petnoti-watcher-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    let dbPath = dir.appendingPathComponent("db").path
    var db: OpaquePointer?
    #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }

    let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR);
        CREATE TABLE record (rec_id INTEGER PRIMARY KEY, app_id INTEGER, data BLOB, delivered_date REAL, style INTEGER);
        INSERT INTO app VALUES (1, 'com.electron.lark');
    """
    #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

    let plist: [String: Any] = ["app": "com.electron.lark", "styl": 0, "date": 820390000.0, "req": ["titl": "评审", "body": "请看新稿"]]
    let blob = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    var stmt: OpaquePointer?
    #expect(sqlite3_prepare_v2(db, "INSERT INTO record VALUES (50, 1, ?, 820390000.0, 0);", -1, &stmt, nil) == SQLITE_OK)
    blob.withUnsafeBytes { raw in
        _ = sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    #expect(sqlite3_step(stmt) == SQLITE_DONE)
    sqlite3_finalize(stmt)

    let watcher = UsernotedWatcher(reader: UsernotedDatabaseReader(dbPath: dbPath))
    let collector = TestRecordCollector()
    watcher.onNewRecords = { records, _ in
        Task { await collector.append(records) }
    }

    watcher.start(primeWithRecentCount: 0)
    try await Task.sleep(for: .milliseconds(150))
    // Initial prime=0 delivers no stale notifications
    #expect(await collector.count() == 0)

    // Manual refresh pulls the latest record
    watcher.triggerManualRefresh(pullRecentCount: 2)
    try await Task.sleep(for: .milliseconds(180))
    #expect(await collector.count() == 1)

    // Repeated stop calls must be safe (no double-close EBADF crash)
    watcher.stop()
    watcher.stop()
    try await Task.sleep(for: .milliseconds(100))
}

private actor TestRecordCollector {
    private var items: [RawNotificationRecord] = []
    func append(_ records: [RawNotificationRecord]) { items.append(contentsOf: records) }
    func count() -> Int { items.count }
}

@Test func databasePathResolverPicksNewestExistingAcrossMacOSVersions() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("petnoti-resolve-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    let oldPath = dir.appendingPathComponent("legacy_db").path
    let newPath = dir.appendingPathComponent("sequoia_db").path
    let missingPath = dir.appendingPathComponent("missing_db").path

    try Data("old".utf8).write(to: URL(fileURLWithPath: oldPath))
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: oldPath)
    try Data("new".utf8).write(to: URL(fileURLWithPath: newPath))
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_760_000_000)], ofItemAtPath: newPath)

    let chosen = UsernotedDatabaseReader.resolveBestDBPath(candidates: [missingPath, oldPath, newPath])
    #expect(chosen == newPath)
}
