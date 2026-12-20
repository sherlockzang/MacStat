import AppKit
import CoreGraphics
import ApplicationServices

private final class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
public final class OverlayController {
    public static let shared = OverlayController()

    private var cleanScreenWindows: [NSWindow] = []
    private var notchWindows: [NSWindow] = []
    private var keyboardHUDWindow: NSWindow?
    private var keyTap: CFMachPort?
    private var keyTapSource: CFRunLoopSource?
    private var escCount = 0
    private var lastEscTime: TimeInterval = 0
    private var escMonitor: Any?

    public var onCleanScreenExit: (() -> Void)?
    public var onCleanKeyboardExit: (() -> Void)?

    public func setCleanScreen(active: Bool) {
        if active {
            showCleanScreen()
        } else {
            hideCleanScreen()
        }
    }

    private func showCleanScreen() {
        hideCleanScreen()
        escCount = 0
        NSApp.activate(ignoringOtherApps: true)
        for screen in NSScreen.screens {
            let win = KeyableBorderlessWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            win.backgroundColor = .black
            win.appearance = NSAppearance(named: .darkAqua)
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.isReleasedWhenClosed = false

            let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            let hint = NSTextField(labelWithString: "清洁屏幕模式 · 连按 3 次 ESC 或点击右上角退出")
            hint.font = .preferredFont(forTextStyle: .title3)
            hint.textColor = .secondaryLabelColor
            hint.alignment = .center
            hint.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(hint)

            let exitBtn = NSButton(title: "退出", target: self, action: #selector(exitCleanScreenClicked))
            exitBtn.bezelStyle = .push
            if #available(macOS 26.0, *) {
                exitBtn.borderShape = .capsule
            }
            exitBtn.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(exitBtn)

            NSLayoutConstraint.activate([
                hint.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                hint.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                exitBtn.topAnchor.constraint(equalTo: container.topAnchor, constant: 48),
                exitBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -32)
            ])

            win.contentView = container
            win.makeKeyAndOrderFront(nil)
            cleanScreenWindows.append(win)
        }
        startEscMonitor()
    }

    private func hideCleanScreen() {
        stopEscMonitor()
        for win in cleanScreenWindows {
            win.orderOut(nil)
            win.close()
        }
        cleanScreenWindows.removeAll()
    }

    @objc private func exitCleanScreenClicked() {
        hideCleanScreen()
        onCleanScreenExit?()
    }

    private func startEscMonitor() {
        stopEscMonitor()
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // ESC
                let now = Date().timeIntervalSince1970
                if now - self.lastEscTime < 1.2 {
                    self.escCount += 1
                } else {
                    self.escCount = 1
                }
                self.lastEscTime = now
                if self.escCount >= 3 {
                    self.exitCleanScreenClicked()
                    return nil
                }
            }
            return event
        }
    }

    private func stopEscMonitor() {
        if let m = escMonitor {
            NSEvent.removeMonitor(m)
            escMonitor = nil
        }
    }

    @discardableResult
    public func setHideNotch(active: Bool) -> Bool {
        if active {
            return showHideNotch()
        } else {
            hideNotchWindows()
            return false
        }
    }

    private func showHideNotch() -> Bool {
        hideNotchWindows()
        let notchedScreens = NSScreen.screens.filter { $0.safeAreaInsets.top > 0 }
        guard !notchedScreens.isEmpty else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "未检测到刘海屏幕"
            alert.informativeText = "当前连接的显示屏没有刘海安全区，无需启用“隐藏刘海儿”。"
            alert.addButton(withTitle: "好")
            alert.runModal()
            return false
        }
        for screen in notchedScreens {
            let h = screen.safeAreaInsets.top
            let rect = NSRect(x: screen.frame.minX, y: screen.frame.maxY - h, width: screen.frame.width, height: h)
            let win = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            win.backgroundColor = .black
            win.isOpaque = true
            win.ignoresMouseEvents = true
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) - 1)
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.isReleasedWhenClosed = false
            win.orderFrontRegardless()
            notchWindows.append(win)
        }
        return true
    }

    private func hideNotchWindows() {
        for win in notchWindows {
            win.orderOut(nil)
            win.close()
        }
        notchWindows.removeAll()
    }

    @discardableResult
    public func setCleanKeyboard(active: Bool) -> Bool {
        if active {
            return startCleanKeyboard()
        } else {
            stopCleanKeyboard()
            return true
        }
    }

    private func startCleanKeyboard() -> Bool {
        if !AXIsProcessTrusted() {
            NSApp.activate(ignoringOtherApps: true)
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)

            let alert = NSAlert()
            alert.messageText = "需要辅助功能权限"
            alert.informativeText = "“清洁键盘”需要辅助功能权限以临时拦截按键。请在系统设置 → 隐私与安全性 → 辅助功能 中勾选 MacStat 后重试。"
            alert.addButton(withTitle: "前往系统设置授权")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            return false
        }

        stopCleanKeyboard()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) |
                   CGEventMask(1 << CGEventType.keyUp.rawValue) |
                   CGEventMask(1 << CGEventType.flagsChanged.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                return Unmanaged.passUnretained(event)
            }
            return nil
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: nil
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        keyTap = tap
        keyTapSource = source

        showKeyboardHUD()
        return true
    }

    private func stopCleanKeyboard() {
        if let tap = keyTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let src = keyTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        keyTap = nil
        keyTapSource = nil

        if let hud = keyboardHUDWindow {
            hud.orderOut(nil)
            hud.close()
            keyboardHUDWindow = nil
        }
    }

    private func showKeyboardHUD() {
        let size = NSSize(width: 318, height: 133)
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let rect = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        let win = NSPanel(contentRect: rect, styleMask: [.titled, .hudWindow, .utilityWindow], backing: .buffered, defer: false)
        win.title = "清洁键盘"
        win.hidesOnDeactivate = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isMovableByWindowBackground = true
        win.level = .floating
        win.isReleasedWhenClosed = false

        let content = NSView(frame: NSRect(origin: .zero, size: size))
        let label = NSTextField(labelWithString: "键盘输入已暂停。擦拭后，点击下方按钮恢复。")
        label.font = .systemFont(ofSize: 13)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        let btn = NSButton(title: "解锁键盘", target: self, action: #selector(unlockKeyboardClicked))
        btn.bezelStyle = .push
        btn.controlSize = .large
        if #available(macOS 26.0, *) {
            btn.borderShape = .capsule
        }
        btn.image = NSImage(systemSymbolName: "lock.open", accessibilityDescription: nil)
        btn.imagePosition = .imageLeading
        btn.keyEquivalent = "\r"
        btn.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(label)
        content.addSubview(btn)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 26),
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            btn.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 18),
            btn.centerXAnchor.constraint(equalTo: content.centerXAnchor)
        ])

        win.contentView = content
        win.orderFrontRegardless()
        keyboardHUDWindow = win
    }

    @objc private func unlockKeyboardClicked() {
        stopCleanKeyboard()
        onCleanKeyboardExit?()
    }
}
