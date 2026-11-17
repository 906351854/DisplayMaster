import AppKit
import CoreGraphics

/// 屏幕圆角的诊断：`--corners` / `--corner-scenarios`
///
/// 这个功能的失败形态都很「安静」：圆角没出现、只出现了三个、位置偏了半个角、
/// 半径算出了一个荒唐的数 —— 用户看到的只是「不好看」，没人会去翻日志。
/// 所以留两条命令：
///
///   - `--corners`：一眼看清开关、档位、每块屏实际用的半径；
///   - `--corner-scenarios`：几何计算是纯函数，用构造用例把它钉住
///     （三条夹取边界 + 四角坐标 + 副屏偏移），不碰硬件，任何时候都能复跑。
///
/// ⚠️ `--corners --on` 改的是**持久化设置**，但诊断进程自己跑完就退，所以当场看不到效果。
/// 要看效果得让菜单栏实例重读设置：`--corners --on` 之后重启应用即可。

func runCorners() {
    _ = NSApplication.shared
    let corners = ScreenCorners.shared
    let args = CommandLine.arguments

    var changed = false
    if args.contains("--on") { corners.isEnabled = true; changed = true }
    if args.contains("--off") { corners.isEnabled = false; changed = true }
    for a in args where a.hasPrefix("--preset=") {
        let name = String(a.dropFirst("--preset=".count))
        let table = ["small": ScreenCorners.scaleSmall,
                     "standard": ScreenCorners.defaultScale,
                     "large": ScreenCorners.scaleLarge]
        if let v = table[name] { corners.scale = v; changed = true }
    }
    for a in args where a.hasPrefix("--shape=") {
        let name = String(a.dropFirst("--shape=".count))
        if let s = CornerShape(rawValue: name) { corners.shape = s; changed = true }
    }

    print("=== 屏幕圆角 · 状态 ===")
    print("开关         : " + (corners.isEnabled ? "已打开" : "已关闭"))
    print("档位         : " + corners.sizeLabel()
          + String(format: "（半径 = 屏宽 × %.2f%%）", corners.scale * 100))
    print("形状         : " + corners.shape.title
          + String(format: "（超椭圆指数 n = %.1f，圆弧为 2.0）", corners.shape.exponent))
    print("当前实际     : " + corners.describe())
    print("")
    print("每块屏会用的半径：")
    for s in NSScreen.screens {
        let r = corners.radius(for: s)
        print("  · \(s.localizedName)  \(Int(s.frame.width))×\(Int(s.frame.height))pt"
              + String(format: "  →  半径 %.1fpt", r)
              + "   （占屏宽 " + String(format: "%.2f%%", r / s.frame.width * 100) + "）")
    }
    if changed {
        print("")
        print("⚠️  设置已保存，但**重启应用后才会生效**（诊断进程跑完就退，看不到窗口）。")
    }
    exit(0)
}

/// 几何纯函数用例。
///
/// 钉的是三处最容易写错的地方：
///   1. 半径的三条夹取（下限 / 上限 / 短边）—— 任一写反都只表现为「圆角大小不对」；
///   2. 四个角各自的 x / y —— 写反就是「三个角对、一个角歪」；
///   3. 副屏的坐标系偏移 —— 全局原点在主屏左下，副屏的 x 不是从 0 开始。
func runCornerScenarios() {
    print("=== 屏幕圆角 · 几何用例（纯函数，不接触显示器）===")
    var pass = 0
    var total = 0

    func check(_ name: String, _ got: String, _ want: String) {
        total += 1
        let ok = got == want
        if ok { pass += 1 }
        print("\(ok ? "✓" : "✗") \(name)  →  \(got)" + (ok ? "" : "   (期望 \(want))"))
    }

    func checkRadius(_ name: String, w: CGFloat, h: CGFloat, scale: Double, want: CGFloat) {
        total += 1
        let got = ScreenCorners.radius(width: w, height: h, scale: scale)
        let ok = abs(got - want) < 0.01
        if ok { pass += 1 }
        print("\(ok ? "✓" : "✗") \(name)  →  \(String(format: "%.2f", got))pt"
              + (ok ? "" : "   (期望 \(String(format: "%.2f", want))pt)"))
    }

    func checkPixel(_ name: String, _ v: CGFloat, _ scale: CGFloat, _ want: CGFloat) {
        total += 1
        let got = ScreenCorners.pixelAligned(v, scale: scale)
        let ok = abs(got - want) < 0.001
        if ok { pass += 1 }
        print("\(ok ? "✓" : "✗") \(name)  →  \(String(format: "%.2f", got))pt"
              + (ok ? "" : "   (期望 \(String(format: "%.2f", want))pt)"))
    }

    print("\n--- 半径：按屏宽取比例 ---")
    checkRadius("2880×1620 · 标准档（本机 Mi Monitor）", w: 2880, h: 1620, scale: 0.0135, want: 38.88)
    checkRadius("1512×982 · 标准档（14 寸 MacBook Pro 的比例来源）",
                w: 1512, h: 982, scale: 0.0135, want: 20.412)
    checkRadius("1920×1080 · 标准档", w: 1920, h: 1080, scale: 0.0135, want: 25.92)
    checkRadius("3840×2160 · 大档", w: 3840, h: 2160, scale: 0.019, want: 72.96)

    print("\n--- 半径：三条夹取边界 ---")
    checkRadius("小屏 + 小档 → 撞下限 10pt", w: 800, h: 600, scale: 0.0095, want: 10)
    checkRadius("4K + 夸张比例 → 撞上限 120pt", w: 3840, h: 2160, scale: 0.05, want: 120)
    checkRadius("扁平屏（1000×400）→ 被短边夹住", w: 1000, h: 400, scale: 0.1, want: 88)
    checkRadius("竖屏 1620×2880 → 按宽度算，短边不介入", w: 1620, h: 2880, scale: 0.0135, want: 21.87)

    print("\n--- 四角位置：主屏 ---")
    let main = NSRect(x: 0, y: 0, width: 2880, height: 1620)
    check("左上", fmtRect(ScreenCorners.rect(for: .topLeft, in: main, radius: 40)),
          "(0.0, 1580.0, 40.0, 40.0)")
    check("右上", fmtRect(ScreenCorners.rect(for: .topRight, in: main, radius: 40)),
          "(2840.0, 1580.0, 40.0, 40.0)")
    check("左下", fmtRect(ScreenCorners.rect(for: .bottomLeft, in: main, radius: 40)),
          "(0.0, 0.0, 40.0, 40.0)")
    check("右下", fmtRect(ScreenCorners.rect(for: .bottomRight, in: main, radius: 40)),
          "(2840.0, 0.0, 40.0, 40.0)")

    print("\n--- 四角位置：副屏（全局原点在主屏左下，副屏 x 不从 0 开始）---")
    let side = NSRect(x: 2880, y: 0, width: 1920, height: 1080)
    check("副屏左上", fmtRect(ScreenCorners.rect(for: .topLeft, in: side, radius: 26)),
          "(2880.0, 1054.0, 26.0, 26.0)")
    check("副屏右下", fmtRect(ScreenCorners.rect(for: .bottomRight, in: side, radius: 26)),
          "(4774.0, 0.0, 26.0, 26.0)")

    print("\n--- 像素对齐：贴边不能留缝（用户症状 =「屏幕边缘一条灰白细线」）---")
    // 半径若带小数，圆的边界落在物理像素中间，抗锯齿只盖住那一行的一部分。
    // 2x 屏上 38.88pt = 77.76px，实测边缘像素 (11,21,31)（≈40% 黑）；
    // 取整到 39pt 后变成 (0,0,0)。这不是观感问题，是能用像素值验的。
    checkPixel("38.88pt @2x → 39（本机：77.76px 落在像素中间）", 38.88, 2, 39)
    checkPixel("38.4pt @2x → 38.5（76.8px → 77px，仍取整像素）", 38.4, 2, 38.5)
    checkPixel("38.4pt @1x → 39（非 Retina 只有整点可用）", 38.4, 1, 39)
    checkPixel("39pt @2x → 39（已在网格上，不该被推动）", 39, 2, 39)
    checkPixel("20.412pt @2x（14 寸折算）→ 20.5", 20.412, 2, 20.5)
    checkPixel("25.92pt @2x（1080p 标准档）→ 26", 25.92, 2, 26)

    total += 1
    let q = ScreenCorners.outwardAligned(
        NSRect(x: 0, y: 1581.12, width: 38.88, height: 38.88), scale: 2)
    let qOK = fmtRect(q) == "(0.0, 1581.0, 39.0, 39.0)"
    if qOK { pass += 1 }
    print("\(qOK ? "✓" : "✗") 矩形向外对齐（只许大、不许小）  →  \(fmtRect(q))"
          + (qOK ? "" : "   (期望 (0.0, 1581.0, 39.0, 39.0))"))

    // 最贴近症状的一条：真实参数算出的四个角，每条边都必须落在整像素上。
    // 只要有一条不在网格上，那一行就会变淡 —— 而「三个角好、一个角有线」极其难查。
    let realR = ScreenCorners.pixelAligned(38.88, scale: 2)
    var offGrid: [String] = []
    for k in ScreenCornerKind.allCases {
        let w = ScreenCorners.outwardAligned(
            ScreenCorners.rect(for: k, in: main, radius: realR), scale: 2)
        for (nm, v) in [("minX", w.minX), ("minY", w.minY), ("maxX", w.maxX), ("maxY", w.maxY)]
        where abs(v * 2 - (v * 2).rounded()) > 1e-6 {
            offGrid.append("\(k).\(nm)=\(v)")
        }
    }
    total += 1
    let gridOK = offGrid.isEmpty
    if gridOK { pass += 1 }
    print("\(gridOK ? "✓" : "✗") 四角窗口的 16 条边全在物理像素上  →  "
          + (gridOK ? "全部对齐" : offGrid.joined(separator: ", "))
          + (gridOK ? "" : "   (期望 全部对齐)"))

    print("\n--- 曲线形状：切点处有没有「折」 ---")
    // 「生硬」不是主观形容词，它有数学定义：圆弧在切点处曲率从 0 **突跳**到 1/r，
    // 只是 C1 连续；超椭圆让它趋近 0 才是 C2。这组数用解析式算，与采样密度无关。
    func checkKappa(_ name: String, n: Double, want: CGFloat, tol: CGFloat) {
        total += 1
        let got = curveKappa(r: 39, n: n, y: 39 * 0.001) * 39   // 归一化成 κ·r
        let ok = abs(got - want) <= tol
        if ok { pass += 1 }
        print("\(ok ? "✓" : "✗") \(name)  →  κ·r = " + String(format: "%.4f", got)
              + (ok ? "" : "   (期望 " + String(format: "%.4f", want) + " ±\(tol))"))
    }
    func checkPeak(_ name: String, n: Double, want: CGFloat) {
        total += 1
        let got = curvePeakKappa(r: 39, n: n) * 39
        let ok = abs(got - want) < 0.01
        if ok { pass += 1 }
        print("\(ok ? "✓" : "✗") \(name)  →  κ·r = " + String(format: "%.4f", got)
              + (ok ? "" : "   (期望 " + String(format: "%.4f", want) + ")"))
    }

    checkKappa("圆弧 n=2.0 切点曲率 = 1/r（突跳，所以有折）", n: 2.0, want: 1.0, tol: 0.01)
    checkKappa("平滑 n=3.0 切点曲率 → 0（折消失）", n: 3.0, want: 0.0, tol: 0.01)
    checkKappa("连续曲率 n=4.5 切点曲率 → 0", n: 4.5, want: 0.0, tol: 0.01)
    checkPeak("圆弧 峰值曲率 = 1.00/r（整条弧曲率恒定）", n: 2.0, want: 1.000)
    checkPeak("平滑 峰值曲率 = 1.78/r（45° 处比圆更紧，但不夸张）", n: 3.0, want: 1.782)
    checkPeak("连续曲率 峰值曲率 = 2.89/r", n: 4.5, want: 2.887)

    // 换实现不能改观感：n=2 必须**逐点**等于 1.7.1 那条 `addArc` 圆弧，
    // 否则「选圆弧做对照」这件事本身就不成立。
    total += 1
    var maxDev: CGFloat = 0
    for p in ScreenCorners.curvePoints(radius: 39, exponent: 2.0) {
        let want = 39 - (39 * 39 - p.y * p.y).squareRoot()
        maxDev = max(maxDev, abs(p.x - want))
    }
    let arcSame = maxDev < 1e-9
    if arcSame { pass += 1 }
    print("\(arcSame ? "✓" : "✗") n=2 逐点等于圆弧（换实现不改观感）  →  "
          + "最大偏差 " + String(format: "%.1e", maxDev) + "pt"
          + (arcSame ? "" : "   (期望 < 1e-9)"))

    // 端点、单调、不越界、满足曲线方程 —— 四条一起过一遍，任何一条坏掉
    // 都表现为「角上有缝」或「角被啃掉一块」，而肉眼极难判断是哪一条。
    total += 1
    var curveBad: [String] = []
    for shape in CornerShape.allCases {
        let pts = ScreenCorners.curvePoints(radius: 39, exponent: shape.exponent)
        guard let first = pts.first, let last = pts.last else {
            curveBad.append("\(shape.rawValue):空"); continue
        }
        if abs(first.x) > 1e-9 || abs(first.y) > 1e-9 { curveBad.append("\(shape.rawValue):起点") }
        if abs(last.x - 39) > 1e-9 || abs(last.y - 39) > 1e-9 { curveBad.append("\(shape.rawValue):终点") }
        var prevX: CGFloat = -1
        let rn = pow(39.0, shape.exponent)
        for p in pts {
            if p.x < -1e-9 || p.x > 39 + 1e-9 || p.y < -1e-9 || p.y > 39 + 1e-9 {
                curveBad.append("\(shape.rawValue):越界"); break
            }
            if p.x < prevX - 1e-12 { curveBad.append("\(shape.rawValue):非单调"); break }
            prevX = p.x
            let lhs = pow(abs(Double(p.x) - 39), shape.exponent) + pow(Double(p.y), shape.exponent)
            if abs(lhs - rn) > 1e-6 { curveBad.append("\(shape.rawValue):不满足方程"); break }
        }
    }
    let curveOK = curveBad.isEmpty
    if curveOK { pass += 1 }
    print("\(curveOK ? "✓" : "✗") 三种形状：端点精确 + x 单调 + 不越界 + 满足曲线方程  →  "
          + (curveOK ? "全部通过" : curveBad.joined(separator: ", "))
          + (curveOK ? "" : "   (期望 全部通过)"))

    // 「更平滑」的代价是角更饱满（45° 处离角点更近）。这组数决定观感，
    // 调指数时最先要看的也是它。
    total += 1
    var depthParts: [String] = []
    var depths: [CGFloat] = []
    for shape in CornerShape.allCases {
        let pts = ScreenCorners.curvePoints(radius: 39, exponent: shape.exponent, segments: 512)
        let d = pts.map { p -> CGFloat in
            let dx = p.x, dy = 39 - p.y
            return (dx * dx + dy * dy).squareRoot()   // 到角点 (0, r) 的距离
        }.min() ?? 0
        depths.append(d)
        depthParts.append(shape.shortTitle + " " + String(format: "%.3f", d / 39) + "r")
    }
    let depthOK = abs(depths[0] / 39 - 0.4142) < 0.005
        && depths[0] > depths[1] && depths[1] > depths[2] && depths[2] > 0.2
    if depthOK { pass += 1 }
    print("\(depthOK ? "✓" : "✗") 45° 处离角点距离逐档变小（越平滑越饱满）  →  "
          + depthParts.joined(separator: " / ")
          + (depthOK ? "" : "   (期望 0.414r > 0.292r > 0.202r)"))

    print("\n--- 镜像关系（画的是同一个形状，靠镜像摆到另外三个角）---")
    check("左上不镜像", "\(ScreenCornerKind.topLeft.mirrorsX)/\(ScreenCornerKind.topLeft.mirrorsY)", "false/false")
    check("右上只镜像 x", "\(ScreenCornerKind.topRight.mirrorsX)/\(ScreenCornerKind.topRight.mirrorsY)", "true/false")
    check("左下只镜像 y", "\(ScreenCornerKind.bottomLeft.mirrorsX)/\(ScreenCornerKind.bottomLeft.mirrorsY)", "false/true")
    check("右下两个都镜像", "\(ScreenCornerKind.bottomRight.mirrorsX)/\(ScreenCornerKind.bottomRight.mirrorsY)", "true/true")

    print("\n通过 \(pass)/\(total)")
    if pass != total { exit(1) }
    exit(0)
}

private func fmtRect(_ r: NSRect) -> String {
    String(format: "(%.1f, %.1f, %.1f, %.1f)", r.minX, r.minY, r.width, r.height)
}

/// 曲线 `x(y) = r - (r^n - y^n)^(1/n)` 在参数 `y` 处的曲率。
///
/// 直接对解析式做中心差分，不经过采样点 —— 采样密度会改变数值曲率，
/// 而这里要断的是「形状本身有没有折」，必须与 96 段这个实现细节解耦。
private func curveKappa(r: CGFloat, n: Double, y: CGFloat) -> CGFloat {
    let rD = Double(r), yD = Double(y)
    let rn = pow(rD, n)
    func x(_ t: Double) -> Double { rD - pow(max(rn - pow(t, n), 0), 1.0 / n) }

    let h = rD * 1e-5
    let lo = max(0, yD - h), hi = min(rD, yD + h)
    let d1 = (x(hi) - x(lo)) / (hi - lo)
    let d2 = (x(hi) - 2 * x(yD) + x(lo)) / (h * h)
    return CGFloat(abs(d2) / pow(1 + d1 * d1, 1.5))
}

/// 曲线上最大的曲率。峰值出现在 45° 附近，用扫描代替解析求极值 —— 更直白，也不会错。
private func curvePeakKappa(r: CGFloat, n: Double, samples: Int = 2000) -> CGFloat {
    var peak: CGFloat = 0
    for i in 1..<samples {
        peak = max(peak, curveKappa(r: r, n: n, y: r * CGFloat(i) / CGFloat(samples)))
    }
    return peak
}

/// 端到端自测：`--corner-test`
///
/// 纯函数用例（`--corner-scenarios`）管几何算得对不对，这条管**别的东西**：
///   - 菜单项的选择器真的接在 `AppDelegate` 上（接错的话点下去毫无反应，且不报错）；
///   - `apply()` 真的把窗口摆到了算出来的位置上（算对了但没摆上去，纯函数看不出来）；
///   - 换档 / 关掉都会立刻重建或清空；
///   - 旧版本没写过比例这个键（读出来是 0）会退回默认档，而不是「一点圆角都没有」。
///
/// 它会**真的建窗口**，所以开场先记下用户的设置、结束无条件还原 ——
/// 自测不能成为那个「把我的设置改了」的东西。
func runCornerTest() {
    _ = NSApplication.shared
    let corners = ScreenCorners.shared
    let savedEnabled = corners.isEnabled
    let savedScale = corners.scale
    let savedShape = corners.shape

    print("=== 屏幕圆角 · 端到端自测 ===")
    var pass = 0
    var total = 0
    func check(_ name: String, got: String, want: String) {
        total += 1
        let ok = got == want
        if ok { pass += 1 }
        print("\(ok ? "✓" : "✗") \(name)  →  \(got)" + (ok ? "" : "   (期望 \(want))"))
    }

    // 1. 接线
    let delegate = AppDelegate()
    check("「屏幕圆角」选择器已接上",
          got: delegate.responds(to: #selector(AppDelegate.toggleScreenCorners(_:))) ? "是" : "否",
          want: "是")
    check("「圆角大小」选择器已接上",
          got: delegate.responds(to: #selector(AppDelegate.setCornerScale(_:))) ? "是" : "否",
          want: "是")
    check("「圆角形状」选择器已接上",
          got: delegate.responds(to: #selector(AppDelegate.setCornerShape(_:))) ? "是" : "否",
          want: "是")

    // 形状键没写过时要退回默认档 —— 和「比例存成 0」是同一类静默失败：
    // 读不出来又不给默认值，用户会看到「开关开着，但形状设置项全是空白」。
    check("形状键没写过 → 退回默认档",
          got: ScreenCorners.shape(fromRaw: nil) == CornerShape.defaultShape ? "是" : "否",
          want: "是")
    check("形状键是脏值（旧版本留下的未知名字）→ 退回默认档",
          got: ScreenCorners.shape(fromRaw: "no-such-shape") == CornerShape.defaultShape ? "是" : "否",
          want: "是")
    check("形状键存了合法值 → 原样读回",
          got: ScreenCorners.shape(fromRaw: CornerShape.squircle.rawValue) == .squircle ? "是" : "否",
          want: "是")

    // 2. 升级兼容：键没写过（= 0）要退回默认档。
    //    只算不写 —— 往用户设置里塞一个 0 再改回来，中途崩了就等于把设置清了。
    check("比例存成 0 → 退回默认档（老用户升级上来不会「一点圆角都没有」）",
          got: abs(ScreenCorners.scale(fromRaw: 0) - ScreenCorners.defaultScale) < 1e-9 ? "是" : "否",
          want: "是")
    check("比例存成负数 → 同样退回默认档",
          got: abs(ScreenCorners.scale(fromRaw: -3) - ScreenCorners.defaultScale) < 1e-9 ? "是" : "否",
          want: "是")
    check("比例是合法值 → 原样读回",
          got: abs(ScreenCorners.scale(fromRaw: ScreenCorners.scaleSmall)
                   - ScreenCorners.scaleSmall) < 1e-12 ? "是" : "否",
          want: "是")

    // 3. 打开 → 每块屏 4 块窗，且位置与几何函数一致
    corners.isEnabled = true
    corners.scale = ScreenCorners.defaultScale
    corners.apply()
    let screens = NSScreen.screens
    check("打开后窗口数 = 屏数 × 4", got: "\(corners.liveWindowCount)", want: "\(screens.count * 4)")

    var expected: [NSRect] = []
    for s in screens {
        let r = corners.radius(for: s)
        for k in ScreenCornerKind.allCases {
            expected.append(ScreenCorners.rect(for: k, in: s.frame, radius: r))
        }
    }
    let actual = corners.liveWindowFrames
    var misplaced = 0
    for (i, e) in expected.enumerated() where i < actual.count {
        let a = actual[i]
        if abs(a.minX - e.minX) > 1 || abs(a.minY - e.minY) > 1
            || abs(a.width - e.width) > 1 || abs(a.height - e.height) > 1 {
            misplaced += 1
            print("     位置不符 #\(i): 实际 \(fmtRect(a))  期望 \(fmtRect(e))")
        }
    }
    check("每个窗口都摆在算出来的位置（容差 1pt）", got: "\(misplaced) 处不符", want: "0 处不符")

    // 4. 换档 → 立刻变大
    let smallR = corners.liveWindowFrames.first?.width ?? 0
    corners.scale = ScreenCorners.scaleLarge
    corners.apply()
    let largeR = corners.liveWindowFrames.first?.width ?? 0
    check("换「大」档后窗口变宽", got: largeR > smallR ? "是" : "否", want: "是")

    // 5. 换形状 → **必须重建窗口**（画法变了）。
    // 这条盯的是「形状忘了算进签名」：那时 apply() 会认为什么都没变而直接返回，
    // 用户点了菜单没反应，而窗口数、位置全都正常 —— 最难看出来的那类 bug。
    let genBefore = corners.buildGeneration
    corners.shape = .arc
    corners.apply()
    check("换形状后真的重建了窗口", got: "\(corners.buildGeneration - genBefore)", want: "1")
    let genAfterOnce = corners.buildGeneration
    corners.apply()
    check("同一形状再 apply 不重建（幂等，避免闪）",
          got: "\(corners.buildGeneration - genAfterOnce)", want: "0")

    // 6. 关掉 → 清空
    corners.isEnabled = false
    corners.apply()
    check("关闭后窗口数归零", got: "\(corners.liveWindowCount)", want: "0")

    // 还原用户原来的设置
    corners.isEnabled = savedEnabled
    corners.scale = savedScale
    corners.shape = savedShape
    corners.apply()
    print("\n（已还原原设置：开关=\(savedEnabled ? "开" : "关")"
          + "，档位=\(corners.sizeLabel())，形状=\(corners.shape.shortTitle)）")

    print("通过 \(pass)/\(total)")
    if pass != total { exit(1) }
    exit(0)
}
