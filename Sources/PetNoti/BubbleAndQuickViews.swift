import PetNotiCore
import SwiftUI

/// Dedicated pet-only floating view placed inside `petPanel` so clicking/opening menus or bubbles
/// NEVER moves or resizes the pet by even 1 pixel.
struct FloatingPetView: View {
    @ObservedObject var state: AppState
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: (CGPoint) -> Void

    var body: some View {
        ZStack(alignment: badgeAlignment) {
            PetCharacterView(
                pet: state.config.pet,
                anchor: state.config.anchor,
                mood: state.petPaused ? nil : state.currentMood,
                pulseToken: state.arrivalPulseToken
            )
            .opacity(state.petPaused ? 0.58 : 1.0)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { _ in
                        onDragChanged(NSEvent.mouseLocation)
                    }
                    .onEnded { _ in
                        onDragEnded(NSEvent.mouseLocation)
                    }
            )
            .onTapGesture {
                state.quickPopoverOpen.toggle()
                if state.quickPopoverOpen {
                    state.refreshNcPrefsHealth()
                }
                state.onAnchorOrLayoutChanged?()
            }

            // Subtle sleeping cue when paused (no unread badge competing)
            if state.petPaused && state.queue.isEmpty {
                Text("zZ")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 19)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    .offset(badgeOffset)
                    .allowsHitTesting(false)
            }

            // Clean unread count badge positioned strictly outside ears/flag
            if !state.queue.isEmpty {
                Button {
                    state.toggleUnreadExpansion()
                } label: {
                    Text(state.queue.count > 99 ? "99+" : "\(state.queue.count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(
                            Capsule()
                                .fill(Color(hex: "#d94e34"))
                                .overlay(Capsule().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        )
                        .shadow(color: Color(hex: "#d94e34").opacity(0.38), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .offset(badgeOffset)
                .help("点击展开或暂收 \(state.queue.count) 条未读消息")
            }
        }
        .padding(14)
        .fixedSize()
    }

    private var badgeAlignment: Alignment {
        switch state.config.anchor {
        case .notch, .desk, .right: return .topLeading
        case .left: return .topTrailing
        }
    }

    private var badgeOffset: CGSize {
        switch state.config.anchor {
        case .notch: return CGSize(width: -16, height: 6)
        case .desk:  return CGSize(width: -4, height: 10)
        case .right: return CGSize(width: -6, height: 4)
        case .left:  return CGSize(width: 6, height: 4)
        }
    }
}

/// Separate floating surface view placed inside `surfacePanel` (Quick Popover, Notification Bubble, or Quiet Whisper).
/// Anchors dynamically above/below/beside `petPanel` based on available screen space without ever moving the pet.
struct FloatingSurfaceView: View {
    @ObservedObject var state: AppState

    var body: some View {
        Group {
            if state.quickPopoverOpen {
                QuickPopoverView(state: state)
            } else if !state.bubbleFolded, let item = state.currentItem {
                NotificationBubbleDeckView(state: state, item: item)
            } else if let whisper = state.quietWhisperText {
                Text(whisper)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
        }
        .padding(14)
        .fixedSize()
    }
}

/// Unified Notification Bubble Card with stacked postcard backing + 2pt hover-pausing auto-fold bar.
struct NotificationBubbleDeckView: View {
    @ObservedObject var state: AppState
    let item: NotificationItem

    private var accentColor: Color {
        switch item.level {
        case .urgent:   return Color(hex: "#d94e34")
        case .calendar: return Color(hex: "#c77b1a")
        case .normal:   return Color(hex: "#2b7a58")
        case .quiet:    return .secondary
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if state.queue.count >= 3 {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                        .rotationEffect(.degrees(1.8))
                        .offset(x: 4, y: -6)
                }
                if state.queue.count >= 2 {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.primary.opacity(0.1), lineWidth: 1))
                        .rotationEffect(.degrees(-1.8))
                        .offset(x: -4, y: -3)
                }

                VStack(alignment: .leading, spacing: 7) {
                    // Header: App + Triage Tag
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(hex: item.colorHex))
                            .frame(width: 8, height: 8)
                        Text(item.appName)
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer(minLength: 6)
                        Text(item.triageTag)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(item.level == .normal ? .secondary : accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                (item.level == .normal ? Color.primary.opacity(0.06) : accentColor.opacity(0.14)),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }

                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(2)

                    if item.body != item.title {
                        Text(item.body)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if item.isWeChatMaskedPreview {
                        Text("提示：微信当前未开启“通知显示消息详情”，打开后宠物可直接显示发件人与正文。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: "#2b7a58"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(hex: "#2b7a58").opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                    }

                    Divider().opacity(0.5)

                    HStack(spacing: 6) {
                        Button {
                            state.jumpToCurrentApp()
                        } label: {
                            Text(item.level == .calendar && item.deepLinkURL != nil ? "直接入会" : "跳到\(item.appName)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        }
                        .buttonStyle(.plain)
                        .help("打开 \(item.appName) 并标记该应用全部未读为已读")

                        Button("暂收") {
                            state.foldBubble()
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))

                        Button("已读") {
                            state.dismissCurrent()
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)

                        Spacer(minLength: 4)

                        if state.queue.count > 1 {
                            Button("下一条") {
                                state.nextNotification()
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(alignment: .leading) {
                    if item.level == .urgent || item.level == .calendar {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(accentColor)
                            .frame(width: 3)
                            .padding(.vertical, 10)
                            .padding(.leading, 1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if state.config.autoFoldSeconds > 0 {
                        AutoFoldProgressHairline(ticker: state.foldTicker, color: accentColor)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(item.level == .urgent ? accentColor.opacity(0.35) : Color.primary.opacity(0.11), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
            }

            if state.queue.count > 1 {
                HStack {
                    Text("第 \(state.activeIndex + 1) / \(state.queue.count) 条未读")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全部已读") {
                        state.clearAllUnread()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
            }
        }
        .frame(width: 336)
        .onHover { hovering in
            state.isHoveringBubble = hovering
        }
        .onDisappear {
            state.isHoveringBubble = false
        }
    }
}

private struct AutoFoldProgressHairline: View {
    @ObservedObject var ticker: AutoFoldTicker
    let color: Color

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(color.opacity(0.55))
                .frame(width: geo.size.width * max(0, min(1, ticker.progress)), height: 2)
        }
        .frame(height: 2)
    }
}

/// Layer 1: Compact Quick Popover triggered by clicking the pet or Menu Bar icon.
struct QuickPopoverView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Clean Pet Takeover Pause/Resume Switch (instant mental model!)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.petPaused ? "小宠物已暂停接管" : "小宠物正在值守")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(state.petPaused ? "已临时恢复系统原生通知" : "已接管 \(state.config.appRules.filter { $0.takenOver }.count) 个应用的桌面提醒")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { !state.petPaused },
                    set: { state.togglePetPaused(!$0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(state.isUpdatingNativeBanner)
            }
            .padding(10)
            .background(Color(hex: "#2b7a58").opacity(state.petPaused ? 0.06 : 0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color(hex: "#2b7a58").opacity(state.petPaused ? 0.14 : 0.3), lineWidth: 1)
            )

            if state.fdaStatus != .authorized {
                VStack(alignment: .leading, spacing: 6) {
                    Text("需要授予完全磁盘访问权限")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: "#c77b1a"))
                    Text("用于纯本地读取 macOS 通知库（usernoted），不上传任何数据。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("前往系统设置开启") {
                            state.openSystemFullDiskAccess()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("重新检测") {
                            state.recheckPermissionsAndRefresh()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color(hex: "#c77b1a").opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            // Switch Pet
            VStack(alignment: .leading, spacing: 6) {
                Text("切换宠物")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(PetKind.allCases) { pet in
                        let selected = state.config.pet == pet
                        Button {
                            state.setPet(pet)
                        } label: {
                            VStack(spacing: 3) {
                                PetCharacterView(pet: pet, anchor: .desk, mood: nil, pulseToken: 0, mini: true)
                                Text(pet.displayName)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color(hex: "#2b7a58").opacity(0.14) : Color.primary.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(selected ? Color(hex: "#2b7a58") : Color.primary.opacity(0.08), lineWidth: selected ? 1.4 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Switch Anchor
            VStack(alignment: .leading, spacing: 6) {
                Text("栖息位置")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    ForEach(PerchAnchor.allCases) { anchor in
                        let selected = state.config.anchor == anchor
                        Button {
                            state.setAnchor(anchor)
                        } label: {
                            Text(anchor.label)
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 27)
                                .background(
                                    selected ? Color.primary : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .foregroundStyle(selected ? Color(nsColor: .windowBackgroundColor) : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Quiet sync log & unread summary
            HStack {
                Text(state.quietItems.isEmpty ? "静默收纳目前为空" : "静默收纳了 \(state.quietItems.count) 条后台通知")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.quietItems.isEmpty {
                    Button("清空") { state.clearQuietHistory() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))

            // Primary CTA -> Layer 2 Native Settings Window
            Button {
                state.quickPopoverOpen = false
                state.onAnchorOrLayoutChanged?()
                state.onOpenSettings?()
            } label: {
                HStack {
                    Text("接管规则与通知设置…")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("⌘,")
                        .font(.system(size: 11, design: .monospaced))
                        .opacity(0.75)
                }
                .padding(.horizontal, 12)
                .frame(height: 33)
                .background(Color.primary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .frame(width: 286)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 22, y: 12)
    }
}
