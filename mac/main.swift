// Pebblet for Mac — a small menu-bar shell around https://lapis-lab.github.io/pebblet/
// Click the pebble in the menu bar (or press ⌥⇧P) and the planner card slides in (top right by default; drag its top bar to move it).
// Optionally it also slides out when the mouse rests on the left or right screen edge.
// © 2026 Lapis · PolyForm Noncommercial 1.0.0

import Cocoa
import WebKit
import Carbon.HIToolbox
import ServiceManagement

let APP_URL = URL(string: "https://lapis-lab.github.io/pebblet/")!

/// A borderless floating panel that can still take keyboard input.
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// A thin invisible strip on the card's edge that resizes the card when dragged.
final class ResizeHandle: NSView {
    enum Edge { case left, bottom, corner }
    let edge: Edge
    weak var owner: AppDelegate?
    var startFrame = NSRect.zero
    var startMouse = NSPoint.zero

    init(edge: Edge, owner: AppDelegate) {
        self.edge = edge
        self.owner = owner
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: edge == .bottom ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        startFrame = window?.frame ?? .zero
        startMouse = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = window else { return }
        let p = NSEvent.mouseLocation
        let dx = p.x - startMouse.x
        let dy = p.y - startMouse.y
        var f = startFrame
        if edge != .bottom {
            let w = max(360, startFrame.width - dx)
            f.origin.x = startFrame.maxX - w
            f.size.width = w
        }
        if edge != .left {
            let h = max(420, startFrame.height - dy)
            f.origin.y = startFrame.maxY - h
            f.size.height = h
        }
        win.setFrame(f, display: true)
    }

    override func mouseUp(with event: NSEvent) {
        owner?.saveSize()
    }
}

/// The slim bar at the top of the card: hold it to move the card around.
/// The pin at its right end keeps the card open when you click somewhere else.
final class DragBar: NSView {
    weak var owner: AppDelegate?

    var pinRect: NSRect { NSRect(x: bounds.maxX - 30, y: bounds.midY - 8, width: 16, height: 16) }

    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { r in
            image.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }

    init(owner: AppDelegate) {
        self.owner = owner
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.973, green: 0.969, blue: 0.953, alpha: 1).setFill()
        bounds.fill()
        let pill = NSRect(x: bounds.midX - 18, y: bounds.midY - 2, width: 36, height: 4)
        NSColor(calibratedRed: 0.84, green: 0.82, blue: 0.78, alpha: 1).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 2, yRadius: 2).fill()
        let pinned = owner?.pinned ?? false
        if let pin = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: pinned ? "已钉住" : "钉住") {
            let color = pinned ? NSColor(calibratedRed: 0.30, green: 0.38, blue: 0.45, alpha: 1)
                               : NSColor(calibratedRed: 0.70, green: 0.68, blue: 0.64, alpha: 1)
            let size = pin.size, scale = min(14 / size.width, 14 / size.height)
            let w = size.width * scale, h = size.height * scale
            let r = pinRect
            DragBar.tinted(pin, color).draw(in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: NSCursor.openHand)
        addCursorRect(pinRect.insetBy(dx: -4, dy: -3), cursor: NSCursor.pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if pinRect.insetBy(dx: -4, dy: -3).contains(p) {
            owner?.togglePin()
            return
        }
        owner?.userDragging = true
        window?.performDrag(with: event)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    var userDragging = false
    var statusItem: NSStatusItem!
    var panel: Panel!
    var webView: WKWebView!
    var hotKeyRef: EventHotKeyRef?
    var shown = false
    /// 0 = opened normally; 1 / 2 = slid out from the left / right screen edge.
    var edgeShown = 0
    var edgeScreen: NSScreen?
    var edgeTimer: Timer?
    var dwellStart: Date?
    var needLeave = false

    // MARK: settings
    var autoHide: Bool {
        get { UserDefaults.standard.object(forKey: "autoHide") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoHide"); dragBar?.needsDisplay = true }
    }
    /// Pinned = the card stays open when you click somewhere else.
    var pinned: Bool { !autoHide }
    weak var dragBar: DragBar?

    @objc func togglePin() { autoHide = !autoHide }
    /// Card size the person dragged to; 0 means the default (560 wide, half the screen tall).
    var savedWidth: CGFloat { CGFloat(UserDefaults.standard.double(forKey: "cardWidth")) }
    var savedHeight: CGFloat { CGFloat(UserDefaults.standard.double(forKey: "cardHeight")) }

    func saveSize() {
        UserDefaults.standard.set(Double(panel.frame.width), forKey: "cardWidth")
        UserDefaults.standard.set(Double(panel.frame.height), forKey: "cardHeight")
        if UserDefaults.standard.bool(forKey: "moved") { savePlace() }
    }

    func savePlace() {
        UserDefaults.standard.set(true, forKey: "moved")
        UserDefaults.standard.set(Double(panel.frame.minX), forKey: "cardX")
        UserDefaults.standard.set(Double(panel.frame.maxY), forKey: "cardTop")
    }

    // Remember where the person dropped the card.
    func windowDidMove(_ notification: Notification) {
        if userDragging && shown { savePlace() }
    }

    // MARK: launch
    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupPanel()
        setupStatusItem()
        registerHotKey()
        startEdgeWatch()
        showPanel()
    }

    func applicationDidResignActive(_ notification: Notification) {
        if shown && autoHide { hidePanel() }
    }

    // MARK: menu bar item
    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = pebbleIcon()
            button.target = self
            button.action = #selector(statusClicked(_:))
            _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Pebblet · 小粒（⌥⇧P）"
        }
    }

    func pebbleIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let path = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 4, width: 15, height: 10.5))
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc func statusClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) ?? false)
        if wantsMenu { showMenu() } else { toggle() }
    }

    func showMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: shown ? "收起" : "打开", action: #selector(toggle), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let reloadItem = NSMenuItem(title: "刷新页面", action: #selector(reload), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(reloadItem)
        menu.addItem(.separator())

        let auto = NSMenuItem(title: "钉住卡片（点别处不收起）", action: #selector(togglePin), keyEquivalent: "")
        auto.target = self
        auto.state = pinned ? .on : .off
        menu.addItem(auto)

        let edgeItem = NSMenuItem(title: "鼠标停在屏幕边时划出", action: nil, keyEquivalent: "")
        let edgeMenu = NSMenu()
        for (tag, title) in [(0, "关闭"), (1, "左边"), (2, "右边")] {
            let item = NSMenuItem(title: title, action: #selector(pickEdge(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = edgeSide == tag ? .on : .off
            edgeMenu.addItem(item)
        }
        edgeItem.submenu = edgeMenu
        menu.addItem(edgeItem)

        let reset = NSMenuItem(title: "恢复默认大小和位置", action: #selector(resetSize), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        if #available(macOS 13.0, *) {
            let login = NSMenuItem(title: "开机时自动打开", action: #selector(toggleLogin), keyEquivalent: "")
            login.target = self
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(login)
        }

        menu.addItem(.separator())
        let hint = NSMenuItem(title: "快捷键：⌥⇧P", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(NSMenuItem(title: "退出 Pebblet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }


    @objc func resetSize() {
        userDragging = false
        for key in ["cardWidth", "cardHeight", "moved", "cardX", "cardTop"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if shown { panel.setFrame(frame(shown: true), display: true) }
    }

    @objc func toggleLogin() {
        if #available(macOS 13.0, *) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                NSSound.beep()
            }
        }
    }

    // MARK: app menu (makes ⌘C ⌘V ⌘X ⌘A ⌘Z work inside the page)
    // MARK: slide out when the mouse rests on a screen edge
    /// 0 = off, 1 = left edge, 2 = right edge.
    var edgeSide: Int {
        get { UserDefaults.standard.integer(forKey: "edgeSide") }
        set { UserDefaults.standard.set(newValue, forKey: "edgeSide") }
    }

    @objc func pickEdge(_ sender: NSMenuItem) { edgeSide = sender.tag }

    func startEdgeWatch() {
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.edgeTick() }
        RunLoop.main.add(t, forMode: .common)
        edgeTimer = t
    }

    /// Which screen edge (1 left / 2 right) the mouse is pressed against, if any.
    func edgeUnderMouse(_ side: Int) -> NSScreen? {
        let m = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) else { return nil }
        let f = screen.frame, v = screen.visibleFrame
        let atEdge = side == 1 ? m.x <= f.minX + 1 : m.x >= f.maxX - 2
        guard atEdge, m.y >= v.minY, m.y <= v.maxY else { return nil }
        // The border between two screens is not an edge: the mouse just passes through it.
        let beyond = NSPoint(x: side == 1 ? f.minX - 3 : f.maxX + 3, y: m.y)
        if NSScreen.screens.contains(where: { NSMouseInRect(beyond, $0.frame, false) }) { return nil }
        return screen
    }

    func edgeTick() {
        let side = edgeSide
        guard side != 0, !shown, NSEvent.pressedMouseButtons == 0 else { dwellStart = nil; return }
        guard let screen = edgeUnderMouse(side) else { dwellStart = nil; needLeave = false; return }
        if needLeave { return }
        if let start = dwellStart {
            if Date().timeIntervalSince(start) >= 0.3 {
                dwellStart = nil
                edgeShown = side
                edgeScreen = screen
                reveal()
            }
        } else {
            dwellStart = Date()
        }
    }

    func setupMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        let reloadItem = NSMenuItem(title: "刷新页面", action: #selector(reload), keyEquivalent: "r")
        reloadItem.target = self
        appMenu.addItem(reloadItem)
        appMenu.addItem(NSMenuItem(title: "退出 Pebblet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        edit.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.addItem(NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit

        NSApp.mainMenu = main
    }

    // MARK: the side panel
    func setupPanel() {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
                      styleMask: [.borderless],
                      backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor(calibratedRed: 0.973, green: 0.969, blue: 0.953, alpha: 1).cgColor
        let bar = DragBar(owner: self)
        dragBar = bar
        container.addSubview(bar)
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.heightAnchor.constraint(equalToConstant: 22),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        // Drag handles: the card sits top-right, so it grows from its left and bottom edges.
        let left = ResizeHandle(edge: .left, owner: self)
        let bottom = ResizeHandle(edge: .bottom, owner: self)
        let corner = ResizeHandle(edge: .corner, owner: self)
        for h in [left, bottom, corner] { container.addSubview(h) }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            left.topAnchor.constraint(equalTo: container.topAnchor),
            left.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            left.widthAnchor.constraint(equalToConstant: 8),
            bottom.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 8),
            corner.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            corner.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            corner.widthAnchor.constraint(equalToConstant: 16),
            corner.heightAnchor.constraint(equalToConstant: 16),
        ])
        panel.contentView = container
        webView.load(URLRequest(url: APP_URL))
    }

    /// Where the panel sits: on the right edge of the screen the mouse is on.
    func frame(shown: Bool) -> NSRect {
        let d = UserDefaults.standard
        if edgeShown != 0, let screen = edgeScreen ?? NSScreen.main {
            // Slid out from a screen edge: hug that edge, keep the size the person chose.
            let area = screen.visibleFrame
            let margin: CGFloat = 8
            let w = min(max(savedWidth > 0 ? savedWidth : 560, 360), area.width - margin * 2)
            let h = min(max(savedHeight > 0 ? savedHeight : area.height / 2, 420), area.height - margin * 2)
            var top = area.maxY - margin
            if d.bool(forKey: "moved") { top = min(max(CGFloat(d.double(forKey: "cardTop")), area.minY + h), area.maxY) }
            let x: CGFloat
            if edgeShown == 1 { x = shown ? area.minX : area.minX - w }
            else { x = shown ? area.maxX - w : area.maxX }
            return NSRect(x: x, y: top - h, width: w, height: h)
        }
        if d.bool(forKey: "moved") {
            // Put the card back where the person left it, if that spot is still on a screen.
            let x = CGFloat(d.double(forKey: "cardX")), top = CGFloat(d.double(forKey: "cardTop"))
            let spot = NSPoint(x: x + 40, y: top - 20)
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(spot, $0.visibleFrame, false) }) {
                let area = screen.visibleFrame
                let w = min(max(savedWidth > 0 ? savedWidth : 560, 360), area.width)
                let h = min(max(savedHeight > 0 ? savedHeight : area.height / 2, 420), area.height)
                return NSRect(x: x + (shown ? 0 : 24), y: top - h, width: w, height: h)
            }
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        let margin: CGFloat = 8
        let w = min(max(savedWidth > 0 ? savedWidth : 560, 360), area.width - margin * 2)
        let h = min(max(savedHeight > 0 ? savedHeight : area.height / 2, 420), area.height - margin * 2)
        let x = shown ? area.maxX - w - margin : area.maxX + 4
        return NSRect(x: x, y: area.maxY - h - margin, width: w, height: h)
    }

    @objc func showPanel() {
        edgeShown = 0
        reveal()
    }

    func reveal() {
        userDragging = false
        shown = true
        panel.setFrame(frame(shown: false), display: false)
        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            self.panel.animator().setFrame(self.frame(shown: true), display: true)
            self.panel.animator().alphaValue = 1
        }
    }

    @objc func hidePanel() {
        userDragging = false
        shown = false
        if edgeShown != 0 { needLeave = true }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            self.panel.animator().setFrame(self.frame(shown: false), display: true)
            self.panel.animator().alphaValue = 0
        }, completionHandler: {
            if !self.shown {
                self.panel.orderOut(nil)
                self.edgeShown = 0
            }
        })
    }

    @objc func toggle() {
        if shown { hidePanel() } else { showPanel() }
    }

    @objc func reload() {
        webView.load(URLRequest(url: APP_URL, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    // MARK: global shortcut ⌥⇧P
    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        _ = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData = userData else { return noErr }
            let me = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { me.toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x5042_4C54), id: 1) // "PBLT"
        _ = RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(optionKey | shiftKey), id,
                                GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: web view behaviour
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        // Links to other sites open in the normal browser.
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           url.host != APP_URL.host {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let html = """
        <body style="font-family:-apple-system;background:#f8f7f3;color:#666;display:grid;place-items:center;height:90vh;margin:0">
        <div style="text-align:center;line-height:1.8">连不上网络<br><small>联网后，右键点菜单栏的小石子 → 刷新页面</small></div></body>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    // Choosing a backup file to import.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = parameters.allowsMultipleSelection
        open.canChooseDirectories = false
        open.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        open.begin { result in completionHandler(result == .OK ? open.urls : nil) }
    }

    // Exported backups go to the Downloads folder.
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var url = folder.appendingPathComponent(suggestedFilename)
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(n)-\(suggestedFilename)")
            n += 1
        }
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        NSSound(named: "Glass")?.play()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
