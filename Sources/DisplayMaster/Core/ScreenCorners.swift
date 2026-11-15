import AppKit
import CoreGraphics

// MARK: - 屏幕圆角（MacBook Pro 同款）

/// 一块屏的四个角。
///
/// 只要 `CaseIterable` —— 判定和摆放都靠「镜像」推导，不给每个角单独写一套坐标，
/// 否则四份几乎相同的代码里迟早有一份把 x / y 写反，而症状是「三个角对、
/// 一个角歪」，肉眼很难对上号。
enum ScreenCornerKind: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    /// 这块角的形状是否需要左右 / 上下镜像（从「左上角」推导出来）
    var mirrorsX: Bool { self == .topRight || self == .bottomRight }
    var mirrorsY: Bool { self == .bottomLeft || self == .bottomRight }
}

/// 单块屏的一个角：一块 `r × r` 的透明小窗，只在**圆角之外**那块区域涂黑。
///
/// 为什么不用「整屏盖一层带 mask 的窗口」：
/// 整屏窗口会进入窗口列表并参与合成，分辨率一变就要重算整张 mask，
/// 而且截图/录屏时整屏都被我们插了一脚。四个 `r × r` 的小窗总面积只有 `4r²`，
/// 每块只跟自己的角有关，换分辨率只需重摆位置。
///
/// ⚠️ 绘制坐标系：NSView 默认原点在**左下**、y 向上。所以「左上角」这块窗里，
/// 那个「内侧角」（挨着屏幕中心的那一头）在 `(r, 0)`，圆弧圆心就落在这里。
/// 其余三个角统一按左上角的形状画，再靠镜像变换摆过去。
final class CornerMaskView: NSView {
    let kind: ScreenCornerKind

    init(frame: NSRect, kind: ScreenCornerKind) {
        self.kind = kind
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("不从 nib 加载") }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // ⚠️ 半径取自 **bounds**，不是外面算出来的那个数。
        //
        // 窗口的实际尺寸会被系统 snap（请求 38.88 → 实际 39），若仍按 38.88 画，
        // 贴着屏幕边缘那 0.12pt 就是透明的 —— 肉眼是「屏幕边缘一条灰白细线」，
        // 角尖处还多一个小白点（2026-11-15 用户实拍反馈）。
        // 从 bounds 反推，路径与窗口边界永远严丝合缝：窗口贴到哪，黑就盖到哪。
        let r = min(bounds.width, bounds.height)
        ctx.saveGState()
        ctx.translateBy(x: kind.mirrorsX ? bounds.width : 0,
                        y: kind.mirrorsY ? bounds.height : 0)
        ctx.scaleBy(x: kind.mirrorsX ? -1 : 1, y: kind.mirrorsY ? -1 : 1)

        // 方块 (0,0)-(r,r) 减去以 (r,0) 为心、半径 r 的四分之一圆盘，
        // 剩下的就是「圆角外侧」那块该涂黑的地方。
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addLine(to: CGPoint(x: r, y: r))
        path.addArc(center: CGPoint(x: r, y: 0), radius: r,
                    startAngle: .pi / 2, endAngle: .pi, clockwise: false)
        path.closeSubpath()

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// 给每块在线屏幕的四个角盖上一层黑色圆角。
///
/// ## 它解决的观感问题
///
/// MacBook Pro 的面板四角是**物理圆角**，macOS 因此会相应内缩菜单栏和窗口。
/// 外接屏是方的，把窗口拖到角落时那一小块桌面会从窗口圆角和屏幕直角之间露出来，
/// 于是「系统里到处是圆角、就屏幕本身是直角」这个割裂始终在。
///
/// ## 为什么是「比例」而不是「固定点数」
///
/// 这个功能的目标是「**看起来像** MacBook Pro」，而「像」是比较出来的：
/// 14 / 16 寸 MacBook Pro 上，圆角半径约占屏宽的 **1.3%**。
/// 若写死 40pt，接到 1080p 的屏上会显得又钝又突兀，接到 6K 屏上又几乎看不见 ——
/// 同一份配置在不同屏幕上观感完全不同，那就不叫「同款」了。
final class ScreenCorners {

    static let shared = ScreenCorners()

    // MARK: - 参数

    /// 圆角半径 = 屏幕宽度 × 这个比例。默认值对位 MacBook Pro（约 1.3%）。
    static let defaultScale = 0.0135

    /// 三个档位，对应菜单里的「圆角大小」。
    static let scaleSmall = 0.0095
    static let scaleLarge = 0.019

    /// 下限：再小就退化成「切了个小斜角」，看不出是圆角。
    static let minRadius: CGFloat = 10
    /// 上限：防止在超宽屏上算出一个吃掉半屏的半径。
    static let maxRadius: CGFloat = 120

    private static let prefs = DisplayManager.prefs

    /// 开关（持久化）。
    var isEnabled: Bool {
        get { Self.prefs.bool(forKey: DefaultsKey.screenCorners) }
        set { Self.prefs.set(newValue, forKey: DefaultsKey.screenCorners) }
    }

    /// 半径比例（持久化）。旧版本没写过这个键时 `double(forKey:)` 返回 0，
    /// 所以 0 必须当成「没设过」退回默认值 —— 否则用户升级上来会看到**一点圆角都没有**，
    /// 而菜单里开关明明是开的。
    var scale: Double {
        get {
            let v = Self.prefs.double(forKey: DefaultsKey.screenCornerScale)
            return v > 0 ? v : Self.defaultScale
        }
        set { Self.prefs.set(newValue, forKey: DefaultsKey.screenCornerScale) }
    }

    /// 菜单里的三个档位。菜单构建和菜单动作共用这一份，避免两边各写一套数值。
    static let presets: [(title: String, scale: Double)] = [
        ("小", scaleSmall),
        ("标准（MacBook Pro）", defaultScale),
        ("大", scaleLarge),
    ]

    /// 当前档位的名字（菜单副标题 / 诊断用）。
    func sizeLabel() -> String {
        let s = scale
        for p in Self.presets where abs(s - p.scale) < 0.0005 {
            return p.title
        }
        return String(format: "%.1f%% 屏宽", s * 100)
    }

    // MARK: - 状态

    private var windows: [NSWindow] = []
    /// 上一次铺开时的「屏幕布局 + 半径」快照。
    ///
    /// 用途是**幂等**：`didChangeScreenParameters` 在插拔、唤醒、改分辨率时都会响，
    /// 而同一次唤醒往往连响好几次。每次都拆了重建会闪，所以布局没变就直接返回。
    private var lastSignature = ""

    private init() {}

    // MARK: - 对外

    /// 按当前设置铺一遍。关着的时候就只做清理。
    ///
    /// 幂等：可以随便重复调用（启动、显示配置变化、开关切换都走这一个入口）。
    func apply() {
        guard isEnabled else {
            teardown()
            lastSignature = ""
            return
        }
        let screens = NSScreen.screens
        let sig = signature(screens)
        // 布局和半径都没变就已经铺好了 —— 直接返回，别拆了重建（会闪）
        if sig == lastSignature, !windows.isEmpty { return }

        teardown()
        for screen in screens {
            let r = radius(for: screen)
            for kind in ScreenCornerKind.allCases {
                windows.append(makeWindow(kind: kind, in: screen, radius: r))
            }
        }
        lastSignature = sig
    }

    /// 拆掉全部圆角窗口。
    func teardown() {
        for w in windows { w.orderOut(nil) }
        windows.removeAll(keepingCapacity: true)
    }

    /// 诊断用：当前实际铺了多少块窗口（每块屏 4 块）。
    var liveWindowCount: Int { windows.count }

    /// 诊断用：这些窗口在屏幕坐标系里的真实 frame。
    ///
    /// 和 `rect(for:in:radius:)` 分开报，是为了区分「算错了」和「算对了但没摆上去」——
    /// 后者（窗口没 orderFront、被系统拒绝、重建时机不对）纯函数测不出来。
    var liveWindowFrames: [NSRect] { windows.map(\.frame) }

    /// 诊断用：一句话描述当前状态。
    ///
    /// ⚠️ 窗口数只对**菜单栏实例**有意义。诊断命令跑的是另一个进程，它从来不调 `apply()`，
    /// 所以那里永远是 0 块 —— 不能把它写成「没铺上」，否则每次排查都会被这句话带偏。
    func describe() -> String {
        guard isEnabled else { return "已关闭" }
        let screens = NSScreen.screens
        let detail = screens.map { s in
            "\(s.localizedName) \(String(format: "%.0f", radius(for: s)))pt"
        }.joined(separator: " / ")
        let live = windows.isEmpty ? "" : "（本进程已铺 \(windows.count) 块窗）"
        return "已打开 · " + (detail.isEmpty ? "当前没有屏幕" : detail) + live
    }

    // MARK: - 几何

    /// 一块屏应当用多大的半径。
    ///
    /// 除了按宽度取比例，还要按**较短边**再夹一道：横屏时没人会把半径配到接近半高，
    /// 但竖屏（旋转 90°）的宽度就是长边，不夹的话会算出一个夸张的值。
    ///
    /// 抽成纯函数（不接 `NSScreen`）是为了能被 `--corner-scenarios` 直接钉住 ——
    /// 夹取三条边界（下限 / 上限 / 短边）恰好是最容易写反的地方。
    static func radius(width w: CGFloat, height h: CGFloat, scale: Double) -> CGFloat {
        let raw = w * CGFloat(scale)
        let shortSide = min(w, h)
        return min(maxRadius, shortSide * 0.22, max(minRadius, raw))
    }

    func radius(for screen: NSScreen) -> CGFloat {
        let raw = Self.radius(width: screen.frame.width, height: screen.frame.height, scale: scale)
        return Self.pixelAligned(raw, scale: screen.backingScaleFactor)
    }

    /// 把长度对齐到**整物理像素**（向上取整：宁可大一点）。
    ///
    /// 🔴 这一行决定了「圆角贴不贴边」（2026-11-15 用户实拍反馈后定位）：
    /// 半径 38.88pt 在 2x 屏上是 77.76 个物理像素，圆的边界落在像素**中间**，
    /// 抗锯齿于是让贴着屏幕边缘那一行只覆盖约 40% —— 肉眼就是「屏幕边缘一条
    /// 灰白细线」，角尖处还多一个小白点。探针实测：r=38.88 时顶边像素是
    /// `(11,21,31)`，取整到 r=39 后变成 `(0,0,0)`；同一组窗口铺满纯黑时边缘也是
    /// `(0,0,0)`，证明窗口本身不羽化，问题只在分数半径。
    ///
    /// ⚠️ 别改成「四舍五入」到最近整数：38.4pt 在 2x 上是 76.8px → 77px = 38.5pt，
    /// 仍然不是整数点，某些屏幕位置又会落回半像素。一律向上取到像素网格才稳。
    static func pixelAligned(_ v: CGFloat, scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return v.rounded(.up) }
        return (v * scale).rounded(.up) / scale
    }

    /// 把矩形**向外**扩到物理像素网格上。
    ///
    /// 半径对齐之后四条边通常已经落在网格上；这一层是给「屏幕原点本身带小数」
    /// 的副屏兜底（缩放过的屏，`NSScreen.frame.minX` 可能是 0.5 之类）。
    /// 方向只能向外：多盖的那零点几像素落在屏幕外，看不见；少盖就是一条缝。
    static func outwardAligned(_ r: NSRect, scale: CGFloat) -> NSRect {
        guard scale > 0 else { return r }
        let x0 = (r.minX * scale).rounded(.down) / scale
        let y0 = (r.minY * scale).rounded(.down) / scale
        let x1 = (r.maxX * scale).rounded(.up) / scale
        let y1 = (r.maxY * scale).rounded(.up) / scale
        return NSRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 某个角的小窗在全局屏幕坐标系里的位置。
    ///
    /// 全局坐标原点在**主屏左下**、y 向上，所以「顶」对应 `frame.maxY`。
    ///
    /// 这是**请求**位置；真正建窗时会再经 `outwardAligned` 向外贴到像素网格上
    /// （可能会大出不到 1 个像素，那点落在屏幕外，看不见）。
    static func rect(for kind: ScreenCornerKind,
                     in frame: NSRect, radius r: CGFloat) -> NSRect {
        let x = (kind == .topLeft || kind == .bottomLeft) ? frame.minX : frame.maxX - r
        let y = (kind == .topLeft || kind == .topRight) ? frame.maxY - r : frame.minY
        return NSRect(x: x, y: y, width: r, height: r)
    }

    private func signature(_ screens: [NSScreen]) -> String {
        let parts = screens.map { s -> String in
            "\(s.frame.minX),\(s.frame.minY),\(s.frame.width),\(s.frame.height)@\(radius(for: s))"
        }
        return parts.joined(separator: "|")
    }

    // MARK: - 建窗

    private func makeWindow(kind: ScreenCornerKind,
                            in screen: NSScreen, radius r: CGFloat) -> NSWindow {
        let rect = Self.outwardAligned(Self.rect(for: kind, in: screen.frame, radius: r),
                                       scale: screen.backingScaleFactor)
        let w = NSWindow(contentRect: rect, styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true      // 单击穿透：角落里的东西还能点到
        w.isMovable = false
        w.isReleasedWhenClosed = false   // 我们自己在数组里持有，别让关闭时多释放一次
        w.animationBehavior = .none

        // ⚠️ 层级 25 是实测定下来的，不是随手取的（2026-11-15）：
        //   · 必须**高于**菜单栏（`.mainMenu` = 24）和 Dock（20）。低于它们的话，
        //     顶部两个角会被整条菜单栏盖住 —— 表现为「左右两侧有圆角，顶上没有」。
        //   · 不能图省事用 `.screenSaver`（1000）：那样连系统弹窗、锁屏、屏保都压在
        //     我们下面，而四块纯黑小方块没有任何理由比系统 UI 更高。
        //   · 25 的实测结果：能压在全屏应用之上（在 WorkBuddy 全屏态下验过），
        //     又不会盖住弹出菜单（`.popUpMenu` = 101）。
        w.level = .statusBar

        // 跨 Space 常驻：切桌面、应用全屏时圆角都该在。`ignoresCycle` 让它别出现在
        // Cmd+Tab 的窗口列表里 —— 它不是「一个窗口」，是一层装饰。
        w.collectionBehavior = [.canJoinAllSpaces, .stationary,
                                .ignoresCycle, .fullScreenAuxiliary]

        w.contentView = CornerMaskView(frame: NSRect(origin: .zero, size: rect.size),
                                       kind: kind)
        w.orderFrontRegardless()
        return w
    }
}
