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
/// 那个「内侧角」（挨着屏幕中心的那一头）在 `(r, 0)`，圆角曲线就贴在那个角上。
/// 其余三个角统一按左上角的形状画，再靠镜像变换摆过去。
final class CornerMaskView: NSView {
    let kind: ScreenCornerKind

    /// 曲线形状。**随窗口一起固化**，不在 `draw` 里去读单例设置 ——
    /// 否则改了设置却忘了重建窗口时，画面会「不变」，排查时看不出问题出在哪。
    let shape: CornerShape

    init(frame: NSRect, kind: ScreenCornerKind, shape: CornerShape) {
        self.kind = kind
        self.shape = shape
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
        guard r > 0 else { return }
        ctx.saveGState()
        ctx.translateBy(x: kind.mirrorsX ? bounds.width : 0,
                        y: kind.mirrorsY ? bounds.height : 0)
        ctx.scaleBy(x: kind.mirrorsX ? -1 : 1, y: kind.mirrorsY ? -1 : 1)

        // 方块 (0,0)-(r,r) 减去曲线外侧那部分，剩下的就是「圆角外侧」该涂黑的地方。
        //
        // 曲线按 (r,r) → (0,0) 的方向接上去，和 1.7.1 用 `addArc` 时的走向一致；
        // 换成折线是因为超椭圆没有初等参数形式，`addArc` 只能画圆。
        var pts = ScreenCorners.curvePoints(radius: r, exponent: shape.exponent)
        guard !pts.isEmpty else { ctx.restoreGState(); return }
        pts.reverse()

        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addLine(to: pts[0])
        for p in pts.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// 圆角曲线的形状 —— 决定「曲线与直边接上那一下」顺不顺。
///
/// **圆弧（`n = 2`）在切点处曲率从 0 突跳到 `1/r`。** 几何上只要求 C1 连续，
/// 而眼睛对这个突跳相当敏感：曲线贴着直边走到某一点，转向速率突然从 0 变成
/// 「每秒转 1/r 弧度」—— 看起来就是接合处有一道看不见的折（2026-11-17 用户
/// 反馈「圆角和直边的交合处有点生硬」，指的就是它）。
///
/// **超椭圆（`n > 2`）** 取 `|x - r|^n + |y|^n = r^n`，曲率在两端**趋近 0**，
/// 与直边 C2 连续，转向速率是渐变的。iOS 图标与灵动岛用的就是这一类
/// （设计师口中的 continuous corner / squircle）。
///
/// 代价是**峰值曲率变大** —— 曲线在 45° 处收得更紧。实测（`r` 归一化）：
///
/// | `n` | 切点曲率 | 峰值曲率 | 45° 处离角点 | 观感 |
/// |---|---|---|---|---|
/// | 2.0 | 1.00/r | 1.00/r | 0.414r | 圆，切点有折 |
/// | 3.0 | ≈0（0.002/r） | 1.78/r | 0.292r | 折没了，仍像圆角 |
/// | 4.5 | 0 | 2.89/r | 0.202r | 饱满，苹果图标那一路 |
///
/// ⚠️ 所以**不是越大越好**：`n` 过了 4 之后，长边上会有一段明显变平、到 45°
/// 再急转；半径调得小的时候会读成「切了个斜角」而不是圆角。
enum CornerShape: String, CaseIterable {
    /// 圆弧（`n = 2`）。1.7.0 / 1.7.1 的形状，留作对照。
    case arc
    /// 曲率在切点归零、形状变化最小的一档 —— 只把「折」抹掉，不改圆角的性格。
    case smooth
    /// 连续曲率、更饱满的角（苹果图标 / 灵动岛那一路）。
    case squircle

    /// 超椭圆指数。`2.0` 精确退化成圆，见 `ScreenCorners.curvePoints`。
    var exponent: Double {
        switch self {
        case .arc:      return 2.0
        case .smooth:   return 3.0
        case .squircle: return 4.5
        }
    }

    /// 菜单里的名字。括号里那句是给「不知道 squircle 是什么」的人看的 ——
    /// 他们更认「灵动岛」这个词。
    var title: String {
        switch self {
        case .arc:      return "圆弧（经典，交合处有折）"
        case .smooth:   return "平滑（折角消失）"
        case .squircle: return "连续曲率（灵动岛）"
        }
    }

    /// 菜单副标题 / 诊断用的短名。
    var shortTitle: String {
        switch self {
        case .arc:      return "圆弧"
        case .smooth:   return "平滑"
        case .squircle: return "连续曲率"
        }
    }

    /// 没设过时用哪一档。选 `smooth` 而不是 `squircle`：
    /// 用户报的是「交合处生硬」，`smooth` 精确解决这一件事，且几乎不改变
    /// 圆角本身的形状；`squircle` 是一次更大的风格改动，该由用户自己在菜单里选。
    static let defaultShape: CornerShape = .smooth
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
        get { Self.scale(fromRaw: Self.prefs.double(forKey: DefaultsKey.screenCornerScale)) }
        set { Self.prefs.set(newValue, forKey: DefaultsKey.screenCornerScale) }
    }

    /// 把存下来的比例解析成可用值。抽成纯函数有两个好处：用例可以直接钉住
    /// 「0 / 负数当没设过」，而不必**真的往用户设置里写一个 0**（写坏了要等下次
    /// 启动才发现，且从外面完全看不出是谁写的）。
    static func scale(fromRaw v: Double) -> Double {
        v > 0 ? v : defaultScale
    }

    /// 曲线形状（持久化）。键没写过时 `string(forKey:)` 返回 nil → 退回默认值，
    /// 和 `scale` 那个「0 当没设过」是同一类问题、同一种处理。
    var shape: CornerShape {
        get { Self.shape(fromRaw: Self.prefs.string(forKey: DefaultsKey.screenCornerShape)) }
        set { Self.prefs.set(newValue.rawValue, forKey: DefaultsKey.screenCornerShape) }
    }

    /// 把存下来的字符串解析回形状。抽成纯函数是为了能被用例直接钉住 ——
    /// 「键没写过 / 存进了一个当前版本不认识的形状」都会走到这里，
    /// 而这两种情况一旦返回错东西，用户看到的是「开关开着但形状设置一片空白」。
    static func shape(fromRaw raw: String?) -> CornerShape {
        guard let raw, let s = CornerShape(rawValue: raw) else { return .defaultShape }
        return s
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
    /// 上一次铺开时的「屏幕布局 + 半径 + 形状」快照。
    ///
    /// 用途是**幂等**：`didChangeScreenParameters` 在插拔、唤醒、改分辨率时都会响，
    /// 而同一次唤醒往往连响好几次。每次都拆了重建会闪，所以布局没变就直接返回。
    ///
    /// ⚠️ 形状必须算进签名。漏了它的话，菜单里换形状后 `apply()` 会认为
    /// 「什么都没变」而直接返回 —— 表现为**点了没反应**，且日志里一片安静。
    private var lastSignature = ""

    /// 诊断用：真正重建过几次窗口。
    ///
    /// 单独记一个计数是为了让「换设置 → 有没有真的重建」这件事可断，
    /// 而不是只看窗口数（重建前后都是 `屏数 × 4`，看不出发生过什么）。
    private(set) var buildGeneration = 0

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
        // 布局、半径、形状都没变就已经铺好了 —— 直接返回，别拆了重建（会闪）
        if sig == lastSignature, !windows.isEmpty { return }

        teardown()
        let shape = self.shape
        for screen in screens {
            let r = radius(for: screen)
            for kind in ScreenCornerKind.allCases {
                windows.append(makeWindow(kind: kind, in: screen, radius: r, shape: shape))
            }
        }
        lastSignature = sig
        buildGeneration += 1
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
        return "已打开 · " + (detail.isEmpty ? "当前没有屏幕" : detail)
            + " · " + shape.shortTitle + live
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

    /// 四分之一圆角曲线的采样点，从 `(0, 0)` 走到 `(r, r)`。
    ///
    /// 曲线是超椭圆 `|x - r|^n + |y|^n = r^n` 在 `[0, r]²` 里的那一段，解出
    /// `x(y) = r - (r^n - y^n)^(1/n)`：
    ///
    ///   · `n = 2` 逐点等于以 `(r, 0)` 为心、半径 `r` 的四分之一圆 ——
    ///     也就是 1.7.0 / 1.7.1 的形状（用同一份用例钉住，换实现不改观感）；
    ///   · `n > 2` 时两端曲率趋近 0，与直边 C2 连续 —— 切点处不再有折。
    ///
    /// 用折线而不是 `addArc`：`addArc` 只能画圆，超椭圆没有初等参数形式。
    /// 采样密度按「弦高误差 ≪ 1 个像素」取：96 段时最大弦高约
    /// `r·(θ/2)²/2`，`r` 取到上限 120pt @2x 也只有约 0.02px，
    /// 比抗锯齿本身的量级还小一个数量级。
    ///
    /// ⚠️ 端点由公式自然得出（`y=0` 时 `x=0`，`y=r` 时 `x=r`），没有额外夹；
    /// 浮点上 `(r^n)^(1/n)` 可能差最后一个 ulp，但那是皮米级，落在像素里看不出来。
    /// 用例里因此用容差比较，不要求逐位相等。
    static func curvePoints(radius r: CGFloat, exponent n: Double,
                            segments: Int = 96) -> [CGPoint] {
        guard r > 0, n > 0, segments > 1 else { return [] }
        let rn = pow(Double(r), n)
        var pts: [CGPoint] = []
        pts.reserveCapacity(segments + 1)
        for i in 0...segments {
            let y = Double(r) * Double(i) / Double(segments)
            let inner = max(rn - pow(y, n), 0)
            pts.append(CGPoint(x: r - CGFloat(pow(inner, 1.0 / n)), y: CGFloat(y)))
        }
        return pts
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
        return shape.rawValue + "#" + parts.joined(separator: "|")
    }

    // MARK: - 建窗

    private func makeWindow(kind: ScreenCornerKind, in screen: NSScreen,
                            radius r: CGFloat, shape: CornerShape) -> NSWindow {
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
                                       kind: kind, shape: shape)
        w.orderFrontRegardless()
        return w
    }
}
