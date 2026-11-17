import AppKit
import CoreGraphics

/// `--corner-render`：把**真实的** `CornerMaskView` 离屏渲染成 PNG，并报每个角的黑区占比。
///
/// 为什么需要它：这个功能唯一的交付标准是「看起来对不对」，而截图有两个绕不过去的限制——
///   · 机器锁屏时锁屏界面盖在所有窗口之上，截出来永远是「圆角没出现」（会误导成代码坏了）；
///   · 形状之间的差异只有一两个像素，肉眼比不出来，得并排放大。
/// 离屏渲染走的是**同一个 `draw(_:)`**，所以它能回答「路径到底画出来没有」，
/// 而且不受锁屏、Space、全屏应用影响。
///
/// 三项断言：
///   1. 四种形状（三个档 × 四个角）都真的画出了东西 —— 空图是这类改动最常见的失败；
///   2. 四个角黑区占比**完全相同** —— 画的是同一份形状经镜射摆过去，
///      有一个角不一样就说明某个镜像轴写反了（症状：三个角好、一个角歪）；
///   3. **贴边靠角的那一半必须实心** —— 这条盯的是 1.7.1 修过的「屏幕边缘一条灰白细线」：
///      半径带小数时边界落在像素中间，抗锯齿只盖住那一行的一部分，浅色壁纸透出来。
///      注意只在**靠角**那一段断言：曲线两端与屏幕边线相切，切点附近本就该渐隐。
///   4. **渲染面积 = 解析面积** —— 形状被写坏（指数 / 方向 / 端点）时面积一定跟着变。
func runCornerRender() {
    _ = NSApplication.shared

    /// 46pt @2x = 92px，两倍于本机内置屏的当前档位（23pt），方便看清曲线质量。
    let r: CGFloat = 46
    let scale = 2
    let outDir = "/tmp/corner-render"
    try? FileManager.default.createDirectory(atPath: outDir,
                                             withIntermediateDirectories: true)

    print("=== 屏幕圆角 · 离屏渲染（\(Int(r))pt @\(scale)x）===")

    var bad: [String] = []
    for shape in CornerShape.allCases {
        var tiles: [NSBitmapImageRep] = []
        var ratios: [CGFloat] = []

        for kind in ScreenCornerKind.allCases {
            let view = CornerMaskView(frame: NSRect(x: 0, y: 0, width: r, height: r),
                                      kind: kind, shape: shape)
            guard let rep = render(view, r: r, scale: scale) else {
                bad.append("\(shape.rawValue).\(kind):渲染失败")
                continue
            }
            tiles.append(rep)
            ratios.append(blackRatio(rep))

            // 3. 贴边：这两条盯的是 1.7.1 修过的「屏幕边缘一条灰白细线」
            if let hole = uncoveredEdge(rep, kind: kind) {
                bad.append("\(shape.rawValue).\(kind):\(hole)")
            }
        }

        let spread = (ratios.max() ?? 0) - (ratios.min() ?? 0)
        if spread > 0.002 { bad.append("\(shape.rawValue):四角面积不一致(\(spread))") }

        // 4. 渲染出来的面积必须等于解析值 —— 形状若被写坏（指数、方向、端点），
        //    面积一定跟着变，而肉眼只看到「角有点怪」。
        //    容差 8%：抗锯齿会吃掉边缘一圈，角越饱满（面积越小）相对损失越大。
        let want = theoreticalBlackRatio(shape.exponent)
        let got = ratios.first ?? 0
        if abs(got - want) > want * 0.08 {
            bad.append("\(shape.rawValue):面积 \(String(format: "%.4f", got)) 偏离理论 "
                       + String(format: "%.4f", want))
        }

        print("")
        print("\(shape.shortTitle)  n=\(shape.exponent)")
        print("  四个角黑区占比: " + ratios.map { String(format: "%.4f", $0) }.joined(separator: " / ")
              + "   极差 " + String(format: "%.5f", spread))
        print("  理论面积 " + String(format: "%.4f", want)
              + "，实渲染 " + String(format: "%.4f", got)
              + "（差 " + String(format: "%+.1f%%", (got / want - 1) * 100) + "，抗锯齿会吃掉一点）")
        print("  相对圆弧(0.2146): " + String(format: "%+.1f%%", got / 0.2146 * 100 - 100))

        if let png = montage(tiles, r: r, scale: scale),
           let data = png.representation(using: .png, properties: [:]) {
            let path = "\(outDir)/\(shape.rawValue).png"
            try? data.write(to: URL(fileURLWithPath: path))
            print("  已写出: \(path)")
        }
    }

    print("")
    if bad.isEmpty {
        print("✓ \(CornerShape.allCases.count) 种形状 × 4 个角：全部画出、四角面积一致、"
              + "贴边靠角处实心、面积与解析值吻合")
        print("  看图: open \(outDir)")
        exit(0)
    }
    print("✗ " + bad.joined(separator: ", "))
    exit(1)
}

/// 用**离屏位图上下文**直接调 `draw(_:)`。
///
/// ⚠️ 不能用 `bitmapImageRepForCachingDisplay`：它依赖视图已入窗且已布局，
/// 诊断进程里两者都没有，会得到一张全透明的图 —— 于是「画不出来」和「没画」
/// 看起来一模一样。
///
/// 底色是浅灰而不是透明：黑色圆角在透明底上看不出边界，而且一旦合成到别处，
/// 「透明」和「黑」会被下游的合成方式悄悄搞混（第一版就是这么被擦成空图的）。
private func render(_ view: CornerMaskView, r: CGFloat, scale: Int) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                     pixelsWide: Int(r) * scale,
                                     pixelsHigh: Int(r) * scale,
                                     bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = NSSize(width: r, height: r)      // 逻辑尺寸 → AppKit 据此放大到 @2x
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    NSColor(white: 0.72, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: r, height: r).fill()
    view.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// 完全不透明黑像素占全图的比例。
private func blackRatio(_ rep: NSBitmapImageRep) -> CGFloat {
    let w = rep.pixelsWide, h = rep.pixelsHigh
    var black = 0
    for y in 0..<h {
        for x in 0..<w {
            guard let c = rep.colorAt(x: x, y: y) else { continue }
            if c.alphaComponent > 0.5 && c.redComponent < 0.1
                && c.greenComponent < 0.1 && c.blueComponent < 0.1 {
                black += 1
            }
        }
    }
    return CGFloat(black) / CGFloat(w * h)
}

/// 贴边覆盖检查。返回问题描述，没问题返回 nil。
///
/// ⚠️ 两个必须按 `kind` 推导的方向，写死就会报出一堆假失败：
///   1. **黑区在哪个角** —— 镜像过的三个角，黑区不落在位图左上（第一次就栽在这）；
///   2. **哪两条边是屏幕边** —— 上两个角贴的是顶行，下两个角贴的是底行。
///
/// ⚠️ 也**不能要求整条边全黑**：曲线的两端与屏幕边线**相切**，越靠近切点覆盖率越低 ——
/// 最后半个点里黑区宽度从 `r` 掉到 0，这是正确的几何，不是缝。
/// 该断的是「靠角那一半必须实心」：那一半发灰才是 1.7.1 那个「整条边半透明」的病。
private func uncoveredEdge(_ rep: NSBitmapImageRep, kind: ScreenCornerKind) -> String? {
    let w = rep.pixelsWide, h = rep.pixelsHigh
    // NSBitmapImageRep.colorAt(x:y:) 的原点在**左上**
    let cornerX = kind.mirrorsX ? w - 1 : 0
    let cornerY = kind.mirrorsY ? h - 1 : 0
    let stepX = kind.mirrorsX ? -1 : 1
    let stepY = kind.mirrorsY ? -1 : 1

    let isBlack: (Int, Int) -> Bool = { x, y in
        guard let c = rep.colorAt(x: x, y: y) else { return false }
        return c.alphaComponent > 0.99 && c.redComponent < 0.06
            && c.greenComponent < 0.06 && c.blueComponent < 0.06
    }

    let reach = Int(Double(min(w, h)) * 0.45)
    for i in 0..<reach where !isBlack(cornerX + stepX * i, cornerY) {
        return "水平边靠角处 i=\(i) 不够黑"
    }
    for i in 0..<reach where !isBlack(cornerX, cornerY + stepY * i) {
        return "垂直边靠角处 i=\(i) 不够黑"
    }
    return nil
}

/// 黑区占整个 `r × r` 方块的理论比例 = `1 - ∫₀¹ (1-tⁿ)^(1/n) dt`。
///
/// 推导：黑区 = `{0≤y≤r, 0≤x≤x(y)}`，面积 `∫₀ʳ x(y) dy`，
/// 代 `y = rt` 得 `r²·[1 - ∫₀¹(1-tⁿ)^(1/n)dt]`，除以 `r²` 就是上面这个式子。
/// `n = 2` 时积分是 `π/4`，于是 0.2146 —— 与「方块减四分之一圆盘」一致，可作交叉验算。
private func theoreticalBlackRatio(_ n: Double) -> CGFloat {
    let steps = 20000
    var sum = 0.0
    for i in 0..<steps {
        let t = (Double(i) + 0.5) / Double(steps)
        sum += pow(max(1 - pow(t, n), 0), 1.0 / n)
    }
    return CGFloat(1 - sum / Double(steps))
}

/// 四个角横排，底部留一条放标签。
private func montage(_ reps: [NSBitmapImageRep], r: CGFloat, scale: Int) -> NSBitmapImageRep? {
    let pad = 12
    let cell = Int(r) * scale
    let labelH = 10
    let w = cell * reps.count + pad * (reps.count + 1)
    let h = cell + pad * 2 + labelH
    guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                     bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0),
          let ctx = NSGraphicsContext(bitmapImageRep: out) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    NSColor(white: 0.14, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    for (i, rep) in reps.enumerated() {
        // 每块都自带不透明底色，直接贴上去即可（由左上 → 右上 → 左下 → 右下排）
        rep.draw(in: NSRect(x: pad + i * (cell + pad), y: pad,
                            width: cell, height: cell))
    }
    NSGraphicsContext.restoreGraphicsState()
    return out
}
