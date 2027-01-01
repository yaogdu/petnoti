<div align="center">

<img src="docs/cover.jpg" alt="PetNoti — 我给 Mac 养了只猫，专门替我盯飞书" width="100%" />

# PetNoti

**给你的 Mac 养一只桌面小宠物，优雅接管全机系统通知。**

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-111111?logo=apple&logoColor=white)](https://github.com/yaogdu/petnoti/releases/latest)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](Package.swift)
[![Release](https://img.shields.io/github/v/release/yaogdu/petnoti?color=2b7a58&label=Download)](https://github.com/yaogdu/petnoti/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[下载安装包 (DMG / ZIP)](https://github.com/yaogdu/petnoti/releases/latest) · [观看 1080p 完整宣传片 (48s 带配音)](https://github.com/yaogdu/petnoti/releases/download/v0.1.0/PetNoti-Demo-1080p.mp4) · [权限与隐私说明](#隐私与权限说明)

</div>

---

## 效果预览

<div align="center">
  <img src="docs/demo.gif" alt="PetNoti 动态演示：通知弹出、5 秒自动暂收角标、关键词分级、拖拽磁吸与切换宠物" width="760" />
  <br />
  <sub>
    🎬 完整 1080p 有声宣传片（48s）：
    <a href="https://github.com/yaogdu/petnoti/releases/download/v0.1.0/PetNoti-Demo-1080p.mp4">点击下载 / 播放 PetNoti-Demo-1080p.mp4</a>
  </sub>
</div>

---

## 为什么做 PetNoti？

macOS 原生右上角通知横幅既容易打断心流，又很难按内容轻重分级——飞书 `@了你`、快开会的日历提醒、网盘「同步完成」和微信消息全部一视同仁地糊在右上角。

**PetNoti** 是一款 100% 原生 Swift / SwiftUI / AppKit 开发的轻量级 macOS 桌面小宠物，只读监听本机通知库，把散落的系统通知收束到可爱、不抢焦点的小宠物身边：

- **双独立透明悬浮窗（原地不跳、绝不抢焦点）**：宠物本体与菜单/气泡彻底解耦，点击宠物展开菜单时宠物 1 像素不动，浮层按屏幕剩余空间自动上下/左右避让；写代码、打字时永远不抢输入框焦点。
- **3 只宠物 × 4 种栖息姿态自由组合**：内置 **Mochi（奶油团雀猫）**、**Poko（发条邮差柴）**、**Pip（玻璃眸小夜灵）** 三个原生矢量角色；支持直接拖拽磁吸到 **顶部刘海 / 左边缘 / 右边缘**，或随意放在 **桌面任意角落**（自带编织杯垫），支持全屏应用悬浮。
- **5 秒自动暂收 + 悬停暂停 + 跳转清零**：新消息弹出后默认 5 秒自动折叠成宠物身边的未读红点数字（鼠标移到卡片上自动暂停倒计时）；点击「跳到应用」或直接 `⌘Tab` 切回对应应用，自动清除该应用的全部未读角标。
- **应用 × 关键词精细分流**：
  - 🚩 **大事醒目（举红旗）**：命中 `@了你`、`紧急`、`评审`、`奶茶` 等自定义关键词或高优应用。
  - 🔔 **日程提醒（摇铜铃）**：日历会议、验证码等时间敏感事件（自动去重系统日历全天日程的后台重推，不再反复打扰）。
  - 🤫 **静默收纳**：网盘同步完成等后台消息只闪一下轻提示，不弹大卡片。
- **自动零双弹 & 安全还原**：自动扫描本机全部应用；开启接管时自动静默系统原生右上角横幅，取消接管、暂停值守或退出 PetNoti 时自动按位还原原始通知配置（完整保留日历 `style=2` 持续提醒及声音/角标/预览设置）。
- **前台焦点自动免打扰**：正在微信/飞书等应用窗口内聊天时自动免打扰；按 `⌘W` 关掉窗口、切去别的应用或锁屏期间仍正常接管提醒。

---

## 快速安装

### 方式一：直接下载安装包（推荐）

1. 前往 [**Releases 页面**](https://github.com/yaogdu/petnoti/releases/latest) 下载 `PetNoti-v0.1.0-macOS.dmg`（或 `PetNoti-v0.1.0-macOS.zip`）。
2. 将 `PetNoti.app` 拖入 `/Applications`（应用程序）文件夹并打开。
3. 首次打开会提示授予 **完全磁盘访问权限（Full Disk Access）**：
   - 打开 **系统设置 → 隐私与安全性 → 完全磁盘访问权限**，打开 **PetNoti** 开关并重启一次即可生效。
4. 右键点击顶部菜单栏爪印图标 🐾，点击 **「发一条测试消息」** 即可立刻体验！

> **首次打开 Gatekeeper 提示**：当前发布包已使用 Apple Developer ID + Hardened Runtime 签名（暂未提交 Apple 公证）。若首次双击提示“无法验证开发者”，右键 `PetNoti.app` → 点击 **打开**，或在终端执行：
> ```bash
> xattr -cr /Applications/PetNoti.app
> ```

### 方式二：从源码编译安装

需要 **macOS 14.0+**（已在 macOS 26.4.1 实机验证）及 **Swift 6.0+ / Xcode Command Line Tools**：

```bash
git clone https://github.com/yaogdu/petnoti.git
cd petnoti

# 运行全部 10 项单元测试
swift test

# Release 编译、自动签名并安装到 /Applications/PetNoti.app
./build_app.sh
```

> 若本机钥匙串存在 `Developer ID Application` 证书，`build_app.sh` 会自动提取其唯一 SHA-1 进行 Hardened Runtime 签名（也可通过环境变量 `PETNOTI_SIGN_ID` 指定），后续重新编译覆盖安装无需重新授予完全磁盘访问权限。

---

## 隐私与权限说明

- **100% 纯本地运行，零网络请求，零数据上传**。
- **为什么需要「完全磁盘访问权限（Full Disk Access）」？**
  macOS 将系统通知中心 SQLite 数据库保存在受 TCC 保护的容器路径中（macOS 15/26+ 为 `~/Library/Group Containers/group.com.apple.usernoted/db2/db`，macOS 14 为 `$(DARWIN_USER_DIR)/com.apple.notificationcenter/db2/db`）。PetNoti 仅将该数据库与 `-wal` 拷贝到隔离临时目录做只读查询，永不锁库，也不会篡改数据库。
- **微信隐私预览说明**：若微信未开启「通知显示消息详情」，系统通知库中仅含占位文本；在微信设置中开启消息详情后，小宠物即可直接展示发件人与消息正文。

---

## 项目结构

```text
PetNoti/
├── Package.swift                      # Swift 6.0 SwiftPM 工程定义（零第三方依赖）
├── build_app.sh                       # Release 构建、签名与安装脚本
├── Sources/
│   ├── PetNotiCore/                   # 纯核心引擎（可独立单测）
│   │   ├── Models.swift               # 配置模型、宠物/锚点枚举、通知数据结构
│   │   ├── NotificationParser.swift   # usernoted 二进制 plist 载荷解析（含 req[iden]）
│   │   ├── RuleEngine.swift           # 应用/关键词分流引擎与日历持久化事件去重
│   │   ├── NcPrefsReader.swift        # 跨版本 ncprefs 读写、按位静默/还原与退出围栏
│   │   └── UsernotedWatcher.swift     # kqueue + WAL 隔离快照监听、预约提醒与库重建自愈
│   └── PetNoti/                       # 原生 macOS UI 与窗口管理
│       ├── AppState.swift             # 全局状态、后台 52×52 图标光栅化、前台窗口免打扰
│       ├── FloatingPetPanel.swift     # 双独立透明 NSPanel、磁吸拖拽与多屏坐标管理
│       ├── BubbleAndQuickViews.swift  # 通知卡片栈、2pt 倒计时条与快捷浮层
│       ├── PetArtwork.swift           # Mochi / Poko / Pip 原生 SwiftUI 矢量绘制与弹性动效
│       ├── SettingsWindowView.swift   # 原生双栏设置窗口（120fps 纯 SwiftUI 应用列表）
│       └── PetNotiApp.swift           # 单实例 flock 互斥、菜单栏与标准 macOS 快捷键
├── Tests/PetNotiCoreTests/            # 10 项核心单元测试
└── docs/                              # README 封面与动态演示 GIF
```

---

## License

[MIT](LICENSE)
