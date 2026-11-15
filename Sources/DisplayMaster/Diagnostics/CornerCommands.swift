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

    print("=== 屏幕圆角 · 状态 ===")
    print("开关         : " + (corners.isEnabled ? "已打开" : "已关闭"))
    print("档位         : " + corners.sizeLabel()
          + String(format: "（半径 = 屏宽 × %.2f%%）", corners.scale * 100))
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

    // 2. 升级兼容：键没写过（= 0）要退回默认档
    corners.scale = 0
    check("比例存成 0 时退回默认档（老用户升级上来不会「一点圆角都没有」）",
          got: abs(corners.scale - ScreenCorners.defaultScale) < 1e-9 ? "是" : "否",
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

    // 5. 关掉 → 清空
    corners.isEnabled = false
    corners.apply()
    check("关闭后窗口数归零", got: "\(corners.liveWindowCount)", want: "0")

    // 还原用户原来的设置
    corners.isEnabled = savedEnabled
    corners.scale = savedScale
    corners.apply()
    print("\n（已还原原设置：开关=\(savedEnabled ? "开" : "关")，档位=\(corners.sizeLabel())）")

    print("通过 \(pass)/\(total)")
    if pass != total { exit(1) }
    exit(0)
}
