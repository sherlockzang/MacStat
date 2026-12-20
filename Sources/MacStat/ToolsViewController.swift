import AppKit
import MacStatCore
import UniformTypeIdentifiers

final class ToolTile: NSButton, NSDraggingSource {
    var move: ((Int,Int) -> Void)?
    private static let dragType = NSPasteboard.PasteboardType("local.macstat.tile")
    private var hover = false { didSet { needsDisplay = true } }
    private var dragTarget = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event:NSEvent) { hover = true }
    override func mouseExited(with event:NSEvent) { hover = false }
    func enableSorting(_ action:@escaping (Int,Int)->Void) {
        move = action
        registerForDraggedTypes([Self.dragType])
    }
    override func mouseDown(with event:NSEvent) {
        guard move != nil, let window else { super.mouseDown(with:event); return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching:[.leftMouseDragged,.leftMouseUp]) {
            let point = next.locationInWindow
            if next.type == .leftMouseUp {
                if bounds.contains(convert(point,from:nil)) { performClick(nil) }
                return
            }
            if hypot(point.x-start.x,point.y-start.y) < 5 { continue }
            let data = NSPasteboardItem()
            data.setString(String(tag),forType:Self.dragType)
            let item = NSDraggingItem(pasteboardWriter:data)
            let preview = NSImage(size:bounds.size)
            if let rep = bitmapImageRepForCachingDisplay(in:bounds) {
                cacheDisplay(in:bounds,to:rep)
                preview.addRepresentation(rep)
            }
            item.setDraggingFrame(bounds,contents:preview)
            beginDraggingSession(with:[item],event:next,source:self)
            return
        }
    }
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation {
        context == .withinApplication ? .move : []
    }
    private func source(_ info:NSDraggingInfo)->ToolTile? {
        guard let tile = info.draggingSource as? ToolTile, tile !== self, tile.window === window,
              tile.appIcon == appIcon, tile.move != nil, move != nil else { return nil }
        return tile
    }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {
        dragTarget = source(sender) != nil
        return dragTarget ? .move : []
    }
    override func draggingExited(_ sender:NSDraggingInfo?) { dragTarget = false }
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        dragTarget = false
        guard let from = source(sender) else { return false }
        move?(from.tag,tag)
        return true
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    var active = false { didSet { needsDisplay = true } }
    var appIcon = false
    override func draw(_ rect: NSRect) {
        let raised = hover && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let center = NSPoint(x: bounds.midX, y: isFlipped ? 26 : bounds.height-26)
        if dragTarget {
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(roundedRect:bounds.insetBy(dx:2,dy:2),xRadius:12,yRadius:12)
            path.lineWidth = 2
            path.stroke()
        }
        let radius:CGFloat = raised ? 26 : 24
        let circle = NSRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2)
        if !appIcon || isHighlighted || hover {
            let fill: NSColor = active ? .controlAccentColor : (hover ? .tertiaryLabelColor : .quaternaryLabelColor)
            fill.setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
        if let image {
            let limit: CGFloat = (appIcon ? 43 : 22) + (raised ? 2 : 0)
            let scale = limit / max(1,max(image.size.width, image.size.height))
            let size = NSSize(width:image.size.width*scale, height:image.size.height*scale)
            let r = NSRect(x:center.x-size.width/2, y:center.y-size.height/2,width:size.width,height:size.height)
            if appIcon {
                image.draw(in:r,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
            } else {
                let tint: NSColor = active ? .white : .labelColor
                let icon = image.withSymbolConfiguration(.init(paletteColors:[tint])) ?? image
                icon.draw(in:r,from:.zero,operation:.sourceOver,fraction:isHighlighted ? 0.55 : 1,respectFlipped:true,hints:nil)
            }
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let label = NSRect(x:0,y:isFlipped ? 54 : 1,width:bounds.width,height:16)
        (title as NSString).draw(in:label,withAttributes:[.font:NSFont.systemFont(ofSize:11,weight:.medium),.foregroundColor:NSColor.labelColor,.paragraphStyle:style])
    }
}

public final class ToolsViewController: NSViewController {
    public var onToggleStateChanged: (() -> Void)?
    private let stack = NSStackView()
    private var buttons: [QuickToggleID:ToolTile] = [:]
    private var editingGrid = false
    private let privacy = "/System/Library/PreferencePanes/Security.prefPane"
    private let names = ["系统设置","磁盘工具","系统信息","隐私与安全性","活动监视器"]
    private var defaults: [String] {
        ["/System/Applications/System Settings.app","/System/Applications/Utilities/Disk Utility.app",
         "/System/Applications/Utilities/System Information.app",privacy,"/System/Applications/Utilities/Activity Monitor.app"]
    }
    private var apps: [String] {
        get { UserDefaults.standard.stringArray(forKey:"macstat.launcher") ?? defaults }
        set { UserDefaults.standard.set(newValue, forKey:"macstat.launcher") }
    }
    private let defaultOrder: [QuickToggleID] = [.displays,.lowPower,.clamshell,.darkMode,.lockScreen,
        .keepAwake,.screenSaver,.cleanScreen,.cleanKeyboard,.hideDesktop,
        .autoHideDock,.hideNotch,.autoHideMenuBar,.emptyTrash,.lockDock,.fastKeyRepeat]

    private var order:[QuickToggleID] {
        get {
            let saved = UserDefaults.standard.stringArray(forKey:"macstat.toolOrder") ?? []
            var seen = Set<QuickToggleID>()
            return (saved.compactMap(QuickToggleID.init(rawValue:)) + defaultOrder).filter { seen.insert($0).inserted }
        }
        set { UserDefaults.standard.set(newValue.map{ $0.rawValue },forKey:"macstat.toolOrder") }
    }
    func reorder(app:Bool,from:Int,to:Int) {
        guard editingGrid, from != to else { return }
        if app {
            var a = apps
            guard a.indices.contains(from), a.indices.contains(to) else { return }
            let value = a.remove(at:from)
            a.insert(value,at:to)
            apps = a
        } else {
            var a = order
            guard a.indices.contains(from), a.indices.contains(to) else { return }
            let value = a.remove(at:from)
            a.insert(value,at:to)
            order = a
        }
        rebuildGroups()
    }
    public override func loadView() {
        view = NativeUI.scrolling(stack, inset:14, gap:10)
        rebuildGroups()
    }
    public override func viewWillAppear() {
        super.viewWillAppear()
        refreshStates()
    }
    public override func viewWillDisappear() {
        super.viewWillDisappear()
        finishEditing()
    }
    func finishEditing() {
        if editingGrid { editingGrid = false; rebuildGroups() }
    }
    private func row(_ views:[NSView], grid:Bool = false) {
        let row = NSStackView(views:views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = grid ? 2 : 8
        if grid {
            row.distribution = .fillEqually
            for item in views { row.setVisibilityPriority(.mustHold,for:item) }
        }
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
    }
    private func grid(_ tiles:[ToolTile]) {
        for i in stride(from:0,to:tiles.count,by:5) {
            var cells:[NSView] = Array(tiles[i..<min(i+5,tiles.count)])
            while cells.count < 5 { cells.append(NSView()) }
            row(cells,grid:true)
        }
    }
    private func tile(_ title:String, _ icon:NSImage?, _ action:Selector) -> ToolTile {
        let b = ToolTile()
        b.title = title
        b.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        b.image = icon
        b.isBordered = false
        b.heightAnchor.constraint(equalToConstant:71).isActive = true
        b.setAccessibilityLabel(title)
        b.toolTip = title
        b.target = self
        b.action = action
        return b
    }
    private static func privacyIcon() -> NSImage {
        let icon = NSImage(size:NSSize(width:44,height:44))
        icon.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect:NSRect(x:4,y:4,width:36,height:36),xRadius:9,yRadius:9).fill()
        let shield = NSImage(systemSymbolName:"lock.shield.fill",accessibilityDescription:nil)?.withSymbolConfiguration(.init(paletteColors:[.white]))
        shield?.draw(in:NSRect(x:13,y:11,width:18,height:22))
        icon.unlockFocus()
        return icon
    }
    public func rebuildGroups() {
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        buttons.removeAll()
        let edit = NativeUI.makeSmallActionButton(title:editingGrid ? "完成":"编辑",target:self,action:#selector(editGrid))
        let add = NativeUI.makeSmallActionButton(title:"＋ 添加应用",target:self,action:#selector(addApp))
        row([NativeUI.makeSectionTitle(editingGrid ? "拖动排序 · 点按移除" : "快捷应用"),NSView(),add,edit])
        grid(apps.enumerated().map { index,path in
            let name = defaults.firstIndex(of:path).map{ names[$0] } ?? URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent
            let icon = path == privacy ? Self.privacyIcon() : NSWorkspace.shared.icon(forFile:path)
            let b = tile(editingGrid ? "− "+name : name,icon,#selector(appClick(_:)))
            b.appIcon = true
            if editingGrid { b.enableSorting { [weak self] in self?.reorder(app:true,from:$0,to:$1) } }
            b.tag = index
            b.toolTip = editingGrid ? "从快捷栏移除 "+name : name+" · 右键管理"
            let menu = NSMenu()
            for (label,action) in [("更换应用…",#selector(replaceApp(_:))),("移到首位",#selector(moveFirst(_:))),("从快捷栏移除",#selector(removeApp(_:)))] {
                let item = menu.addItem(withTitle:label,action:action,keyEquivalent:"")
                item.tag = index
                item.target = self
            }
            b.menu = menu
            return b
        })
        let header = NativeUI.makeSectionTitle(editingGrid ? "拖动排序 · 点按切换显示" : "快捷功能")
        if editingGrid {
            row([header,NSView(),NativeUI.makeSmallActionButton(title:"恢复默认布局",target:self,action:#selector(reset))])
        } else { row([header,NSView()]) }
        let hidden = ToggleManager.shared.hiddenToggles
        let tiles = order.filter{editingGrid || !hidden.contains($0)}.map { id in
            let symbol = NSImage(systemSymbolName:id.symbolName,accessibilityDescription:nil) ?? NSImage(systemSymbolName:"switch.2",accessibilityDescription:nil)
            let b = tile(id.title,symbol,#selector(toggle(_:)))
            b.identifier = .init(id.rawValue)
            if editingGrid {
                b.tag = order.firstIndex(of:id) ?? 0
                b.enableSorting { [weak self] in self?.reorder(app:false,from:$0,to:$1) }
            }
            let pinned = AppPreferences.shared.pinnedQuickToggles.contains(id)
            let tm = NSMenu()
            let pinItem = tm.addItem(withTitle: pinned ? "从状态页取消固定" : "固定到状态页", action: #selector(togglePin(_:)), keyEquivalent: "")
            pinItem.target = self
            pinItem.representedObject = id.rawValue
            b.menu = tm
            buttons[id] = b
            return b
        }
        grid(tiles)
        refreshStates()
    }
    public func refreshStates() {
        let manager = ToggleManager.shared
        let hidden = manager.hiddenToggles
        for (id,b) in buttons {
            let active = editingGrid ? !hidden.contains(id) : (!id.isAction && manager.displayState(id))
            if b.active != active { b.active = active }
            let title = editingGrid ? id.title : (id == .cleanKeyboard && b.active ? "解锁键盘" : id == .cleanScreen && b.active ? "退出清洁" : id.title)
            if b.title != title { b.title = title; b.setAccessibilityLabel(title) }
            if editingGrid || !id.isAction { b.setAccessibilityValue(b.active ? 1 : 0) }
        }
    }
    @objc private func editGrid() { editingGrid.toggle(); rebuildGroups() }
    @objc private func reset() { apps = defaults; order = defaultOrder; ToggleManager.shared.hiddenToggles = []; rebuildGroups() }
    @objc private func toggle(_ b:NSButton) {
        guard let raw = b.identifier?.rawValue, let id = QuickToggleID(rawValue:raw) else { return }
        let m = ToggleManager.shared
        if editingGrid {
            m.hiddenToggles.formSymmetricDifference([id])
            refreshStates()
            return
        }
        m.perform(id) { [weak self] in self?.refreshStates(); self?.onToggleStateChanged?() }
    }
    @objc private func togglePin(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let id = QuickToggleID(rawValue: raw) else { return }
        var list = AppPreferences.shared.pinnedQuickToggles
        if let idx = list.firstIndex(of: id) {
            list.remove(at: idx)
        } else {
            list.append(id)
        }
        AppPreferences.shared.pinnedQuickToggles = list
        rebuildGroups()
    }
    @objc private func appClick(_ b:NSButton) {
        guard apps.indices.contains(b.tag) else { return }
        if editingGrid { apps.remove(at:b.tag); rebuildGroups(); return }
        let path = apps[b.tag]
        let url = path == privacy ? URL(string:"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")! : URL(fileURLWithPath:path)
        if !NSWorkspace.shared.open(url) { choose(b.tag) }
    }
    @objc private func moveFirst(_ item:NSMenuItem) {
        var list = apps
        let path = list.remove(at:item.tag)
        list.insert(path,at:0)
        apps = list
        rebuildGroups()
    }
    @objc private func removeApp(_ item:NSMenuItem) { apps.remove(at:item.tag); rebuildGroups() }
    @objc private func addApp() { choose(nil) }
    @objc private func replaceApp(_ item:NSMenuItem) { choose(item.tag) }
    private(set) var hasOpenPicker = false
    private func choose(_ index:Int?) {
        hasOpenPicker = true
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = index == nil
        panel.directoryURL = URL(fileURLWithPath:"/Applications")
        panel.prompt = "选用"
        NSApp.activate()
        panel.begin { [weak self] result in
            self?.hasOpenPicker = false
            guard let self, result == .OK else { return }
            var list = self.apps
            for url in panel.urls where !list.contains(url.path) {
                if let index, list.indices.contains(index) { list[index] = url.path }
                else { list.append(url.path) }
            }
            self.apps = list
            self.rebuildGroups()
        }
    }
}
