import Foundation
import AppKit
import CoreFoundation
import IOKit.pwr_mgt
import Darwin

public enum QuickToggleCategory: Int, CaseIterable, Sendable {
    case powerAndDisplay
    case securityAndClean
    case desktopAndSystem

    public var title: String {
        switch self {
        case .powerAndDisplay: return "电源与显示"
        case .securityAndClean: return "安全与清洁"
        case .desktopAndSystem: return "桌面与系统"
        }
    }
}

public enum QuickToggleID: String, CaseIterable, Codable, Sendable {
    // 电源与显示
    case lowPower
    case clamshell
    case keepAwake
    case darkMode
    case hideNotch
    case displays
    // 安全与清洁
    case lockScreen
    case screenSaver
    case cleanScreen
    case cleanKeyboard
    // 桌面与系统
    case hideDesktop
    case autoHideDock
    case autoHideMenuBar
    case lockDock
    case fastKeyRepeat
    case emptyTrash

    public var category: QuickToggleCategory {
        switch self {
        case .lowPower, .clamshell, .keepAwake, .darkMode, .hideNotch, .displays:
            return .powerAndDisplay
        case .lockScreen, .screenSaver, .cleanScreen, .cleanKeyboard:
            return .securityAndClean
        case .hideDesktop, .autoHideDock, .autoHideMenuBar, .lockDock, .fastKeyRepeat, .emptyTrash:
            return .desktopAndSystem
        }
    }

    public var isAction: Bool {
        switch self {
        case .displays, .lockScreen, .screenSaver, .emptyTrash:
            return true
        default:
            return false
        }
    }

    public var title: String {
        switch self {
        case .lowPower: return "省电模式"
        case .clamshell: return "合盖不休眠"
        case .keepAwake: return "保持亮屏"
        case .darkMode: return "深色模式"
        case .hideNotch: return "隐藏刘海儿"
        case .displays: return "显示器设置"
        case .lockScreen: return "锁屏"
        case .screenSaver: return "进入屏保"
        case .cleanScreen: return "清洁屏幕"
        case .cleanKeyboard: return "清洁键盘"
        case .hideDesktop: return "隐藏桌面文件"
        case .autoHideDock: return "隐藏程序坞"
        case .autoHideMenuBar: return "自动隐藏菜单栏"
        case .lockDock: return "锁定程序坞"
        case .fastKeyRepeat: return "键指如飞"
        case .emptyTrash: return "清倒废纸篓"
        }
    }

    public var symbolName: String {
        switch self {
        case .lowPower: return "battery.50"
        case .clamshell: return "cup.and.saucer.fill"
        case .keepAwake: return "sun.max.fill"
        case .darkMode: return "moon.fill"
        case .hideNotch: return "laptopcomputer"
        case .displays: return "display.2"
        case .lockScreen: return "lock.fill"
        case .screenSaver: return "sparkles.tv"
        case .cleanScreen: return "sparkles.rectangle.stack"
        case .cleanKeyboard: return "keyboard"
        case .hideDesktop: return "eye.slash.fill"
        case .autoHideDock: return "dock.rectangle"
        case .autoHideMenuBar: return "menubar.rectangle"
        case .lockDock: return "lock.rectangle.on.rectangle"
        case .fastKeyRepeat: return "hare.fill"
        case .emptyTrash: return "trash.fill"
        }
    }
}

public final class ToggleManager: @unchecked Sendable {
    public static let shared = ToggleManager()

    private let defaults = UserDefaults.standard
    private let hiddenKey = "macstat.toggles.hidden"
    private var sleepAssertionID: IOPMAssertionID = 0
    public private(set) var isKeepAwakeActive = false
    public var isCleanScreenActive = false
    public var isCleanKeyboardActive = false
    public var isHideNotchActive = false

    public var onToggleOverlay: ((QuickToggleID, Bool) -> Void)?
    public var onMessage: ((String) -> Void)?
    public var onAutomationDenied: ((String) -> Void)?

    public init() {}

    deinit {
        releaseKeepAwake()
    }

    public var hiddenToggles: Set<QuickToggleID> {
        get {
            let raw = defaults.stringArray(forKey: hiddenKey) ?? []
            return Set(raw.compactMap(QuickToggleID.init(rawValue:)))
        }
        set {
            defaults.set(newValue.map(\.rawValue), forKey: hiddenKey)
        }
    }

    public func visibleToggles(in category: QuickToggleCategory) -> [QuickToggleID] {
        let hidden = hiddenToggles
        return QuickToggleID.allCases.filter { $0.category == category && !hidden.contains($0) }
    }

    public func isActive(_ id: QuickToggleID) -> Bool {
        switch id {
        case .displays, .lockScreen, .screenSaver, .emptyTrash:
            return false
        case .lowPower:
            // macOS 27.4 pmset reports `powermode 1`, NOT `lowpowermode 1`.
            // ProcessInfo.processInfo.isLowPowerModeEnabled is the instant, authoritative system API.
            return ProcessInfo.processInfo.isLowPowerModeEnabled
        case .clamshell:
            return readPMSetCurrentValue("SleepDisabled") == "1"
        case .darkMode:
            let style = copyPrefString(domain: kCFPreferencesAnyApplication, key: "AppleInterfaceStyle")
            return style == "Dark"
        case .keepAwake:
            return isKeepAwakeActive
        case .cleanScreen:
            return isCleanScreenActive
        case .cleanKeyboard:
            return isCleanKeyboardActive
        case .hideDesktop:
            let create = copyPrefBool(domain: "com.apple.finder" as CFString, key: "CreateDesktop", defaultValue: true)
            return !create
        case .autoHideDock:
            return copyPrefBool(domain: "com.apple.dock" as CFString, key: "autohide", defaultValue: false)
        case .hideNotch:
            return isHideNotchActive
        case .autoHideMenuBar:
            return copyPrefBool(domain: kCFPreferencesAnyApplication, key: "_HIHideMenuBar", defaultValue: false)
        case .lockDock:
            return copyPrefBool(domain: "com.apple.dock" as CFString, key: "contents-immutable", defaultValue: false)
        case .fastKeyRepeat:
            let kr = copyPrefInt(domain: kCFPreferencesAnyApplication, key: "KeyRepeat", defaultValue: 6)
            return kr <= 2
        }
    }

    @MainActor private var sleepDisabled = false
    @MainActor private var lastPowerRead = -Double.infinity
    @MainActor private var readingPower = false
    @MainActor private var changingPower = false
    @MainActor public var onPowerStateChanged: (() -> Void)?

    // UI reads never wait for pmset. Coalesce concurrent requests across panels.
    @MainActor public func displayState(_ id: QuickToggleID) -> Bool {
        guard id == .clamshell else { return isActive(id) }
        if !readingPower && !changingPower && ProcessInfo.processInfo.systemUptime - lastPowerRead >= 3 {
            readingPower = true
            Task {
                let value = await readPower()
                readingPower = false
                lastPowerRead = ProcessInfo.processInfo.systemUptime
                if !changingPower, let value, value != sleepDisabled {
                    sleepDisabled = value
                    onPowerStateChanged?()
                }
            }
        }
        return sleepDisabled
    }

    private func readPower() async -> Bool? {
        await Task.detached(priority:.utility) { [self] in
            readPMSetCurrentValue("SleepDisabled").map { $0 == "1" }
        }.value
    }

    @MainActor
    public func perform(_ id: QuickToggleID, onUpdate: @escaping @MainActor () -> Void) {
        switch id {
        case .displays:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
            onUpdate()
        case .lowPower:
            let target = !isActive(.lowPower)
            HelperClient.shared.sendAsync(.lowPower(target)) { [weak self] res in
                DispatchQueue.main.async {
                    if case let .failure(err) = res {
                        self?.onMessage?(err.localizedDescription)
                    }
                    onUpdate()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    onUpdate()
                }
            }
        case .clamshell:
            guard !changingPower else { return }
            changingPower = true
            Task { [self] in
                guard let current = await readPower() else {
                    changingPower = false
                    onMessage?("无法读取合盖休眠状态，请稍后再试。")
                    onUpdate()
                    return
                }
                HelperClient.shared.sendAsync(.disableSleep(!current)) { [weak self] result in
                    Task { @MainActor in
                        guard let self else { return }
                        if case let .failure(err) = result { self.onMessage?(err.localizedDescription) }
                        self.sleepDisabled = await self.readPower() ?? current
                        self.lastPowerRead = ProcessInfo.processInfo.systemUptime
                        self.changingPower = false
                        onUpdate()
                    }
                }
            }
        case .darkMode:
            runAppleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode") {
                onUpdate()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                onUpdate()
            }
        case .lockScreen:
            lockScreenImmediate()
            onUpdate()
        case .keepAwake:
            if isKeepAwakeActive {
                releaseKeepAwake()
            } else {
                acquireKeepAwake()
            }
            onUpdate()
        case .screenSaver:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
            onUpdate()
        case .cleanScreen:
            isCleanScreenActive.toggle()
            onToggleOverlay?(.cleanScreen, isCleanScreenActive)
            onUpdate()
        case .cleanKeyboard:
            isCleanKeyboardActive.toggle()
            onToggleOverlay?(.cleanKeyboard, isCleanKeyboardActive)
            onUpdate()
        case .hideDesktop:
            let newCreate = isActive(.hideDesktop)
            runProcessSequence([
                ("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", newCreate ? "true" : "false"]),
                ("/usr/bin/killall", ["Finder"])
            ]) {
                onUpdate()
            }
        case .autoHideDock:
            let target = !isActive(.autoHideDock)
            runProcessSequence([
                ("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", target ? "true" : "false"]),
                ("/usr/bin/killall", ["Dock"])
            ]) {
                onUpdate()
            }
        case .hideNotch:
            isHideNotchActive.toggle()
            onToggleOverlay?(.hideNotch, isHideNotchActive)
            onUpdate()
        case .autoHideMenuBar:
            runAppleScript("tell application \"System Events\" to tell dock preferences to set autohide menu bar to not autohide menu bar") {
                onUpdate()
            }
        case .emptyTrash:
            let alert = NSAlert()
            alert.messageText = "清倒废纸篓"
            alert.informativeText = "确定要永久清空废纸篓中的所有项目吗？"
            alert.addButton(withTitle: "清倒")
            alert.addButton(withTitle: "取消")
            alert.alertStyle = .warning
            if alert.runModal() == .alertFirstButtonReturn {
                runAppleScript("tell application \"Finder\" to empty the trash") {
                    onUpdate()
                }
            } else {
                onUpdate()
            }
        case .lockDock:
            let target = !isActive(.lockDock)
            runProcessSequence([
                ("/usr/bin/defaults", ["write", "com.apple.dock", "contents-immutable", "-bool", target ? "true" : "false"]),
                ("/usr/bin/killall", ["Dock"])
            ]) {
                onUpdate()
            }
        case .fastKeyRepeat:
            let fast = !isActive(.fastKeyRepeat)
            let kr = fast ? "1" : "6"
            let ikr = fast ? "10" : "25"
            runProcessSequence([
                ("/usr/bin/defaults", ["write", "-g", "KeyRepeat", "-int", kr]),
                ("/usr/bin/defaults", ["write", "-g", "InitialKeyRepeat", "-int", ikr])
            ]) {
                onUpdate()
            }
        }
    }

    public func releaseKeepAwake() {
        if isKeepAwakeActive && sleepAssertionID != 0 {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
        }
        isKeepAwakeActive = false
    }

    private func acquireKeepAwake() {
        var assertionID: IOPMAssertionID = 0
        let reason = "MacStat 保持亮屏" as CFString
        let kr = IOPMAssertionCreateWithName(
            kIOPMAssertionTypeNoDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &assertionID
        )
        if kr == kIOReturnSuccess {
            sleepAssertionID = assertionID
            isKeepAwakeActive = true
        }
    }

    private func lockScreenImmediate() {
        let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY)
        if let handle, let sym = dlsym(handle, "SACLockScreenImmediate") {
            let fn = unsafeBitCast(sym, to: (@convention(c) () -> Int32).self)
            _ = fn()
            dlclose(handle)
        } else {
            runProcessSequence([("/usr/bin/pmset", ["displaysleepnow"])]) {}
        }
    }

    // SleepDisabled can appear in the global section on newer systems.
    private func readPMSetCurrentValue(_ key: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return nil }
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        var inCurrent = false
        var globalValue: String?
        for rawLine in out.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Currently in use:") {
                inCurrent = true
                continue
            }
            if !inCurrent {
                let fields = line.split(whereSeparator: { $0.isWhitespace })
                if fields.count >= 2 && fields[0] == key { globalValue = String(fields[1]) }
                continue
            }
            if line.hasSuffix(":") && !line.hasPrefix(key) {
                break
            }
            if line.hasPrefix(key) {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2 && String(parts[0]) == key {
                    return String(parts[1])
                }
            }
        }
        return globalValue
    }

    private func copyPrefString(domain: CFString, key: String) -> String? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key as CFString, domain) as? String
    }

    private func copyPrefBool(domain: CFString, key: String, defaultValue: Bool) -> Bool {
        CFPreferencesAppSynchronize(domain)
        guard let val = CFPreferencesCopyAppValue(key as CFString, domain) else { return defaultValue }
        if let num = val as? NSNumber { return num.boolValue }
        if let str = val as? String { return str == "1" || str.lowercased() == "true" }
        return defaultValue
    }

    private func copyPrefInt(domain: CFString, key: String, defaultValue: Int) -> Int {
        CFPreferencesAppSynchronize(domain)
        guard let val = CFPreferencesCopyAppValue(key as CFString, domain) else { return defaultValue }
        if let num = val as? NSNumber { return num.intValue }
        if let str = val as? String, let i = Int(str) { return i }
        return defaultValue
    }

    private func runProcessSequence(_ commands: [(String, [String])], onComplete: @escaping @MainActor () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            for (path, args) in commands {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: path)
                proc.arguments = args
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                try? proc.run()
                proc.waitUntilExit()
            }
            DispatchQueue.main.async {
                onComplete()
            }
        }
    }

    private func runAppleScript(_ script: String, onComplete: @escaping @MainActor () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            let errPipe = Pipe()
            proc.standardOutput = Pipe()
            proc.standardError = errPipe
            try? proc.run()
            proc.waitUntilExit()

            let status = proc.terminationStatus
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            DispatchQueue.main.async {
                if status != 0 {
                    let lower = errText.lowercased()
                    if errText.contains("-1743") || lower.contains("not authorized") {
                        self?.onAutomationDenied?(errText)
                    } else if !errText.isEmpty && !errText.contains("-128") {
                        self?.onMessage?(errText)
                    }
                }
                onComplete()
            }
        }
    }
}
