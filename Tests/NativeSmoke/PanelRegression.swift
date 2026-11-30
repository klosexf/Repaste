import AppKit
import SwiftUI

// Read the current AppKit geometry even while the panel is resizing.
private final class TabMarkerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct TabMarker: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView { TabMarkerView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        PanelRegression.markers.setObject(nsView, forKey: title as NSString)
    }
}

// Compiled into the isolated smoke app only.
@MainActor
enum PanelRegression {
    static var measurements = 0
    static let markers = NSMapTable<NSString, NSView>.strongToWeakObjects()

    private static func require(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL: \(message)")
            exit(1)
        }
    }

    private static func waitFor(_ condition: () -> Bool, _ message: String) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        require(condition(), message)
    }

    private static func findList(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let document = scroll.documentView,
           document.bounds.height > scroll.contentSize.height + 100 { return scroll }
        for child in view.subviews {
            if let list = findList(in: child) { return list }
        }
        return nil
    }

    private static func click(_ title: String, in panel: NSWindow, toolbarY: CGFloat, anchor: UnitPoint) -> String {
        guard let marker = markers.object(forKey: title as NSString), marker.window === panel else {
            fatalError("Missing tab geometry for \(title)")
        }
        let rect = marker.convert(marker.bounds, to: nil)
        let inset = rect.insetBy(dx: 3, dy: 2)
        let location = NSPoint(x: inset.minX + inset.width * anchor.x, y: inset.maxY - inset.height * anchor.y)
        let diagnostic = "click=\(location) tab=\(rect) panel=\(panel.frame)"
        let screenY = panel.convertPoint(toScreen: NSPoint(x: rect.midX, y: rect.midY)).y
        require(abs(screenY - toolbarY) < 3, "Toolbar moved from \(toolbarY) to \(screenY) while targeting \(title): \(diagnostic)")
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        }
        // Use the same layout for the entire click, including its release. A queued
        // window-local event can outlive the frame its coordinates were calculated in.
        NSApp.sendEvent(event(.leftMouseDown))
        NSApp.sendEvent(event(.leftMouseUp))
        return diagnostic
    }

    private static func scrollList(in panel: NSWindow) async -> CGFloat {
        guard let root = panel.contentView, let list = findList(in: root) else { fatalError("No scrollable history") }
        let point = list.convert(NSPoint(x: list.bounds.midX, y: list.bounds.midY), to: nil)
        let start = list.documentVisibleRect.minY
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: -65, wheel2: 0, wheel3: 0)!
        for _ in 0..<12 {
            // A window-local mouse event supplies the AppKit window number and coordinates.
            // Dispatch through NSApplication without posting global input or moving the cursor.
            let local = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!.cgEvent!
            local.type = .scrollWheel
            for field: CGEventField in [.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
                                        .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventIsContinuous] {
                local.setIntegerValueField(field, value: wheel.getIntegerValueField(field))
            }
            NSApp.sendEvent(NSEvent(cgEvent: local)!)
            try? await Task.sleep(for: .milliseconds(20))
        }
        await waitFor({ abs(list.documentVisibleRect.minY - start) > 100 }, "Wheel events did not move the list")
        return abs(list.documentVisibleRect.minY - start)
    }

    static func run() async {
        let store = ClipboardStore.shared
        let group = store.createGroup(name: "测试模板")
        for index in 0..<200 {
            let isLink = index.isMultiple(of: 5)
            let body = isLink ? "https://example.com/\(index)" : "测试正文 \(index)"
            store.insert(clip: Clip(kind: isLink ? .link : .text, preview: body, payloadText: body))
        }
        _ = try! store.addTemplate(text: "正文", title: "标题", groupId: group.id)
        let settings = SettingsStore.shared
        settings.rememberAppFilter = false
        settings.defaultTab = "link"
        let controller = PanelController.shared
        let mode: PanelMode = CommandLine.arguments.contains("--notch") ? .notch : .centered
        controller.show(mode: mode)
        let model = controller.viewModel
        require(model.selectedTab == .link, "First open did not use the configured tab")
        try? await Task.sleep(for: .milliseconds(650))
        guard let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) else {
            fatalError("Production panel did not open")
        }
        let tabs: [(String, PanelTab)] = [("文本", .text), ("图片", .image), ("测试模板", .group(group.id)),
                                          ("链接", .link), ("全部", .all), ("全部", .all)]
        let initial = measurements
        guard let first = markers.object(forKey: "全部") else { fatalError("Tab bar did not appear") }
        let toolbarY = panel.convertToScreen(first.convert(first.bounds, to: nil)).midY
        let clickAnchors: [UnitPoint] = [.center, .leading, .trailing, .top, .bottom, .center]
        for (index, anchor) in clickAnchors.enumerated() {
            let block = index + 1
            let start = measurements
            for _ in 0..<3 {
                for (title, tab) in tabs {
                    let diagnostic = click(title, in: panel, toolbarY: toolbarY, anchor: anchor)
                    try? await Task.sleep(for: .milliseconds(32))
                    await waitFor({ model.selectedTab == tab }, "Missed \(title) in \(mode), block \(block): \(diagnostic), selected=\(model.selectedTab), visible=\(panel.isVisible), expanded=\(controller.isPanelExpanded)")
                    require(measurements - start <= 36, "More than 36 measurements in block \(block) of 18 clicks (\(measurements - start))")
                }
            }
        }
        try? await Task.sleep(for: .milliseconds(450))
        let beforeScroll = measurements
        let distance = await scrollList(in: panel)
        try? await Task.sleep(for: .milliseconds(200))
        require(measurements == beforeScroll, "Scrolling triggered \(measurements - beforeScroll) window measurements")
        print("PASS \(mode): 108 center and edge tab clicks, \(beforeScroll - initial) measurements, scrolled \(distance) points")
        if CommandLine.arguments.contains("--check-restoration") {
            await checkRestoration(controller, group: group, otherMode: mode == .notch ? .centered : .notch)
        }
        exit(0)
    }

    private static func checkRestoration(_ controller: PanelController, group: TemplateGroup, otherMode: PanelMode) async {
        let model = controller.viewModel
        func reopen() async {
            controller.hide()
            await waitFor({ !controller.isPanelVisible }, "Panel did not finish closing")
            controller.show(mode: otherMode)
        }
        // The restored group can be outside the tab strip's initial viewport.
        for index in 0..<8 { _ = ClipboardStore.shared.createGroup(name: "组" + String(index)) }
        let lastGroup = ClipboardStore.shared.createGroup(name: "末尾模板")
        model.reload()
        for tab in [PanelTab.image, .group(group.id), .group(lastGroup.id)] {
            model.selectedTab = tab
            await reopen()
            require(model.selectedTab == tab, "Reopen lost selected tab \(tab)")
        }
        await waitFor({
            guard let marker = markers.object(forKey: lastGroup.name as NSString),
                  marker.window?.isVisible == true, !marker.bounds.isEmpty else { return false }
            return marker.visibleRect.width >= marker.bounds.width - 1
        }, "Selected group stayed offscreen after reopening")
        controller.hide()
        await waitFor({ !controller.isPanelVisible }, "Panel did not finish closing before group deletion")
        ClipboardStore.shared.deleteGroup(lastGroup)
        controller.show(mode: otherMode)
        require(model.selectedTab == .link, "Deleted group did not fall back to default")
        SettingsStore.shared.defaultTab = "text"
        await reopen()
        require(model.selectedTab == .text, "Changed default did not take effect")
        print("PASS: built-in and template tabs survive reopening; deleted group and changed default handled")
    }
}
