import PetNotiCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case apps
    case rules
    case pet

    var id: String { rawValue }
    var title: String {
        switch self {
        case .apps: return "应用接管"
        case .rules: return "消息规则"
        case .pet: return "宠物与栖息"
        }
    }
    var icon: String {
        switch self {
        case .apps: return "app.badge"
        case .rules: return "slider.horizontal.3"
        case .pet: return "pawprint"
        }
    }
}

/// Layer 2: Independent Native macOS Settings Window.
struct SettingsWindowView: View {
    @ObservedObject var state: AppState
    @State private var selectedTab: SettingsTab = .apps
    @State private var appSearchQuery: String = ""
    @State private var appFilterMode: Int = 0 // 0: 已接管, 1: 全部本机应用
    @State private var newKeyword: String = ""
    @State private var newAction: AlertLevel = .urgent
    @State private var customTestBody: String = "飞书紧急：三点半设计评审提前了，请看下新版本"

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $selectedTab) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.icon)
                    Spacer()
                    if tab == .apps && state.conflictAppCount > 0 {
                        Text("\(state.conflictAppCount)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Color(hex: "#c77b1a"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color(hex: "#c77b1a").opacity(0.16), in: Capsule())
                    }
                }
                .tag(tab)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.fdaStatus == .authorized ? Color(hex: "#2b7a58") : Color(hex: "#c77b1a"))
                            .frame(width: 7, height: 7)
                        Text(state.fdaStatus == .authorized ? "完全磁盘访问已授权" : "等待完全磁盘访问权限")
                            .font(.system(size: 11, weight: .medium))
                    }
                    Text("纯本地只读 usernoted")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .navigationSplitViewColumnWidth(min: 168, ideal: 178, max: 200)
        } detail: {
            VStack(spacing: 0) {
                // Clean, restrained macOS header bar (no loud green pills)
                HStack(spacing: 8) {
                    Text(selectedTab.title)
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Button {
                        state.pullLatestRealNotificationsForPreview()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                            Text("拉取最近")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .foregroundStyle(.secondary)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        state.sendTestNotification()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 11, weight: .semibold))
                            Text("试弹效果")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .background(Color.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(.bar)
                Divider()

                if selectedTab == .apps {
                    appsTabRoot
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch selectedTab {
                            case .apps:
                                EmptyView()
                            case .rules:
                                rulesTabContent
                            case .pet:
                                petTabContent
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                SettingsToastOverlay(state: state)
            }
        }
        .frame(minWidth: 720, idealWidth: 760, minHeight: 500, idealHeight: 540)
        .onAppear {
            state.syncMachineAppsAutomatically()
        }
    }

    // MARK: - Tab 1: App Takeover (Virtualized Native NSTableView List = 120fps!)

    @ViewBuilder
    private var appsTabRoot: some View {
        let query = appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let takenCount = state.config.appRules.reduce(0) { $0 + ($1.takenOver ? 1 : 0) }
        let filteredRules = state.config.appRules.filter { app in
            if !query.isEmpty {
                return app.displayName.localizedCaseInsensitiveContains(query)
                    || app.bundleId.localizedCaseInsensitiveContains(query)
            }
            return appFilterMode == 1 ? true : app.takenOver
        }
        let untakenInView = filteredRules.filter { !$0.takenOver }

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if state.fdaStatus != .authorized {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("尚未授予完全磁盘访问权限（Full Disk Access）")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("授权并重启 PetNoti 后，即可实时接收微信、飞书、日历等全机通知。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("去系统设置开启") { state.openSystemFullDiskAccess() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button("重新检测") { state.recheckPermissionsAndRefresh() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color(hex: "#c77b1a").opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
                } else if state.petPaused {
                    HStack(spacing: 10) {
                        Text("小宠物已暂停值守 · 系统原生横幅已临时恢复")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("恢复值守") {
                            state.togglePetPaused(false)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: "#2b7a58"))
                        .controlSize(.small)
                        .disabled(state.isUpdatingNativeBanner)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                } else if state.conflictAppCount > 0 {
                    // Only surfaces if any taken-over app still has its native banner popping
                    HStack(spacing: 10) {
                        Text("有 \(state.conflictAppCount) 个已接管应用同时在弹系统横幅")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button(state.isUpdatingNativeBanner ? "正在静默…" : "一键静默原横幅") {
                            state.silenceAllConflictingApps()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: "#2b7a58"))
                        .controlSize(.small)
                        .disabled(state.isUpdatingNativeBanner)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(hex: "#c77b1a").opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                if let err = state.bannerActionError {
                    HStack(spacing: 10) {
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: "#c77b1a"))
                        Spacer()
                        Button("系统通知设置") { state.openSystemNotificationSettings() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .padding(9)
                    .background(Color(hex: "#c77b1a").opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                }

                // Stable single-row toolbar: zero layout shifting between tabs!
                HStack(spacing: 8) {
                    // Search field (fluid width)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .font(.system(size: 11.5))
                        TextField("搜索本机应用（\(state.config.appRules.count)）", text: $appSearchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                        if !appSearchQuery.isEmpty {
                            Button { appSearchQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))

                    // Refined neutral segmented switch (fixed width, no jarring system blue)
                    HStack(spacing: 2) {
                        filterSegmentButton(title: "已接管", count: takenCount, selected: appFilterMode == 0) {
                            appFilterMode = 0
                        }
                        filterSegmentButton(title: "全部", count: state.config.appRules.count, selected: appFilterMode == 1) {
                            appFilterMode = 1
                        }
                    }
                    .padding(2)
                    .frame(width: 184, height: 30)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    // Fixed-width bulk action slot (NEVER disappears or shifts neighbors!)
                    let canBulkTakeover = !untakenInView.isEmpty
                    let canBulkClear = untakenInView.isEmpty && !filteredRules.isEmpty
                    Button {
                        if canBulkTakeover {
                            state.setTakeoverForApps(ids: untakenInView.map { $0.id }, takenOver: true)
                        } else if canBulkClear {
                            state.setTakeoverForApps(ids: filteredRules.map { $0.id }, takenOver: false)
                        }
                    } label: {
                        Text(canBulkTakeover ? "全部接管" : "全部取消")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 78, height: 30)
                            .foregroundStyle(
                                canBulkTakeover
                                    ? Color.primary
                                    : (canBulkClear ? Color.secondary : Color.secondary.opacity(0.4))
                            )
                            .background(
                                Color.primary.opacity(canBulkTakeover ? 0.1 : 0.045),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(canBulkTakeover ? 0.16 : 0.08), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled((!canBulkTakeover && !canBulkClear) || state.isUpdatingNativeBanner)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)

            Divider()

            if filteredRules.isEmpty {
                VStack(spacing: 10) {
                    Text(appFilterMode == 0 && query.isEmpty ? "当前没有接管中的应用" : "没有找到匹配的应用")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    if appFilterMode == 0 && query.isEmpty {
                        Button("浏览全部 \(state.config.appRules.count) 个应用") {
                            appFilterMode = 1
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Pure SwiftUI LazyVStack + fixed 52pt rows + pre-rasterized 52x52 CGImage icons + zero AppKit NSPopUpButton/NSSwitch churn -> 120fps scrolling!
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredRules) { app in
                            AppRuleRowView(
                                app: app,
                                icon: state.iconsByBundleId[app.id],
                                isBusy: state.isUpdatingNativeBanner,
                                isPaused: state.petPaused,
                                onModeChange: { newMode in
                                    if let idx = state.config.appRules.firstIndex(where: { $0.id == app.id }) {
                                        state.config.appRules[idx].mode = newMode
                                    }
                                },
                                onToggleTakeover: { newVal in
                                    if let idx = state.config.appRules.firstIndex(where: { $0.id == app.id }) {
                                        state.config.appRules[idx].takenOver = newVal
                                    }
                                    state.handleAppTakeoverToggled(bundleId: app.bundleId, nowTakenOver: newVal)
                                },
                                onSilenceNative: {
                                    state.setNativeBannersSilenced(true, for: [app.bundleId])
                                },
                                onOpenSystemSettings: {
                                    state.openSystemNotificationSettings()
                                }
                            )
                            .equatable()
                            .padding(.horizontal, 18)
                            .frame(height: 52)
                            Divider()
                                .padding(.leading, 55)
                                .opacity(0.55)
                        }
                    }
                }
            }
        }
    }

    private func filterSegmentButton(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(title) \(count)")
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium).monospacedDigit())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(selected ? .primary : .secondary)
                .background(
                    selected ? Color(nsColor: .controlBackgroundColor) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                )
                .shadow(color: selected ? .black.opacity(0.12) : .clear, radius: 2, y: 1)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Keyword Rules & Live Tester

    @ViewBuilder
    private var rulesTabContent: some View {
        Text("命中以下关键词时，将优先覆盖应用的默认提醒级别（可按逗号分隔多个词）。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

        VStack(spacing: 8) {
            ForEach(state.config.keywordRules) { rule in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("包含：\(rule.keywords)")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("动作 → \(rule.action.label)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("删除") {
                        state.config.keywordRules.removeAll { $0.id == rule.id }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    Toggle("", isOn: Binding(
                        get: { rule.enabled },
                        set: { newVal in
                            if let idx = state.config.keywordRules.firstIndex(where: { $0.id == rule.id }) {
                                state.config.keywordRules[idx].enabled = newVal
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.07), lineWidth: 1))
            }
        }

        // Add new rule form
        HStack(spacing: 8) {
            TextField("新增关键词，如：老板, 报警, 快递", text: $newKeyword)
                .textFieldStyle(.roundedBorder)
            Picker("", selection: $newAction) {
                Text("大事醒目（红旗）").tag(AlertLevel.urgent)
                Text("日程提醒（铜铃）").tag(AlertLevel.calendar)
                Text("仅静默收纳").tag(AlertLevel.quiet)
            }
            .labelsHidden()
            .frame(width: 146)

            Button("添加规则") {
                let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                state.config.keywordRules.append(KeywordRule(keywords: trimmed, action: newAction))
                newKeyword = ""
            }
            .buttonStyle(.borderedProminent)
            .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(11)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))

        // Live rule tester
        VStack(alignment: .leading, spacing: 8) {
            Text("实时发送一条测试文案，看桌面上小宠物如何命中规则")
                .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                TextField("输入任意测试文案", text: $customTestBody)
                    .textFieldStyle(.roundedBorder)
                Button("发送到桌面宠物") {
                    state.sendTestNotification(bundleId: "com.electron.lark", title: "规则验证消息", body: customTestBody)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
    }

    // MARK: - Tab 3: Pet & Perch Preferences

    @ViewBuilder
    private var petTabContent: some View {
        Text("宠物角色与栖息位置完全解耦：任意宠物都可以扒刘海、蹲桌面或贴屏幕左/右边缘。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

        HStack(spacing: 10) {
            ForEach(PetKind.allCases) { pet in
                let selected = state.config.pet == pet
                Button {
                    state.setPet(pet)
                } label: {
                    VStack(spacing: 6) {
                        PetCharacterView(pet: pet, anchor: .desk, mood: nil, pulseToken: 0, mini: true)
                        Text(pet.displayName)
                            .font(.system(size: 13, weight: .semibold))
                        Text(pet.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(
                        selected ? Color(hex: "#2b7a58").opacity(0.13) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 13)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13)
                            .stroke(selected ? Color(hex: "#2b7a58") : Color.primary.opacity(0.08), lineWidth: selected ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }

        VStack(spacing: 10) {
            prefRow(title: "栖息位置", subtitle: "也可以直接按住桌面上的小宠物拖到边缘自动吸附") {
                Picker("", selection: Binding(
                    get: { state.config.anchor },
                    set: { state.setAnchor($0) }
                )) {
                    ForEach(PerchAnchor.allCases) { anchor in
                        Text(anchor.label).tag(anchor)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            prefRow(title: "无操作自动暂收气泡", subtitle: "不点击时自动收起气泡、仅留未读数字角标；鼠标移到气泡上自动暂停") {
                Picker("", selection: $state.config.autoFoldSeconds) {
                    Text("3 秒后暂收").tag(3)
                    Text("5 秒后暂收（默认）").tag(5)
                    Text("8 秒后暂收").tag(8)
                    Text("不自动暂收").tag(0)
                }
                .labelsHidden()
                .frame(width: 155)
            }

            prefRow(title: "拖拽靠近屏幕边缘自动磁吸", subtitle: "拖到顶部刘海或左右屏幕边框时松手自动吸附切换姿态") {
                Toggle("", isOn: $state.config.magneticSnap)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            prefRow(title: "接管时自动隐藏系统原横幅（推荐）", subtitle: "开启后勾选接管应用时自动关闭系统右上角弹窗，取消接管时自动恢复，避免重复弹窗") {
                Toggle("", isOn: Binding(
                    get: { state.config.autoSilenceMasterEnabled },
                    set: { state.setAutoSilenceMasterEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(state.isUpdatingNativeBanner)
            }

            prefRow(title: "正在使用该应用时不弹窗提醒", subtitle: "当前焦点就在该应用窗口中（如正在聊微信）时自动免打扰；按 ⌘W 关掉窗口后仍会正常提醒") {
                Toggle("", isOn: $state.config.suppressWhenAppIsFrontmost)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            prefRow(title: "全屏应用时自动避让", subtitle: "关闭后小宠物会继续浮在全屏应用上方（适合全屏写代码）") {
                Toggle("", isOn: Binding(
                    get: { state.config.hideInFullScreen },
                    set: {
                        state.config.hideInFullScreen = $0
                        state.onAnchorOrLayoutChanged?()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            prefRow(
                title: "完全磁盘访问权限（读取通知库）",
                subtitle: state.fdaStatus == .authorized
                    ? "已授权 · 实时监听 ~/Library/Group Containers/group.com.apple.usernoted/db2/db"
                    : "尚未授权 · 授权并重启应用后即可实时接管全机通知"
            ) {
                HStack(spacing: 8) {
                    Button("打开系统设置") { state.openSystemFullDiskAccess() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("重新检测") { state.recheckPermissionsAndRefresh() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    private func prefRow<Control: View>(title: String, subtitle: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.07), lineWidth: 1))
    }
}

/// Isolated toast overlay so toast appear/disappear animations never trigger a full diff of the 120+ app list.
private struct SettingsToastOverlay: View {
    @ObservedObject var state: AppState

    var body: some View {
        Group {
            if let toast = state.statusMessage {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThickMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.18), value: state.statusMessage)
    }
}

/// Zero-overhead native NSMenu presenter triggered ONLY on click (avoids allocating 100+ AppKit NSPopUpButtons during scroll).
@MainActor
private final class ModeMenuPresenter: NSObject {
    static let shared = ModeMenuPresenter()
    private var onSelect: (@MainActor (AppDeliveryMode) -> Void)?

    func present(current: AppDeliveryMode, onSelect: @escaping @MainActor (AppDeliveryMode) -> Void) {
        self.onSelect = onSelect
        let menu = NSMenu()
        for mode in AppDeliveryMode.allCases {
            let item = NSMenuItem(title: mode.label, action: #selector(handleSelect(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == current) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        DispatchQueue.main.async { [weak self] in
            self?.onSelect = nil
        }
    }

    @objc private func handleSelect(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = AppDeliveryMode(rawValue: raw) else { return }
        let cb = onSelect
        onSelect = nil
        cb?(mode)
    }
}

/// Pure SwiftUI capsule switch (avoids heavy AppKit NSSwitch allocation/teardown during 120fps scrolling).
private struct CompactToggleSwitch: View {
    let isOn: Bool
    let onToggle: @MainActor (Bool) -> Void

    var body: some View {
        Button {
            onToggle(!isOn)
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Color(hex: "#2b7a58") : Color.primary.opacity(0.16))
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            .animation(.easeOut(duration: 0.14), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}

/// Pure value-driven, Equatable row with pre-rasterized 52x52 CGImage icon and zero AppKit control bridging.
private struct AppRuleRowView: View, Equatable {
    let app: AppRule
    let icon: CGImage?
    let isBusy: Bool
    let isPaused: Bool
    let onModeChange: @MainActor (AppDeliveryMode) -> Void
    let onToggleTakeover: @MainActor (Bool) -> Void
    let onSilenceNative: @MainActor () -> Void
    let onOpenSystemSettings: @MainActor () -> Void

    nonisolated static func == (lhs: AppRuleRowView, rhs: AppRuleRowView) -> Bool {
        lhs.app == rhs.app
            && lhs.icon === rhs.icon
            && lhs.isBusy == rhs.isBusy
            && lhs.isPaused == rhs.isPaused
    }

    var body: some View {
        HStack(spacing: 11) {
            if let icon {
                Image(decorative: icon, scale: 2.0)
                    .frame(width: 26, height: 26)
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(hex: app.colorHex).opacity(0.22))
                    .overlay(
                        Text(String(app.displayName.prefix(1)))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(hex: app.colorHex))
                    )
                    .frame(width: 26, height: 26)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if !app.takenOver {
                        Text("系统原生通知")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else if isPaused {
                        Text("暂停中 · 系统原生通知")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        statusLabel
                    }
                }
            }

            Spacer()

            if app.takenOver {
                Button {
                    ModeMenuPresenter.shared.present(current: app.mode, onSelect: onModeChange)
                } label: {
                    HStack(spacing: 4) {
                        Text(app.mode.label)
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(width: 92, height: 24)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.primary.opacity(0.09), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            CompactToggleSwitch(isOn: app.takenOver, onToggle: onToggleTakeover)
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch app.nativeHealth {
        case .silent, .unknown:
            HStack(spacing: 4) {
                Circle().fill(Color(hex: "#2b7a58")).frame(width: 6, height: 6)
                Text("小宠物接管中")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#2b7a58"))
            }
        case .doublePopBanner:
            HStack(spacing: 6) {
                Text("系统横幅也在弹")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#c77b1a"))
                Button("静默原横幅", action: onSilenceNative)
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                    .disabled(isBusy)
            }
        case .disabled:
            HStack(spacing: 6) {
                Text("系统通知已关闭")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#d94e34"))
                Button("去开启", action: onOpenSystemSettings)
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
            }
        }
    }
}
