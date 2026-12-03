// MacBook 灵动岛与伴生悬浮胶囊控制器：
// - 无冲突居中时：以顶部无描边反弯轮廓无缝融合摄像头物理黑边，左右双翼对称显示进度环与倒计时
// - 旁侧伴生或无刘海屏时：化作菜单栏垂直居中的真悬浮圆胶囊（iOS Split Dynamic Island 风格），绝不伪造第二块假刘海
// - 鼠标移入丝滑展开为高对比度暗曜石实时活动面板（圆形进度拨盘主控 + 圆润等宽大数字 + 极简无框底栏）
// - 岛外透明区域动态开启 ignoresMouseEvents，100% 穿透点击不遮挡菜单栏与应用窗口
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

// MARK: - 居中物理刘海轮廓（仅在包裹真实摄像头时使用）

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

/// 居中刘海专用下缘高光描边（开放路径：绝不在顶部黑边与反弯耳角画线，杜绝毛刺）
private struct NotchRimShape: Shape {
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
        let inset: CGFloat = 0.45
        let r = rect.insetBy(dx: inset, dy: inset)
        let ear = min(max(0, topEarRadius), r.height * 0.42, r.width * 0.15)
        let bodyW = max(1, r.width - ear * 2)
        let br = min(max(2, bottomCornerRadius), r.height * 0.5, bodyW * 0.5)

        let xL = r.minX + ear
        let xR = r.maxX - ear
        let yStart = r.minY + ear
        let yB = r.maxY

        var p = Path()
        p.move(to: CGPoint(x: xL, y: yStart))
        p.addLine(to: CGPoint(x: xL, y: yB - br))
        p.addQuadCurve(to: CGPoint(x: xL + br, y: yB), control: CGPoint(x: xL, y: yB))
        p.addLine(to: CGPoint(x: xR - br, y: yB))
        p.addQuadCurve(to: CGPoint(x: xR, y: yB - br), control: CGPoint(x: xR, y: yB))
        p.addLine(to: CGPoint(x: xR, y: yStart))
        return p
    }
}

// MARK: - 突破菜单栏高度限制的无激活悬浮面板

private final class NotchPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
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
    @Published var cardSize: CGSize = CGSize(width: 90, height: 28)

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

    private static let canvasSize = NSSize(width: 480, height: 460)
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

    /// 收起主窗口时在灵动岛轻弹提示
    func announceDocked() {
        guard let model else { return }
        if !isEnabled {
            UserDefaults.standard.set(true, forKey: Key.notch)
            setEnabled(true)
        }
        let subtitle = vm?.wrapsPhysicalCamera == true
            ? "鼠标移至摄像头处即可展开控制舱"
            : "鼠标移至顶部胶囊即可展开控制舱"
        presentToast(
            NotchToast(
                title: "已收起到灵动岛",
                subtitle: subtitle,
                phase: model.phase,
                showStartAction: !model.isRunning
            ),
            duration: 2.3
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
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            vm.toast = item
        }
        ensureWatchdogRunning()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let vm = self.vm else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                vm.toast = nil
            }
            self.evaluatePointer()
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: 第三方刘海应用冲突检测、伴生副岛定位与鼠标追踪

    private static func defaultSideOffset(for m: NotchMetrics) -> CGFloat {
        // 紧凑悬浮胶囊仅约 80pt 宽，贴靠在主刘海岛旁约 28pt 呼吸间距处，形成 iOS 分体双灵动岛视觉
        m.hasPhysicalNotch ? round(m.notchWidth / 2 + 132) : 160
    }

    private static func clampAnchorX(_ x: CGFloat, in m: NotchMetrics) -> CGFloat {
        let margin = min(180, m.screenFrame.width * 0.24)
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
            let wraps = m.hasPhysicalNotch && abs(x - m.centerX) < 70 && conflictOwner == nil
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
        if vm.externalNotchOwner == nil && abs(clamped - m.centerX) < 16 {
            clamped = m.centerX
        }
        let offset = clamped - m.centerX
        d.set(Double(offset), forKey: Key.notchCustomOffset)
        if !hasCustomOffset { hasCustomOffset = true }
        let wraps = m.hasPhysicalNotch && abs(offset) < 70 && vm.externalNotchOwner == nil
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
        let w = max(72, vm.cardSize.width)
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
        let topH = max(vm.metrics.notchHeight + 10, 42)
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
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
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
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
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
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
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
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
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

// MARK: - 灵动岛暗曜石高对比度色彩系统（Apple Live Activity 风格）

private enum IslandPalette {
    static let floatingTop = Color(hex: 0x17181E)
    static let floatingBottom = Color(hex: 0x0B0C0F)
    static let notchBottom = Color(hex: 0x0A0B0E)

    static let ink = Color.white
    static let secondary = Color.white.opacity(0.54)
    static let muted = Color.white.opacity(0.35)
    static let hairline = Color.white.opacity(0.075)
    static let subtleFill = Color.white.opacity(0.06)
    static let activeFill = Color.white.opacity(0.13)
    static let paused = Color(hex: 0xFFCC00)

    static func accent(_ p: Phase) -> Color {
        switch p {
        case .focus: return Color(hex: 0xFF622E)
        case .shortBreak: return Color(hex: 0x32D760)
        case .longBreak: return Color(hex: 0x5AC8FA)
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

    private static let pillHeight: CGFloat = 24

    private var m: NotchMetrics { vm.metrics }
    private var accent: Color { IslandPalette.accent(model.phase) }
    private var isPaused: Bool { !model.isRunning && model.hasStarted }
    private var activeTint: Color { isPaused ? IslandPalette.paused : accent }

    private var earRadius: CGFloat {
        if vm.isExpanded { return 15 }
        if vm.toast != nil { return 12 }
        return 8
    }

    private var notchBottomRadius: CGFloat {
        if vm.isExpanded { return 28 }
        if vm.toast != nil { return 23 }
        return 13
    }

    /// 悬浮模式连续圆角：紧凑态 12pt（配合 24pt 高度即为完美对称胶囊 Capsule），展开态平滑过渡为 26pt 大圆角卡片
    private var floatingRadius: CGFloat {
        if vm.isExpanded { return 26 }
        if vm.toast != nil { return 22 }
        return Self.pillHeight / 2
    }

    /// 悬浮模式顶部边距：紧凑态在菜单栏内精确光学垂直居中；包裹物理刘海时贴齐 0pt
    private var topOffset: CGFloat {
        guard !vm.wrapsPhysicalCamera else { return 0 }
        if vm.isExpanded { return 6 }
        if vm.toast != nil { return 5 }
        return max(3, round((m.notchHeight - Self.pillHeight) / 2))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            islandCard
                .padding(.top, topOffset)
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

    @ViewBuilder
    private var islandCard: some View {
        if vm.wrapsPhysicalCamera {
            notchWrappedCard
        } else {
            floatingCapsuleCard
        }
    }

    private var notchWrappedCard: some View {
        let shape = NotchShape(topEarRadius: earRadius, bottomCornerRadius: notchBottomRadius)
        let rim = NotchRimShape(topEarRadius: earRadius, bottomCornerRadius: notchBottomRadius)
        let shadowRadius: CGFloat = vm.isExpanded ? 22 : (vm.toast != nil ? 14 : 6)
        let shadowY: CGFloat = vm.isExpanded ? 11 : (vm.toast != nil ? 6 : 2)
        let shadowAlpha: Double = vm.isExpanded ? 0.52 : (vm.toast != nil ? 0.34 : 0.14)
        let rimAlpha: Double = vm.isExpanded ? 0.15 : (vm.toast != nil ? 0.13 : 0.08)

        return islandInner
            .background(
                ZStack {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.45),
                            .init(color: vm.isExpanded ? IslandPalette.notchBottom : .black, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    if vm.isExpanded {
                        RadialGradient(
                            colors: [activeTint.opacity(model.isRunning ? 0.11 : 0.05), .clear],
                            center: .bottomLeading,
                            startRadius: 8,
                            endRadius: 210
                        )
                    }
                }
            )
            .clipShape(shape)
            .overlay(
                rim.stroke(
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(rimAlpha)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(shadowAlpha), radius: shadowRadius, x: 0, y: shadowY)
    }

    private var floatingCapsuleCard: some View {
        let shape = RoundedRectangle(cornerRadius: floatingRadius, style: .continuous)
        let shadowRadius: CGFloat = vm.isExpanded ? 22 : (vm.toast != nil ? 14 : 5)
        let shadowY: CGFloat = vm.isExpanded ? 11 : (vm.toast != nil ? 6 : 2.5)
        let shadowAlpha: Double = vm.isExpanded ? 0.50 : (vm.toast != nil ? 0.38 : 0.28)
        let topBorderAlpha: Double = vm.isExpanded ? 0.21 : 0.18
        let bottomBorderAlpha: Double = vm.isExpanded ? 0.07 : 0.06

        return islandInner
            .background(
                ZStack {
                    LinearGradient(
                        colors: [IslandPalette.floatingTop, IslandPalette.floatingBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    if vm.isExpanded || vm.toast != nil {
                        RadialGradient(
                            colors: [activeTint.opacity(model.isRunning ? 0.14 : 0.06), .clear],
                            center: .topLeading,
                            startRadius: 4,
                            endRadius: 190
                        )
                    }
                }
            )
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(topBorderAlpha), Color.white.opacity(bottomBorderAlpha)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(shadowAlpha), radius: shadowRadius, x: 0, y: shadowY)
    }

    // MARK: 1. 紧凑态（居中双翼 / 旁侧悬浮真胶囊）

    private var compactTimeColor: Color {
        if isPaused { return IslandPalette.paused }
        if model.isRunning { return IslandPalette.ink }
        return Color.white.opacity(0.86)
    }

    @ViewBuilder
    private var compactContent: some View {
        if vm.wrapsPhysicalCamera {
            let wingW: CGFloat = 58
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    IslandMiniDial(
                        progress: model.progress,
                        isRunning: model.isRunning,
                        isPaused: isPaused,
                        color: activeTint,
                        size: 14.5
                    )
                    if isPaused {
                        Text("暂停")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(IslandPalette.paused)
                            .lineLimit(1)
                    } else if model.stats.completed > 0 {
                        Text("\(model.stats.completed)")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(IslandPalette.secondary)
                    }
                }
                .padding(.leading, earRadius + 9)
                .frame(width: earRadius + wingW, height: m.notchHeight, alignment: .leading)

                Color.clear
                    .frame(width: m.notchWidth, height: m.notchHeight)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text(model.timeText)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(compactTimeColor)
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy(duration: 0.25), value: model.timeText)
                }
                .padding(.trailing, earRadius + 9)
                .frame(width: earRadius + wingW, height: m.notchHeight, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture { onExpandImmediate() }
        } else {
            // 旁侧伴生或无刘海模式：极简高精致度对称悬浮胶囊 [ (◔) 24:59 ]
            HStack(spacing: 6.5) {
                IslandMiniDial(
                    progress: model.progress,
                    isRunning: model.isRunning,
                    isPaused: isPaused,
                    color: activeTint,
                    size: 14
                )
                Text(model.timeText)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(compactTimeColor)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy(duration: 0.25), value: model.timeText)
            }
            .padding(.leading, 8.5)
            .padding(.trailing, 10)
            .frame(height: Self.pillHeight)
            .contentShape(Capsule())
            .onTapGesture { onExpandImmediate() }
        }
    }

    // MARK: 2. 灵动轻弹窗态（完成番茄 / 打断确认 / 收起引导）

    private func toastContent(_ toast: NotchToast) -> some View {
        let totalW: CGFloat = vm.wrapsPhysicalCamera ? max(360, m.notchWidth + 188) : 316
        let toastAccent = IslandPalette.accent(toast.phase)
        let hPad: CGFloat = vm.wrapsPhysicalCamera ? (earRadius + 12) : 14

        return VStack(spacing: 0) {
            if vm.wrapsPhysicalCamera {
                let sideW = (totalW - m.notchWidth) / 2
                HStack(spacing: 0) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(toastAccent)
                            .frame(width: 6, height: 6)
                        Text("番茄钟")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(IslandPalette.secondary)
                    }
                    .padding(.leading, earRadius + 10)
                    .frame(width: sideW, height: m.notchHeight, alignment: .leading)

                    Color.clear.frame(width: m.notchWidth, height: m.notchHeight)

                    HStack {
                        Spacer(minLength: 0)
                        Text(model.timeText)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(IslandPalette.ink)
                    }
                    .padding(.trailing, earRadius + 10)
                    .frame(width: sideW, height: m.notchHeight, alignment: .trailing)
                }
            }

            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(toastAccent.opacity(0.18))
                    Image(systemName: toast.phase.symbol)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(toastAccent)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.ink)
                        .lineLimit(1)
                    Text(toast.subtitle)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(IslandPalette.secondary)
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
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .frame(height: 27)
                        .background(Capsule().fill(toastAccent))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, hPad)
            .padding(.top, vm.wrapsPhysicalCamera ? 6 : 11)
            .padding(.bottom, 11)
        }
        .frame(width: totalW)
        .contentShape(Rectangle())
        .onTapGesture { onExpandImmediate() }
    }

    // MARK: 3. 悬停展开控制舱（Apple Live Activity 极简分层布局）

    private var expandedContent: some View {
        let totalW: CGFloat = vm.wrapsPhysicalCamera ? max(388, m.notchWidth + 208) : 344
        let sideW = vm.wrapsPhysicalCamera ? (totalW - m.notchWidth) / 2 : 0
        let hInset: CGFloat = vm.wrapsPhysicalCamera ? (earRadius + 14) : 17

        return VStack(alignment: .leading, spacing: 0) {
            // 第一层：轻量化顶栏（无框幽灵图标 + 一体式阶段胶囊，居中刘海模式下自然避开摄像头宽度）
            if vm.wrapsPhysicalCamera {
                HStack(spacing: 0) {
                    todayCountBadge(showLabel: true)
                        .padding(.leading, earRadius + 9)
                        .frame(width: sideW, height: m.notchHeight, alignment: .leading)

                    Color.clear.frame(width: m.notchWidth, height: m.notchHeight)

                    windowActionCluster
                        .padding(.trailing, earRadius + 8)
                        .frame(width: sideW, height: m.notchHeight, alignment: .trailing)
                }

                HStack {
                    phaseSegmentedPill
                    Spacer(minLength: 6)
                    streakDots
                }
                .padding(.horizontal, hInset)
                .padding(.top, 6)
                .padding(.bottom, 2)
            } else {
                HStack(spacing: 8) {
                    phaseSegmentedPill
                    Spacer(minLength: 4)
                    headerRightCluster
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 2)
            }

            // 第二层：视觉核心区（左：微状态与大号圆润倒计时；右：重置 + 环形进度播放主钮 + 跳过）
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        statusLabel
                        if !vm.wrapsPhysicalCamera {
                            streakDots
                        }
                    }
                    Text(model.timeText)
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .tracking(-0.8)
                        .foregroundStyle(isPaused ? IslandPalette.paused : IslandPalette.ink)
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy(duration: 0.25), value: model.timeText)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    IslandGhostIconButton(
                        icon: "arrow.counterclockwise",
                        size: 30,
                        iconSize: 12,
                        help: "重置本段（⌘R）"
                    ) {
                        model.reset()
                    }

                    IslandHeroDialButton(
                        progress: model.progress,
                        isRunning: model.isRunning,
                        isPaused: isPaused,
                        color: activeTint
                    ) {
                        model.toggle()
                    }

                    IslandGhostIconButton(
                        icon: "forward.end",
                        size: 30,
                        iconSize: 12,
                        help: model.phase == .focus ? "放弃本番茄（中途跳过记为作废）" : "结束休息"
                    ) {
                        model.skip()
                    }
                }
            }
            .padding(.horizontal, hInset)
            .padding(.top, vm.wrapsPhysicalCamera ? 8 : 10)
            .padding(.bottom, 12)

            // 发丝级柔光分割线
            Rectangle()
                .fill(IslandPalette.hairline)
                .frame(height: 0.75)
                .padding(.horizontal, hInset - 2)

            // 第三层：无框任务与打断底栏 / 休息提示
            if model.phase == .focus {
                focusFooter(hInset: hInset)
            } else {
                breakFooter(hInset: hInset)
            }
        }
        .frame(width: totalW)
    }

    private var phaseSegmentedPill: some View {
        HStack(spacing: 1) {
            ForEach([(Phase.focus, "专注"), (.shortBreak, "短休"), (.longBreak, "长休")], id: \.0) { item in
                IslandPhaseTab(
                    title: item.1,
                    isSelected: model.phase == item.0,
                    dotColor: IslandPalette.accent(item.0)
                ) {
                    model.select(item.0)
                }
            }
        }
        .padding(2)
        .background(Capsule().fill(IslandPalette.subtleFill))
    }

    private var positionHelpText: String {
        if let app = vm.externalNotchOwner {
            return "已自动避让 \(app) · 点击切换刘海左/右侧（也可按住胶囊横向拖动）"
        }
        return "切换灵动岛位置：居中 / 刘海右侧 / 刘海左侧（也可按住顶部横向拖动）"
    }

    private func todayCountBadge(showLabel: Bool) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(IslandPalette.accent(.focus))
                .frame(width: 5.5, height: 5.5)
            Text(showLabel ? "今日 \(model.stats.completed)" : "\(model.stats.completed)")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.76))
        }
        .padding(.horizontal, showLabel ? 2 : 6)
        .frame(height: 22)
        .help("今日已完成 \(model.stats.completed) 个番茄")
    }

    private var windowActionCluster: some View {
        HStack(spacing: 3) {
            Spacer(minLength: 0)
            IslandGhostIconButton(
                icon: "arrow.left.arrow.right",
                size: 24,
                iconSize: 10.5,
                help: positionHelpText,
                action: onCyclePosition
            )

            IslandGhostIconButton(
                icon: "arrow.up.left.and.arrow.down.right",
                size: 24,
                iconSize: 10.5,
                help: "打开番茄钟主窗口（⌥⌘D）"
            ) {
                wm.showMainWindow()
                onCollapseImmediate()
            }
        }
    }

    private var headerRightCluster: some View {
        HStack(spacing: 3) {
            Spacer(minLength: 0)
            todayCountBadge(showLabel: false)
            windowActionCluster
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        if model.isRunning {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(accent)
                    .frame(width: 5.5, height: 5.5)
                Text("\(Fmt.hm.string(from: model.projectedEnd)) 结束")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(accent)
            }
        } else if model.hasStarted {
            Text("已暂停")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(IslandPalette.paused)
        } else {
            Text(model.phase == .focus ? "第 \(model.stats.completed + 1) 个番茄" : "准备\(model.phase.title)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(IslandPalette.secondary)
        }
    }

    private var streakDots: some View {
        HStack(spacing: 4) {
            ForEach(0..<model.longEvery, id: \.self) { i in
                Circle()
                    .fill(i < model.streak ? accent : Color.white.opacity(0.16))
                    .frame(width: 5, height: 5)
            }
        }
        .help("每 \(model.longEvery) 个番茄后长休息")
    }

    // MARK: 专注阶段底栏：任务完成 / 切换 / 快速新建 & 极简打断胶囊

    private func focusFooter(hInset: CGFloat) -> some View {
        let unfinished = model.sortedTasks.filter { !$0.finished }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                if let cur = model.currentTask, !cur.finished {
                    IslandCheckButton(accent: accent) {
                        model.toggleFinished(cur.id)
                    }
                }

                IslandTaskSelectorButton(
                    currentTask: model.currentTask,
                    hasUnfinished: !unfinished.isEmpty,
                    isExpanded: vm.isPickingTask,
                    accent: accent
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        vm.isPickingTask.toggle()
                    }
                }

                IslandInterruptPill(
                    label: "内",
                    count: model.sessionInternal,
                    accent: accent,
                    help: "记录内部打断（快捷键 -）",
                    onLog: { model.logInterruption(internal: true) },
                    onUndo: { _ = model.undoInterruption(internal: true) }
                )

                IslandInterruptPill(
                    label: "外",
                    count: model.sessionExternal,
                    accent: accent,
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
                                ForEach(unfinished.prefix(6)) { task in
                                    IslandTaskRow(
                                        task: task,
                                        isCurrent: task.id == model.currentTaskID,
                                        accent: accent
                                    ) {
                                        model.selectTask(task.id)
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                            vm.isPickingTask = false
                                        }
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: min(CGFloat(unfinished.prefix(6).count) * 28 + 2, 142))
                        .scrollIndicators(.never)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(IslandPalette.secondary)
                        TextField("新建待办：写周报 ×2 P1 @明天", text: $quickDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(IslandPalette.ink)
                            .focused($quickInputFocused)
                            .onSubmit {
                                let trimmed = quickDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                if let added = model.addTask(trimmed) {
                                    model.selectTask(added.id)
                                }
                                quickDraft = ""
                                quickInputFocused = false
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                    vm.isPickingTask = false
                                }
                            }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.055))
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onFocusQuickInput()
                        quickInputFocused = true
                    }
                }
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(IslandPalette.hairline, lineWidth: 0.75)
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, hInset - 3)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func breakFooter(hInset: CGFloat) -> some View {
        HStack(spacing: 8) {
            Image(systemName: model.phase.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
            Text(model.breakTip)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.76))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let cur = model.currentTask, !cur.finished {
                Text(cur.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(IslandPalette.muted)
                    .lineLimit(1)
                    .frame(maxWidth: 105, alignment: .trailing)
            }
        }
        .padding(.horizontal, hInset)
        .padding(.top, 9)
        .padding(.bottom, 12)
    }
}

// MARK: - 灵动岛精致交互子组件

/// 紧凑态 14pt 实时进度环（运行中为发光圆弧，暂停为琥珀双竖线，未开始为柔光播放徽章）
private struct IslandMiniDial: View {
    let progress: Double
    let isRunning: Bool
    let isPaused: Bool
    let color: Color
    let size: CGFloat

    var body: some View {
        ZStack {
            if isRunning || isPaused {
                Circle()
                    .stroke(color.opacity(0.24), lineWidth: 2.0)
                Circle()
                    .trim(from: 0, to: max(0.05, min(1, progress)))
                    .stroke(color, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if isPaused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: size * 0.42, weight: .black))
                        .foregroundStyle(color)
                } else {
                    Circle()
                        .fill(color)
                        .frame(width: size * 0.27, height: size * 0.27)
                }
            } else {
                Circle()
                    .fill(color.opacity(0.22))
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(color)
                    .offset(x: 0.6)
            }
        }
        .frame(width: size, height: size)
        .animation(.linear(duration: 0.2), value: progress)
    }
}

/// 展开态核心 46pt 环形进度主控按钮（仿 iOS 时钟实时活动：外圈实时进度环 + 内核开始/暂停）
private struct IslandHeroDialButton: View {
    let progress: Double
    let isRunning: Bool
    let isPaused: Bool
    let color: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let clamped = min(1, max(0, progress))
        let showArc = isRunning || isPaused || clamped > 0.005
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.11), lineWidth: 2.8)
                if showArc {
                    Circle()
                        .trim(from: 0, to: max(0.03, clamped))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Circle()
                    .fill(isRunning ? color.opacity(hover ? 0.28 : 0.20) : color)
                    .frame(width: 35, height: 35)
                    .shadow(color: isRunning ? .clear : color.opacity(0.32), radius: 7, x: 0, y: 2)

                Image(systemName: isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(
                        isRunning
                            ? color
                            : (isPaused ? Color(hex: 0x111215) : Color.white)
                    )
                    .offset(x: isRunning ? 0 : 1)
            }
            .frame(width: 46, height: 46)
            .scaleEffect(hover ? 1.04 : 1.0)
            .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.15), value: hover)
        .animation(.linear(duration: 0.2), value: progress)
        .onHover { hover = $0 }
        .help("开始 / 暂停（空格）")
    }
}

/// 极简无框幽灵图标按钮（常态纯净无圆圈噪音，悬停浮现柔光底圆）
private struct IslandGhostIconButton: View {
    let icon: String
    let size: CGFloat
    let iconSize: CGFloat
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(hover ? 0.95 : 0.52))
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(Color.white.opacity(hover ? 0.11 : 0))
                )
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.14), value: hover)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// 一体式阶段切换标签
private struct IslandPhaseTab: View {
    let title: String
    let isSelected: Bool
    let dotColor: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isSelected {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(
                        isSelected
                            ? IslandPalette.ink
                            : Color.white.opacity(hover ? 0.80 : 0.46)
                    )
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(isSelected ? IslandPalette.activeFill : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: hover)
        .onHover { hover = $0 }
    }
}

/// 当前任务完成勾选圆钮（悬停高亮预览对勾）
private struct IslandCheckButton: View {
    let accent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(hover ? accent.opacity(0.18) : Color.clear)
                Circle()
                    .strokeBorder(hover ? accent : Color.white.opacity(0.38), lineWidth: 1.35)
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(hover ? accent : Color.white.opacity(0.35))
                    .opacity(hover ? 1 : 0.55)
            }
            .frame(width: 18, height: 18)
            .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.14), value: hover)
        .onHover { hover = $0 }
        .help("将当前任务标记为已完成")
    }
}

/// 底栏无框任务切换按钮（常态融入面板无多余灰框，悬停平滑浮现胶囊底色）
private struct IslandTaskSelectorButton: View {
    let currentTask: TaskItem?
    let hasUnfinished: Bool
    let isExpanded: Bool
    let accent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5.5) {
                if let cur = currentTask {
                    if cur.isTop3 {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(accent)
                    }
                    Text(cur.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text("\(cur.done)/\(cur.estimate)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(IslandPalette.muted)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(accent.opacity(0.88))
                    Text(hasUnfinished ? "选择专注任务…" : "新建今日待办…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IslandPalette.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity((hover || isExpanded) ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: hover)
        .onHover { hover = $0 }
        .help("点击切换任务或快速新建待办")
    }
}

/// 极简内外打断微胶囊（0 次时静默收敛不抢视线；有记录时点亮强调色，点击数字可撤销）
private struct IslandInterruptPill: View {
    let label: String
    let count: Int
    let accent: Color
    let help: String
    let onLog: () -> Void
    let onUndo: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onLog) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        count > 0
                            ? IslandPalette.ink
                            : Color.white.opacity(hover ? 0.90 : 0.48)
                    )
                    .padding(.leading, 7.5)
                    .padding(.trailing, count > 0 ? 3.5 : 7.5)
                    .frame(height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help(help)

            if count > 0 {
                Button(action: onUndo) {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(accent.opacity(0.20)))
                        .padding(.trailing, 3.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help("点击数字撤销 1 次误记打断")
            }
        }
        .background(
            Capsule()
                .fill(
                    count > 0
                        ? accent.opacity(0.12)
                        : Color.white.opacity(hover ? 0.10 : 0.055)
                )
        )
        .animation(.easeOut(duration: 0.14), value: hover)
        .onHover { hover = $0 }
    }
}

/// 展开任务抽屉内的单行任务项
private struct IslandTaskRow: View {
    let task: TaskItem
    let isCurrent: Bool
    let accent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6.5) {
                Circle()
                    .fill(isCurrent ? accent : Color.white.opacity(0.22))
                    .frame(width: 5.5, height: 5.5)

                if task.isTop3 {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(accent)
                }

                Text(task.title)
                    .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? IslandPalette.ink : Color.white.opacity(0.84))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let p = task.priority {
                    Text("P\(p)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(p <= 1 ? accent : IslandPalette.secondary)
                }

                Text("\(task.done)/\(task.estimate)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(IslandPalette.muted)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isCurrent
                            ? Color.white.opacity(0.11)
                            : Color.white.opacity(hover ? 0.065 : 0)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
    }
}
