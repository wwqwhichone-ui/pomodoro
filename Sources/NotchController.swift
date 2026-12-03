// MacBook 摄像头刘海灵动岛控制器：
// - 自动识别内建屏幕物理刘海（safeAreaInsets.top + auxiliaryTopLeft/RightArea），无刘海屏自动回退为顶部居中胶囊
// - 常态下贴合摄像头左右双翼显示阶段进度环与实时倒计时（0 像素工作区占用，不被菜单栏挤压隐藏）
// - 鼠标移入摄像头区域丝滑展开完整控制舱（开始/暂停/重置/跳过、阶段切换、内外打断与撤销、当前任务完成/切换/快速新建）
// - 岛外透明区域动态开启 ignoresMouseEvents，100% 穿透点击不遮挡菜单栏与应用标签页
import AppKit
import Combine
import CoreGraphics
import SwiftUI

// MARK: - 屏幕与刘海几何探测

struct NotchMetrics: Equatable {
    let screenFrame: NSRect
    let hasPhysicalNotch: Bool
    /// 物理摄像头刘海遮挡区宽度（无刘海屏为 0）
    let notchWidth: CGFloat
    /// 物理刘海高度（无刘海屏取菜单栏高度）
    let notchHeight: CGFloat
    /// 刘海中心点屏幕 X 坐标
    let centerX: CGFloat

    static func resolve(preferredScreen: NSScreen?) -> NotchMetrics? {
        let notchedScreen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = notchedScreen ?? preferredScreen ?? NSScreen.main ?? NSScreen.screens.first else {
            return nil
        }
        let frame = screen.frame
        let safeTop = screen.safeAreaInsets.top
        if safeTop > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX {
            let rawW = right.minX - left.maxX
            let cx = (left.maxX + right.minX) / 2
            return NotchMetrics(
                screenFrame: frame,
                hasPhysicalNotch: true,
                notchWidth: max(150, rawW),
                notchHeight: max(28, safeTop),
                centerX: cx
            )
        } else if safeTop > 0 {
            return NotchMetrics(
                screenFrame: frame,
                hasPhysicalNotch: true,
                notchWidth: 184,
                notchHeight: max(28, safeTop),
                centerX: frame.midX
            )
        } else {
            let menuBarH = max(26, min(36, frame.maxY - screen.visibleFrame.maxY))
            return NotchMetrics(
                screenFrame: frame,
                hasPhysicalNotch: false,
                notchWidth: 0,
                notchHeight: max(28, menuBarH),
                centerX: frame.midX
            )
        }
    }
}

// MARK: - 灵动岛轮廓（顶部向外反弯贴合屏幕黑边，底部平滑圆角）

struct NotchShape: Shape {
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(max(0, topEarRadius), rect.height * 0.42, rect.width * 0.15)
        let bodyW = max(1, rect.width - ear * 2)
        let br = min(max(2, bottomCornerRadius), rect.height * 0.5, bodyW * 0.5)

        let xL = rect.minX + ear
        let xR = rect.maxX - ear
        let yT = rect.minY
        let yB = rect.maxY

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: yT))
        if ear > 0.1 {
            p.addQuadCurve(to: CGPoint(x: xL, y: yT + ear), control: CGPoint(x: xL, y: yT))
        }
        p.addLine(to: CGPoint(x: xL, y: yB - br))
        p.addQuadCurve(to: CGPoint(x: xL + br, y: yB), control: CGPoint(x: xL, y: yB))
        p.addLine(to: CGPoint(x: xR - br, y: yB))
        p.addQuadCurve(to: CGPoint(x: xR, y: yB - br), control: CGPoint(x: xR, y: yB))
        p.addLine(to: CGPoint(x: xR, y: yT + ear))
        if ear > 0.1 {
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: yT), control: CGPoint(x: xR, y: yT))
        }
        p.closeSubpath()
        return p
    }
}

// MARK: - 突破菜单栏高度限制的无激活悬浮面板

private final class NotchPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // 允许窗口贴齐物理屏幕最顶端（进入 safeArea / 菜单栏区域）
        frameRect
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - 状态模型与控制器

struct NotchToast: Equatable {
    var title: String
    var subtitle: String
    var phase: Phase
    var showStartAction: Bool = false
}

final class NotchViewModel: ObservableObject {
    @Published var metrics: NotchMetrics
    @Published var anchorX: CGFloat
    @Published var wrapsPhysicalCamera: Bool
    @Published var externalNotchOwner: String? = nil
    @Published var isExpanded = false
    @Published var isPickingTask = false
    @Published var isEditingText = false
    @Published var toast: NotchToast? = nil
    @Published var cardSize: CGSize = CGSize(width: 320, height: 32)

    init(metrics: NotchMetrics, anchorX: CGFloat, wrapsPhysicalCamera: Bool, externalNotchOwner: String?) {
        self.metrics = metrics
        self.anchorX = anchorX
        self.wrapsPhysicalCamera = wrapsPhysicalCamera
        self.externalNotchOwner = externalNotchOwner
    }
}

private struct NotchCardSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 {
            value = next
        }
    }
}

final class NotchController: NSObject, ObservableObject {
    static let shared = NotchController()

    private static let canvasSize = NSSize(width: 480, height: 430)
    private static let ignoredOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "控制中心",
        "SystemUIServer", "Notification Center", "通知中心",
        "Spotlight", "loginwindow", "Wallpaper", "ScreenSaverEngine",
    ]
    private static let knownNotchApps: [String] = [
        "token monitor", "notchnook", "boringnotch", "alcove",
        "dynamiclake", "mediamate", "topnotch",
    ]

    @Published private(set) var detectedConflictApp: String? = nil
    @Published private(set) var hasCustomOffset: Bool = false

    private weak var model: TimerModel?
    private weak var wm: WindowManager?
    private var panel: NotchPanel?
    private var vm: NotchViewModel?

    private var cancellables: Set<AnyCancellable> = []
    private var screenObservers: [NSObjectProtocol] = []
    private var globalMoveMonitor: Any?
    private var globalClickMonitor: Any?
    private var globalUpMonitor: Any?
    private var localMoveMonitor: Any?
    private var localClickMonitor: Any?
    private var localUpMonitor: Any?
    private var watchdogTimer: Timer?
    private var conflictPollTimer: Timer?

    private var dragArmed = false
    private var isDraggingIsland = false
    private var dragStartMouseX: CGFloat = 0
    private var dragStartAnchorX: CGFloat = 0

    private var expandWorkItem: DispatchWorkItem?
    private var collapseWorkItem: DispatchWorkItem?
    private var toastWorkItem: DispatchWorkItem?

    private var lastFinishToken: Int?
    private var lastSessionInternal = 0
    private var lastSessionExternal = 0
    private let d = UserDefaults.standard

    var isEnabled: Bool { panel != nil }

    func start(model: TimerModel, wm: WindowManager) {
        self.model = model
        self.wm = wm
        self.lastFinishToken = model.finishToken
        self.lastSessionInternal = model.sessionInternal
        self.lastSessionExternal = model.sessionExternal

        cancellables.removeAll()
        model.$finishToken
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] token in
                guard let self, let model = self.model else { return }
                guard token != self.lastFinishToken else { return }
                self.lastFinishToken = token
                self.handlePhaseFinished(model: model)
            }
            .store(in: &cancellables)

        model.$sessionInternal
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] count in
                guard let self else { return }
                let prev = self.lastSessionInternal
                self.lastSessionInternal = count
                if count > prev {
                    self.presentInterruptionToast(isInternal: true, count: count)
                }
            }
            .store(in: &cancellables)

        model.$sessionExternal
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] count in
                guard let self else { return }
                let prev = self.lastSessionExternal
                self.lastSessionExternal = count
                if count > prev {
                    self.presentInterruptionToast(isInternal: false, count: count)
                }
            }
            .store(in: &cancellables)

        setEnabled(UserDefaults.standard.bool(forKey: Key.notch))
    }

    func setEnabled(_ on: Bool) {
        if on {
            guard panel == nil else {
                refreshConflictAndPosition()
                return
            }
            guard let model, let wm,
                  let metrics = NotchMetrics.resolve(preferredScreen: wm.macScreen) else { return }
            hasCustomOffset = d.object(forKey: Key.notchCustomOffset) != nil
            let conflict = Self.detectExternalNotchOwner(for: metrics)
            detectedConflictApp = conflict
            let placement = computePlacement(for: metrics, conflictOwner: conflict)
            let viewModel = NotchViewModel(
                metrics: metrics,
                anchorX: placement.anchorX,
                wrapsPhysicalCamera: placement.wrapsCamera,
                externalNotchOwner: conflict
            )
            self.vm = viewModel

            let p = NotchPanel(
                contentRect: Self.panelFrame(for: metrics, anchorX: placement.anchorX),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.appearance = NSAppearance(named: .darkAqua)
            p.isMovable = false
            p.isReleasedWhenClosed = false
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
            p.collectionBehavior = [
                .canJoinAllSpaces,
                .stationary,
                .ignoresCycle,
                .fullScreenAuxiliary,
            ]
            p.ignoresMouseEvents = true

            let rootView = NotchIslandContainer(
                model: model,
                wm: wm,
                vm: viewModel,
                onExpandImmediate: { [weak self] in self?.expandImmediate() },
                onCollapseImmediate: { [weak self] in self?.collapseImmediate() },
                onFocusQuickInput: { [weak p] in p?.makeKey() },
                onCyclePosition: { [weak self] in self?.cyclePosition() }
            )
            .environment(\.colorScheme, .dark)
            let host = FirstMouseHostingView(rootView: rootView)
            host.frame = NSRect(origin: .zero, size: Self.canvasSize)
            p.contentView = host
            p.orderFrontRegardless()
            self.panel = p

            installMonitors()
            evaluatePointer()
        } else {
            tearDown()
        }
    }

    /// 设置页切换位置模式（auto / right / left / center）
    func applyPlacementSetting(_ mode: String) {
        d.removeObject(forKey: Key.notchCustomOffset)
        hasCustomOffset = false
        if mode == "left" || mode == "right" {
            d.set(mode, forKey: Key.notchCompanionSide)
        }
        d.set(mode, forKey: Key.notchPlacement)
        refreshConflictAndPosition(animated: true)
    }

    /// 清除手动拖拽偏移，回到预设对齐点
    func resetCustomOffset() {
        d.removeObject(forKey: Key.notchCustomOffset)
        hasCustomOffset = false
        refreshConflictAndPosition(animated: true)
    }

    /// 灵动岛内一键换侧：有冲突时在刘海右/左侧间切换；无冲突时在居中/右侧/左侧间循环
    func cyclePosition() {
        guard let vm else { return }
        d.removeObject(forKey: Key.notchCustomOffset)
        hasCustomOffset = false
        let m = vm.metrics
        if vm.externalNotchOwner != nil {
            let nextSide = (vm.anchorX >= m.centerX) ? "left" : "right"
            d.set(nextSide, forKey: Key.notchCompanionSide)
            if d.string(forKey: Key.notchPlacement) == "center" {
                d.set("auto", forKey: Key.notchPlacement)
            }
        } else {
            let cur = d.string(forKey: Key.notchPlacement) ?? "auto"
            let next: String
            switch cur {
            case "auto", "center": next = "right"
            case "right": next = "left"
            default: next = "auto"
            }
            if next == "left" || next == "right" {
                d.set(next, forKey: Key.notchCompanionSide)
            }
            d.set(next, forKey: Key.notchPlacement)
        }
        refreshConflictAndPosition(animated: true)
    }

    /// 收起主窗口时在摄像头处轻弹提示，让用户立刻看到灵动岛位置
    func announceDocked() {
        guard let model else { return }
        if !isEnabled {
            UserDefaults.standard.set(true, forKey: Key.notch)
            setEnabled(true)
        }
        presentToast(
            NotchToast(
                title: "已收起到刘海灵动岛",
                subtitle: "鼠标移至摄像头处即可展开快捷控制",
                phase: model.phase,
                showStartAction: !model.isRunning
            ),
            duration: 2.4
        )
    }

    private func handlePhaseFinished(model: TimerModel) {
        guard isEnabled, vm?.isExpanded == false else { return }
        let autoStart = UserDefaults.standard.bool(forKey: Key.autoStart)
        if model.phase != .focus {
            presentToast(
                NotchToast(
                    title: "第 \(model.stats.completed) 个番茄完成",
                    subtitle: "\(model.phase.title) · \(model.breakTip)",
                    phase: .focus,
                    showStartAction: !autoStart && !model.isRunning
                ),
                duration: 4.5
            )
        } else {
            presentToast(
                NotchToast(
                    title: "休息结束 · 准备专注",
                    subtitle: model.currentTask?.title ?? "新的一段专注已就绪",
                    phase: .shortBreak,
                    showStartAction: !autoStart && !model.isRunning
                ),
                duration: 4.2
            )
        }
    }

    private func presentInterruptionToast(isInternal: Bool, count: Int) {
        guard isEnabled, vm?.isExpanded == false else { return }
        presentToast(
            NotchToast(
                title: isInternal ? "内部打断 · 本番 \(count) 次" : "外部打断 · 本番 \(count) 次",
                subtitle: isInternal ? "记下念头，继续专注" : "先记一笔，稍后集中回复",
                phase: .focus,
                showStartAction: false
            ),
            duration: 1.9
        )
    }

    func presentToast(_ item: NotchToast, duration: TimeInterval) {
        guard let vm, !vm.isExpanded else { return }
        toastWorkItem?.cancel()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.8)) {
            vm.toast = item
        }
        ensureWatchdogRunning()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let vm = self.vm else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                vm.toast = nil
            }
            self.evaluatePointer()
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: 第三方刘海应用冲突检测、伴生副岛定位与鼠标追踪

    private static func defaultSideOffset(for m: NotchMetrics) -> CGFloat {
        m.hasPhysicalNotch ? round(m.notchWidth / 2 + 162) : 170
    }

    private static func clampAnchorX(_ x: CGFloat, in m: NotchMetrics) -> CGFloat {
        let margin = min(185, m.screenFrame.width * 0.25)
        return min(max(x, m.screenFrame.minX + margin), m.screenFrame.maxX - margin)
    }

    static func detectExternalNotchOwner(for m: NotchMetrics) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let myPID = Int(ProcessInfo.processInfo.processIdentifier)
        let menuLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
        let primaryH = NSScreen.screens.first?.frame.height ?? m.screenFrame.height
        let cgScreenTopY = primaryH - m.screenFrame.maxY

        for w in list {
            if let pid = w[kCGWindowOwnerPID as String] as? Int, pid == myPID { continue }
            guard let layer = w[kCGWindowLayer as String] as? Int, layer >= menuLayer else { continue }
            let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
            if ignoredOwners.contains(owner) { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let bx = (b["X"] as? NSNumber)?.doubleValue,
                  let by = (b["Y"] as? NSNumber)?.doubleValue,
                  let bw = (b["Width"] as? NSNumber)?.doubleValue,
                  let bh = (b["Height"] as? NSNumber)?.doubleValue else { continue }
            guard bw >= 80, bh >= 18 else { continue }
            guard abs(by - Double(cgScreenTopY)) <= 20 else { continue }
            let minX = CGFloat(bx)
            let maxX = CGFloat(bx + bw)
            guard minX < m.centerX - 30 && maxX > m.centerX + 30 else { continue }
            let lowerOwner = owner.lowercased()
            let isKnown = knownNotchApps.contains { lowerOwner.contains($0) }
            if isKnown || CGFloat(bw) < m.screenFrame.width - 40 {
                return owner.isEmpty ? "其他刘海应用" : owner
            }
        }
        return nil
    }

    private func computePlacement(for m: NotchMetrics, conflictOwner: String?) -> (anchorX: CGFloat, wrapsCamera: Bool) {
        if d.object(forKey: Key.notchCustomOffset) != nil {
            let offset = CGFloat(d.double(forKey: Key.notchCustomOffset))
            let x = Self.clampAnchorX(m.centerX + offset, in: m)
            let wraps = m.hasPhysicalNotch && abs(x - m.centerX) < 75 && conflictOwner == nil
            return (x, wraps)
        }

        let mode = d.string(forKey: Key.notchPlacement) ?? "auto"
        let sideOffset = Self.defaultSideOffset(for: m)
        switch mode {
        case "right":
            return (Self.clampAnchorX(m.centerX + sideOffset, in: m), false)
        case "left":
            return (Self.clampAnchorX(m.centerX - sideOffset, in: m), false)
        case "center":
            return (m.centerX, m.hasPhysicalNotch)
        default:
            if conflictOwner != nil {
                let isLeft = (d.string(forKey: Key.notchCompanionSide) == "left")
                let x = Self.clampAnchorX(m.centerX + (isLeft ? -sideOffset : sideOffset), in: m)
                return (x, false)
            }
            return (m.centerX, m.hasPhysicalNotch)
        }
    }

    private static func panelFrame(for m: NotchMetrics, anchorX: CGFloat) -> NSRect {
        NSRect(
            x: round(anchorX - canvasSize.width / 2),
            y: m.screenFrame.maxY - canvasSize.height,
            width: canvasSize.width,
            height: canvasSize.height
        )
    }

    func refreshConflictAndPosition(animated: Bool = false) {
        guard let panel, let vm,
              let nextMetrics = NotchMetrics.resolve(preferredScreen: wm?.macScreen) else { return }
        let conflict = Self.detectExternalNotchOwner(for: nextMetrics)
        if detectedConflictApp != conflict {
            detectedConflictApp = conflict
        }
        if vm.externalNotchOwner != conflict {
            vm.externalNotchOwner = conflict
        }
        if vm.metrics != nextMetrics {
            vm.metrics = nextMetrics
        }
        let p = computePlacement(for: nextMetrics, conflictOwner: conflict)
        if vm.wrapsPhysicalCamera != p.wrapsCamera {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                vm.wrapsPhysicalCamera = p.wrapsCamera
            }
        }
        if vm.anchorX != p.anchorX {
            vm.anchorX = p.anchorX
        }
        let target = Self.panelFrame(for: nextMetrics, anchorX: p.anchorX)
        if panel.frame != target {
            panel.setFrame(target, display: true, animate: animated)
        }
    }

    private func applyCustomDragAnchor(_ rawX: CGFloat) {
        guard let panel, let vm else { return }
        let m = vm.metrics
        var clamped = Self.clampAnchorX(rawX, in: m)
        // 无冲突时拖回摄像头附近自动磁吸居中
        if vm.externalNotchOwner == nil && abs(clamped - m.centerX) < 16 {
            clamped = m.centerX
        }
        let offset = clamped - m.centerX
        d.set(Double(offset), forKey: Key.notchCustomOffset)
        if !hasCustomOffset { hasCustomOffset = true }
        let wraps = m.hasPhysicalNotch && abs(offset) < 75 && vm.externalNotchOwner == nil
        if vm.wrapsPhysicalCamera != wraps {
            vm.wrapsPhysicalCamera = wraps
        }
        vm.anchorX = clamped
        let target = Self.panelFrame(for: m, anchorX: clamped)
        if panel.frame != target {
            panel.setFrame(target, display: true)
        }
    }

    private var hitScreenRect: NSRect {
        guard let vm else { return .zero }
        let m = vm.metrics
        let cx = round(vm.anchorX)
        let w = max(96, vm.cardSize.width)
        let h = max(m.notchHeight, vm.cardSize.height)
        if vm.isExpanded {
            return NSRect(
                x: cx - w / 2 - 10,
                y: m.screenFrame.maxY - h - 10,
                width: w + 20,
                height: h + 10
            )
        }
        if vm.toast != nil {
            return NSRect(
                x: cx - w / 2 - 4,
                y: m.screenFrame.maxY - h - 4,
                width: w + 8,
                height: h + 4
            )
        }
        return NSRect(
            x: cx - w / 2,
            y: m.screenFrame.maxY - h - 2,
            width: w,
            height: h + 2
        )
    }

    private func installMonitors() {
        removeMonitors()

        screenObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshConflictAndPosition()
            }
        )
        screenObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshConflictAndPosition()
                self?.panel?.orderFrontRegardless()
                self?.evaluatePointer()
            }
        )

        let poll = Timer(timeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, !self.isDraggingIsland else { return }
            self.refreshConflictAndPosition(animated: true)
        }
        RunLoop.main.add(poll, forMode: .common)
        conflictPollTimer = poll

        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in
            self?.handlePointerMove(event: e)
        }
        localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in
            self?.handlePointerMove(event: e)
            return e
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.handleOutsideClickIfNeeded()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            if e.type == .leftMouseDown {
                self?.armTopDragIfNeeded()
            }
            self?.handleOutsideClickIfNeeded()
            return e
        }
        globalUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.finishTopDragIfNeeded()
        }
        localUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] e in
            self?.finishTopDragIfNeeded()
            return e
        }
    }

    private func armTopDragIfNeeded() {
        guard let vm, !vm.isEditingText else { return }
        let loc = NSEvent.mouseLocation
        let topH = max(vm.metrics.notchHeight + 8, 40)
        let topStrip = NSRect(
            x: hitScreenRect.minX,
            y: vm.metrics.screenFrame.maxY - topH,
            width: hitScreenRect.width,
            height: topH
        )
        if topStrip.contains(loc) {
            dragArmed = true
            isDraggingIsland = false
            dragStartMouseX = loc.x
            dragStartAnchorX = vm.anchorX
        }
    }

    private func handlePointerMove(event: NSEvent) {
        if dragArmed && event.type == .leftMouseDragged {
            let dx = NSEvent.mouseLocation.x - dragStartMouseX
            if !isDraggingIsland && abs(dx) > 5 {
                isDraggingIsland = true
                expandWorkItem?.cancel()
                expandWorkItem = nil
                collapseWorkItem?.cancel()
                collapseWorkItem = nil
            }
            if isDraggingIsland {
                applyCustomDragAnchor(dragStartAnchorX + dx)
                return
            }
        }
        evaluatePointer()
    }

    private func finishTopDragIfNeeded() {
        guard dragArmed else { return }
        dragArmed = false
        if isDraggingIsland {
            isDraggingIsland = false
            evaluatePointer()
        }
    }

    private func removeMonitors() {
        screenObservers.forEach {
            NotificationCenter.default.removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        screenObservers.removeAll()
        conflictPollTimer?.invalidate()
        conflictPollTimer = nil
        if let m = globalMoveMonitor { NSEvent.removeMonitor(m); globalMoveMonitor = nil }
        if let m = localMoveMonitor { NSEvent.removeMonitor(m); localMoveMonitor = nil }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
        if let m = globalUpMonitor { NSEvent.removeMonitor(m); globalUpMonitor = nil }
        if let m = localUpMonitor { NSEvent.removeMonitor(m); localUpMonitor = nil }
        stopWatchdog()
    }

    private func ensureWatchdogRunning() {
        guard watchdogTimer == nil else { return }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.evaluatePointer()
        }
        RunLoop.main.add(t, forMode: .common)
        watchdogTimer = t
    }

    private func stopWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
    }

    private func handleOutsideClickIfNeeded() {
        guard let vm, vm.isExpanded || vm.toast != nil else { return }
        if !hitScreenRect.contains(NSEvent.mouseLocation) {
            collapseImmediate()
        }
    }

    func expandImmediate() {
        guard let vm else { return }
        collapseWorkItem?.cancel()
        expandWorkItem?.cancel()
        toastWorkItem?.cancel()
        panel?.ignoresMouseEvents = false
        if !vm.isExpanded {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) {
                vm.toast = nil
                vm.isExpanded = true
            }
        }
        ensureWatchdogRunning()
    }

    func collapseImmediate() {
        guard let vm else { return }
        expandWorkItem?.cancel()
        collapseWorkItem?.cancel()
        toastWorkItem?.cancel()
        vm.isEditingText = false
        panel?.makeFirstResponder(nil)
        panel?.resignKey()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            vm.isExpanded = false
            vm.isPickingTask = false
            vm.toast = nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.evaluatePointer()
        }
    }

    private func evaluatePointer() {
        guard !isDraggingIsland, let panel, let vm else { return }
        let loc = NSEvent.mouseLocation
        let inside = hitScreenRect.contains(loc)

        let shouldAcceptMouse = inside || vm.isEditingText
        if panel.ignoresMouseEvents == shouldAcceptMouse {
            panel.ignoresMouseEvents = !shouldAcceptMouse
        }

        if inside {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            if !vm.isExpanded && expandWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let vm = self.vm else { return }
                    self.expandWorkItem = nil
                    if self.hitScreenRect.contains(NSEvent.mouseLocation) {
                        self.toastWorkItem?.cancel()
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) {
                            vm.toast = nil
                            vm.isExpanded = true
                        }
                        self.ensureWatchdogRunning()
                    }
                }
                expandWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.085, execute: work)
            }
        } else {
            expandWorkItem?.cancel()
            expandWorkItem = nil
            if vm.isExpanded && !vm.isEditingText && collapseWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let vm = self.vm else { return }
                    self.collapseWorkItem = nil
                    if !self.hitScreenRect.contains(NSEvent.mouseLocation) && !vm.isEditingText {
                        self.panel?.makeFirstResponder(nil)
                        self.panel?.resignKey()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                            vm.isExpanded = false
                            vm.isPickingTask = false
                        }
                    }
                }
                collapseWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
            }
            if !vm.isExpanded && vm.toast == nil && !inside {
                stopWatchdog()
            }
        }
    }

    private func tearDown() {
        expandWorkItem?.cancel()
        collapseWorkItem?.cancel()
        toastWorkItem?.cancel()
        removeMonitors()
        panel?.orderOut(nil)
        panel = nil
        vm = nil
    }
}

// MARK: - 灵动岛配色（纯黑底无缝融合摄像头开孔 + 暖白纸墨点缀）

private enum NotchPalette {
    static let bg = Color.black
    static let cardFill = Color(hex: 0xF5EFE4, alpha: 0.065)
    static let cardHover = Color(hex: 0xF5EFE4, alpha: 0.11)
    static let ink = Color(hex: 0xF5EFE4)
    static let onInk = Color(hex: 0x121110)
    static let gray = Color(hex: 0x9C9588)
    static let faint = Color(hex: 0x5E594F)
    static let line = Color(hex: 0xF5EFE4, alpha: 0.11)
    static let border = Color(hex: 0xF5EFE4, alpha: 0.13)
    static let paused = Color(hex: 0xF2B33D)

    static func accent(_ p: Phase) -> Color {
        switch p {
        case .focus: return Color(hex: 0xF06A35)
        case .shortBreak: return Color(hex: 0x58BE7D)
        case .longBreak: return Color(hex: 0x7BA3DC)
        }
    }
}

// MARK: - 灵动岛主容器视图

private struct NotchIslandContainer: View {
    @ObservedObject var model: TimerModel
    @ObservedObject var wm: WindowManager
    @ObservedObject var vm: NotchViewModel
    let onExpandImmediate: () -> Void
    let onCollapseImmediate: () -> Void
    let onFocusQuickInput: () -> Void
    let onCyclePosition: () -> Void

    @State private var quickDraft = ""
    @FocusState private var quickInputFocused: Bool

    private var m: NotchMetrics { vm.metrics }
    private var accent: Color { NotchPalette.accent(model.phase) }
    private var isPaused: Bool { !model.isRunning && model.hasStarted }

    private var earRadius: CGFloat {
        if vm.isExpanded { return 11 }
        if vm.toast != nil { return 9 }
        return 7
    }

    private var bottomRadius: CGFloat {
        if vm.isExpanded { return 22 }
        if vm.toast != nil { return 18 }
        return 11
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            islandCard
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: NotchCardSizeKey.self, value: geo.size)
                    }
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(NotchCardSizeKey.self) { size in
            if size.width > 0 && size.height > 0 && vm.cardSize != size {
                vm.cardSize = size
            }
        }
        .onChange(of: quickInputFocused) { _, focused in
            vm.isEditingText = focused
            if focused { onFocusQuickInput() }
        }
        .onChange(of: vm.isExpanded) { _, expanded in
            if !expanded {
                quickInputFocused = false
                vm.isEditingText = false
            }
        }
    }

    @ViewBuilder
    private var islandInner: some View {
        if vm.isExpanded {
            expandedContent
        } else if let toast = vm.toast {
            toastContent(toast)
        } else {
            compactContent
        }
    }

    private var islandBorderOpacity: Double {
        (vm.isExpanded || vm.toast != nil) ? 1.0 : 0.35
    }

    private var islandShadowOpacity: Double {
        if vm.isExpanded { return 0.42 }
        return vm.toast != nil ? 0.3 : 0.14
    }

    private var islandBorder: some View {
        let colors: [Color] = [Color.clear, NotchPalette.border.opacity(islandBorderOpacity)]
        let gradient = LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
        return NotchShape(topEarRadius: earRadius, bottomCornerRadius: bottomRadius)
            .stroke(gradient, lineWidth: 0.8)
            .allowsHitTesting(false)
    }

    private var islandCard: some View {
        let shape = NotchShape(topEarRadius: earRadius, bottomCornerRadius: bottomRadius)
        let shadowRadius: CGFloat = vm.isExpanded ? 18 : 8
        let shadowY: CGFloat = vm.isExpanded ? 8 : 3
        return islandInner
            .background(shape.fill(NotchPalette.bg))
            .clipShape(shape)
            .overlay(islandBorder)
            .shadow(color: Color.black.opacity(islandShadowOpacity), radius: shadowRadius, x: 0, y: shadowY)
    }

    // MARK: 1. 紧凑态（贴合摄像头左右双翼）

    private var shortPhaseTitle: String {
        switch model.phase {
        case .focus: return "专注"
        case .shortBreak: return "短休"
        case .longBreak: return "长休"
        }
    }

    @ViewBuilder
    private var compactContent: some View {
        let active = model.isRunning || model.hasStarted
        if vm.wrapsPhysicalCamera {
            let wingW: CGFloat = active ? 76 : 62
            HStack(spacing: 0) {
                // 左翼：进度细环 + 阶段状态
                HStack(spacing: 5) {
                    if active {
                        NotchMiniRing(
                            progress: model.progress,
                            isPaused: isPaused,
                            color: isPaused ? NotchPalette.paused : accent,
                            size: 14.5
                        )
                        Text(isPaused ? "暂停" : shortPhaseTitle)
                            .font(Typo.text(11, .semibold))
                            .foregroundColor(isPaused ? NotchPalette.paused : NotchPalette.ink.opacity(0.9))
                            .lineLimit(1)
                    } else {
                        Image(systemName: model.phase.symbol)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(accent.opacity(0.9))
                        if model.stats.completed > 0 {
                            Text("\(model.stats.completed)")
                                .font(Typo.display(13))
                                .monospacedDigit()
                                .foregroundColor(NotchPalette.gray)
                        } else {
                            Text(shortPhaseTitle)
                                .font(Typo.text(10.5, .medium))
                                .foregroundColor(NotchPalette.gray)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.leading, earRadius + 9)
                .padding(.trailing, 5)
                .frame(width: earRadius + wingW, height: m.notchHeight, alignment: .leading)

                // 中间物理摄像头安全避让区
                Color.clear
                    .frame(width: m.notchWidth, height: m.notchHeight)

                // 右翼：实时倒计时大数字
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text(model.timeText)
                        .font(Typo.display(active ? 16.5 : 15))
                        .monospacedDigit()
                        .foregroundColor(
                            isPaused
                                ? NotchPalette.paused
                                : (active ? NotchPalette.ink : NotchPalette.ink.opacity(0.58))
                        )
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy(duration: 0.25), value: model.timeText)
                }
                .padding(.leading, 5)
                .padding(.trailing, earRadius + 10)
                .frame(width: earRadius + wingW, height: m.notchHeight, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture { onExpandImmediate() }
        } else {
            // 伴生副岛模式（避让 Token Monitor 等刘海应用）或无刘海显示器：顶部贴边紧凑灵动胶囊
            HStack(spacing: 6.5) {
                if active {
                    NotchMiniRing(
                        progress: model.progress,
                        isPaused: isPaused,
                        color: isPaused ? NotchPalette.paused : accent,
                        size: 14
                    )
                    Text(isPaused ? "暂停" : shortPhaseTitle)
                        .font(Typo.text(11, .semibold))
                        .foregroundColor(isPaused ? NotchPalette.paused : NotchPalette.ink.opacity(0.88))
                        .lineLimit(1)
                } else {
                    Image(systemName: model.phase.symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(accent)
                    if model.stats.completed > 0 {
                        Text("\(model.stats.completed)")
                            .font(Typo.display(12.5))
                            .monospacedDigit()
                            .foregroundColor(NotchPalette.gray)
                    }
                }
                Text(model.timeText)
                    .font(Typo.display(active ? 16 : 15))
                    .monospacedDigit()
                    .foregroundColor(
                        isPaused
                            ? NotchPalette.paused
                            : (active ? NotchPalette.ink : NotchPalette.ink.opacity(0.65))
                    )
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy(duration: 0.25), value: model.timeText)
            }
            .padding(.horizontal, earRadius + 11)
            .frame(height: m.notchHeight)
            .contentShape(Rectangle())
            .onTapGesture { onExpandImmediate() }
        }
    }

    // MARK: 2. 灵动弹窗提示态（完成番茄 / 打断确认 / 收起引导）

    private func toastContent(_ toast: NotchToast) -> some View {
        let totalW: CGFloat = vm.wrapsPhysicalCamera ? max(360, m.notchWidth + 190) : 336
        let toastAccent = NotchPalette.accent(toast.phase)
        return VStack(spacing: 0) {
            if vm.wrapsPhysicalCamera {
                let sideW = (totalW - m.notchWidth) / 2
                HStack(spacing: 0) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(toastAccent)
                            .frame(width: 6.5, height: 6.5)
                        Text("番茄钟")
                            .font(Typo.text(11, .semibold))
                            .foregroundColor(NotchPalette.gray)
                    }
                    .padding(.leading, earRadius + 10)
                    .frame(width: sideW, height: m.notchHeight, alignment: .leading)

                    Color.clear.frame(width: m.notchWidth, height: m.notchHeight)

                    HStack {
                        Spacer(minLength: 0)
                        Text(model.timeText)
                            .font(Typo.display(15.5))
                            .monospacedDigit()
                            .foregroundColor(NotchPalette.ink)
                    }
                    .padding(.trailing, earRadius + 10)
                    .frame(width: sideW, height: m.notchHeight, alignment: .trailing)
                }
            } else {
                Color.clear.frame(height: 6)
            }

            HStack(spacing: 10) {
                Image(systemName: toast.phase.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(toastAccent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(toastAccent.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(Typo.text(12.5, .semibold))
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                    Text(toast.subtitle)
                        .font(Typo.text(11, .regular))
                        .foregroundColor(NotchPalette.gray)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)

                if toast.showStartAction {
                    Button {
                        model.start()
                        onCollapseImmediate()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text("开始")
                                .font(Typo.text(11.5, .semibold))
                        }
                        .foregroundColor(NotchPalette.onInk)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(Capsule().fill(NotchPalette.ink))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, earRadius + 12)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .frame(width: totalW)
        .contentShape(Rectangle())
        .onTapGesture { onExpandImmediate() }
    }

    // MARK: 3. 悬停展开控制舱

    private var expandedContent: some View {
        let totalW: CGFloat = vm.wrapsPhysicalCamera ? max(408, m.notchWidth + 228) : 356
        let sideW = vm.wrapsPhysicalCamera ? (totalW - m.notchWidth) / 2 : 0
        return VStack(alignment: .leading, spacing: 10) {
            // 第一行：顶部状态栏（阶段切换 + 今日番茄数 + 位置换侧 + 唤起主窗）
            if vm.wrapsPhysicalCamera {
                HStack(spacing: 0) {
                    phaseStrip
                        .padding(.leading, earRadius + 8)
                        .frame(width: sideW, height: m.notchHeight, alignment: .leading)

                    Color.clear.frame(width: m.notchWidth, height: m.notchHeight)

                    headerRightActions
                        .padding(.trailing, earRadius + 8)
                        .frame(width: sideW, height: m.notchHeight, alignment: .trailing)
                }
            } else {
                HStack {
                    phaseStrip
                    Spacer()
                    headerRightActions
                }
                .padding(.horizontal, earRadius + 12)
                .frame(height: max(30, m.notchHeight))
            }

            // 第二行：大号倒计时 + 状态预计时间 + 核心控制按钮
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.timeText)
                        .font(Typo.display(42))
                        .monospacedDigit()
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy(duration: 0.25), value: model.timeText)

                    HStack(spacing: 7) {
                        statusBadge
                        streakDots
                    }
                }
                Spacer(minLength: 4)
                controlButtons
            }
            .padding(.horizontal, earRadius + 14)

            // 第三行：分段细进度条
            NotchProgressBar(progress: model.progress, accent: isPaused ? NotchPalette.paused : accent)
                .padding(.horizontal, earRadius + 14)

            // 第四行：当前任务（完成 / 切换 / 快速添加）+ 内外打断，或休息建议
            if model.phase == .focus {
                focusBottomArea
                    .padding(.horizontal, earRadius + 12)
                    .padding(.bottom, 12)
            } else {
                breakBottomArea
                    .padding(.horizontal, earRadius + 14)
                    .padding(.bottom, 13)
            }
        }
        .frame(width: totalW)
    }

    private var phaseStrip: some View {
        HStack(spacing: 2) {
            ForEach([(Phase.focus, "专注"), (.shortBreak, "短休"), (.longBreak, "长休")], id: \.0) { item in
                let selected = model.phase == item.0
                Button {
                    model.select(item.0)
                } label: {
                    Text(item.1)
                        .font(Typo.text(10.5, selected ? .semibold : .medium))
                        .foregroundColor(selected ? NotchPalette.ink : NotchPalette.gray)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(selected ? NotchPalette.cardHover : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var positionHelpText: String {
        if let app = vm.externalNotchOwner {
            return "已自动避让 \(app) · 点击切换刘海左/右侧（也可按住顶部横向拖动微调）"
        }
        return "切换灵动岛位置：居中摄像头 / 刘海右侧 / 刘海左侧（也可按住顶部横向拖动）"
    }

    private var headerRightActions: some View {
        HStack(spacing: 5) {
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                Circle()
                    .fill(NotchPalette.accent(.focus))
                    .frame(width: 6, height: 6)
                Text("\(model.stats.completed)")
                    .font(Typo.display(13))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink)
            }
            .padding(.horizontal, 6.5)
            .frame(height: 21)
            .background(Capsule().fill(NotchPalette.cardFill))
            .help("今日已完成 \(model.stats.completed) 个番茄")

            Button {
                onCyclePosition()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(NotchPalette.cardFill))
                    .overlay(Circle().strokeBorder(NotchPalette.line, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .help(positionHelpText)

            Button {
                wm.showMainWindow()
                onCollapseImmediate()
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(NotchPalette.cardFill))
                    .overlay(Circle().strokeBorder(NotchPalette.line, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .help("打开番茄钟主窗口（⌥⌘D）")
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if model.isRunning {
            HStack(spacing: 3) {
                Image(systemName: "arrow.down.right")
                    .font(.system(size: 9.5, weight: .bold))
                Text("\(Fmt.hm.string(from: model.projectedEnd)) 结束")
            }
            .font(Typo.text(11, .medium))
            .foregroundColor(accent)
        } else if model.hasStarted {
            Text("已暂停")
                .font(Typo.text(11, .semibold))
                .foregroundColor(NotchPalette.paused)
        } else {
            Text(model.phase == .focus ? "第 \(model.stats.completed + 1) 个番茄" : "准备\(model.phase.title)")
                .font(Typo.text(11, .medium))
                .foregroundColor(NotchPalette.gray)
        }
    }

    private var streakDots: some View {
        HStack(spacing: 3.5) {
            ForEach(0..<model.longEvery, id: \.self) { i in
                Capsule()
                    .fill(i < model.streak ? NotchPalette.ink : NotchPalette.ink.opacity(0.18))
                    .frame(width: 9, height: 2.5)
            }
        }
        .help("每 \(model.longEvery) 个番茄后长休息")
    }

    private var controlButtons: some View {
        let primaryTitle = model.isRunning ? "暂停" : (model.hasStarted ? "继续" : "开始")
        return HStack(spacing: 7) {
            notchCircleButton(icon: "arrow.counterclockwise", help: "重置本段（⌘R）") {
                model.reset()
            }

            Button {
                model.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 10.5, weight: .bold))
                    Text(primaryTitle)
                        .font(Typo.text(12.5, .semibold))
                }
                .foregroundColor(NotchPalette.onInk)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Capsule().fill(NotchPalette.ink))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .help("开始 / 暂停（空格）")

            notchCircleButton(
                icon: "forward.end",
                help: model.phase == .focus ? "放弃本番茄（中途跳过记为作废）" : "结束休息"
            ) {
                model.skip()
            }
        }
    }

    private func notchCircleButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .frame(width: 30, height: 30)
                .background(Circle().fill(NotchPalette.cardFill))
                .overlay(Circle().strokeBorder(NotchPalette.line, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .help(help)
    }

    // MARK: 专注阶段底部：任务切换 & 内外打断

    private var focusBottomArea: some View {
        let unfinished = model.sortedTasks.filter { !$0.finished }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let cur = model.currentTask, !cur.finished {
                    Button {
                        model.toggleFinished(cur.id)
                    } label: {
                        Circle()
                            .strokeBorder(NotchPalette.ink.opacity(0.65), lineWidth: 1.2)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundColor(NotchPalette.gray.opacity(0.7))
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                    .help("将当前任务标记为已完成")
                }

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        vm.isPickingTask.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let cur = model.currentTask {
                            if cur.isTop3 {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(accent)
                            }
                            Text(cur.title)
                                .font(Typo.text(12, .medium))
                                .foregroundColor(NotchPalette.ink)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(cur.done)/\(cur.estimate)")
                                .font(Typo.display(12.5))
                                .monospacedDigit()
                                .foregroundColor(NotchPalette.gray)
                        } else {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 11))
                                .foregroundColor(NotchPalette.gray)
                            Text(unfinished.isEmpty ? "添加今日待办…" : "选择当前专注任务…")
                                .font(Typo.text(12, .medium))
                                .foregroundColor(NotchPalette.gray)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                        }
                        Image(systemName: vm.isPickingTask ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(NotchPalette.gray)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(NotchPalette.cardFill))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击切换任务或快速新建任务")

                notchInterruptChip(
                    mark: "-",
                    label: "内",
                    count: model.sessionInternal,
                    help: "记录内部打断（快捷键 -）",
                    onLog: { model.logInterruption(internal: true) },
                    onUndo: { _ = model.undoInterruption(internal: true) }
                )
                notchInterruptChip(
                    mark: "=",
                    label: "外",
                    count: model.sessionExternal,
                    help: "记录外部打断（快捷键 =）",
                    onLog: { model.logInterruption(internal: false) },
                    onUndo: { _ = model.undoInterruption(internal: false) }
                )
            }

            if vm.isPickingTask {
                VStack(alignment: .leading, spacing: 3) {
                    if !unfinished.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(unfinished.prefix(6).enumerated()), id: \.element.id) { idx, task in
                                    let isCur = task.id == model.currentTaskID
                                    Button {
                                        model.selectTask(task.id)
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                            vm.isPickingTask = false
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Text("\(idx + 1)")
                                                .font(Typo.display(12))
                                                .foregroundColor(isCur ? accent : NotchPalette.gray)
                                                .frame(width: 14)
                                            if task.isTop3 {
                                                Image(systemName: "star.fill")
                                                    .font(.system(size: 8))
                                                    .foregroundColor(accent)
                                            }
                                            Text(task.title)
                                                .font(Typo.text(11.5, isCur ? .semibold : .regular))
                                                .foregroundColor(NotchPalette.ink)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            if let p = task.priority {
                                                Text("P\(p)")
                                                    .font(Typo.display(10.5))
                                                    .foregroundColor(p <= 1 ? accent : NotchPalette.gray)
                                            }
                                            Text("\(task.done)/\(task.estimate)")
                                                .font(Typo.display(12))
                                                .monospacedDigit()
                                                .foregroundColor(NotchPalette.gray)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(isCur ? NotchPalette.cardHover : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(maxHeight: min(CGFloat(unfinished.prefix(6).count) * 26 + 4, 134))
                        .scrollIndicators(.never)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(NotchPalette.gray)
                        TextField("快速添加：写周报 ×2 P1 @明天", text: $quickDraft)
                            .textFieldStyle(.plain)
                            .font(Typo.text(11.5))
                            .foregroundColor(NotchPalette.ink)
                            .focused($quickInputFocused)
                            .onSubmit {
                                let trimmed = quickDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                if let added = model.addTask(trimmed) {
                                    model.selectTask(added.id)
                                }
                                quickDraft = ""
                                quickInputFocused = false
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    vm.isPickingTask = false
                                }
                            }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(NotchPalette.cardFill))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onFocusQuickInput()
                        quickInputFocused = true
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func notchInterruptChip(
        mark: String,
        label: String,
        count: Int,
        help: String,
        onLog: @escaping () -> Void,
        onUndo: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: onLog) {
                HStack(spacing: 3) {
                    Text(mark)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                    Text(label)
                        .font(Typo.text(11, .medium))
                }
                .foregroundColor(NotchPalette.ink)
                .padding(.leading, 7)
                .padding(.trailing, count > 0 ? 4 : 7)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help(help)

            if count > 0 {
                Button(action: onUndo) {
                    Text("\(count)")
                        .font(Typo.display(12))
                        .monospacedDigit()
                        .foregroundColor(accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(accent.opacity(0.18)))
                        .padding(.trailing, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help("点击撤销 1 次误记打断")
            }
        }
        .background(Capsule().fill(NotchPalette.cardFill))
        .overlay(Capsule().strokeBorder(NotchPalette.line, lineWidth: 1))
    }

    private var breakBottomArea: some View {
        HStack(spacing: 8) {
            Image(systemName: model.phase.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(accent)
            Text(model.breakTip)
                .font(Typo.serif(13.5))
                .foregroundColor(NotchPalette.ink.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 灵动岛内嵌小组件

private struct NotchMiniRing: View {
    let progress: Double
    let isPaused: Bool
    let color: Color
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.2), lineWidth: 2.1)
            Circle()
                .trim(from: 0, to: max(0.04, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: size * 0.42, weight: .black))
                    .foregroundColor(color)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: size * 0.28, height: size * 0.28)
            }
        }
        .frame(width: size, height: size)
        .animation(.linear(duration: 0.2), value: progress)
    }
}

private struct NotchProgressBar: View {
    let progress: Double
    let accent: Color

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let p = min(1, max(0, progress))
            let gap: CGFloat = p > 0.005 && p < 0.995 ? 3 : 0
            let done = max(0, w * p - gap / 2)
            HStack(spacing: gap) {
                if done > 0 {
                    Capsule()
                        .fill(accent)
                        .frame(width: done)
                }
                Capsule()
                    .fill(Color.white.opacity(0.18))
            }
        }
        .frame(height: 3)
        .animation(.linear(duration: 0.2), value: progress)
    }
}
