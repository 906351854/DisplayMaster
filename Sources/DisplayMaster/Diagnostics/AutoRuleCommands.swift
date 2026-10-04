import AppKit

// 自动关闭内置屏的规则诊断：默认只报告会做什么，加 --apply 才真的执行一次
// 用法: DisplayMaster --auto-test [--apply] [--on|--off]
func runAutoTest() {
    _ = NSApplication.shared
    let dm = DisplayManager.shared
    let apply = CommandLine.arguments.contains("--apply")

    print("=== \(AppInfo.name) 自动关闭内置屏 · 规则诊断 ===")

    if CommandLine.arguments.contains("--on") { dm.autoDisableBuiltinWhenExternal = true }
    if CommandLine.arguments.contains("--off") { dm.autoDisableBuiltinWhenExternal = false }
    DisplayManager.debugHideExternals = CommandLine.arguments.contains("--fake-no-external")

    print("开关         : \(dm.autoDisableBuiltinWhenExternal ? "已打开" : "未打开")")
    if DisplayManager.debugHideExternals {
        print("              ⚠︎ --fake-no-external 生效：外接屏一律当成占位屏，"
              + "模拟「拔线后只剩随航残影」")
    }
    let list = dm.displays()
    print("在线显示器   : \(list.count) 台")
    for d in list {
        print("   · \(d.isBuiltin ? "内置" : "外接")  \(d.name)  id=\(d.id)")
    }
    print("已关闭记录   : \(disabledLine())")
    print("记住的内屏   : " + (dm.knownBuiltinID.map { "id=\($0)" } ?? "（还没见过）"))
    let virtuals = dm.detectedVirtualDisplayIDs()
    print("虚拟屏排除   : " + (virtuals.isEmpty ? "无"
                                        : virtuals.map { "id=\($0)" }.joined(separator: ", ")))
    let phantoms = dm.detectedPhantomDisplays()
    print("占位屏排除   : " + (phantoms.isEmpty ? "无"
                                        : phantoms.map { "id=\($0.id)「\($0.name)」" }
                                            .joined(separator: ", ")))
    print("屏幕睡眠     : " + (dm.debugDisplaysAsleep() ? "是" : "否")
          + "    合盖: " + (dm.isLidClosed() ? "是" : "否"))
    // 这三行是救援分支的判据，必须一眼可见 —— 判定「为什么按住」「驳回得对不对」
    // 全看它们。读不到时判定会按「不救」处理（见 decide 里那段），
    // 而「判据坏了」和「屏幕真熄着」在没有这几行时长得一模一样。
    print("屏幕亮灭     : " + dm.describeScreenLight())
    print("空置时长     : " + (dm.screensEmptySince
          .map { "\(Int(Date().timeIntervalSince($0))) 秒" }
          ?? "（当前不是「一台屏都查不到」的状态）"))
    // 两道「先别动」的闸门分开打：它们按住的是不同的事，混成一行就分不清
    // 这次没救是因为「状态刚形成」还是「我们刚自己动过手」。
    print("反手保护     : " + (dm.reverseSettleRemainingSeconds()
          .map { $0 > 0 ? String(format: "还剩 %.1f 秒（窗口内不执行「关内屏」）", $0) : "窗口已过" }
          ?? "没由本应用打开过内屏（不设限）"))
    print("救援去抖     : " + (dm.rescueConfirmRemainingSeconds()
          .map { $0 > 0 ? String(format: "还剩 %.1f 秒（状态刚形成，先不提交救援）", $0) : "窗口已过（够了）" }
          ?? "当前不在「一台屏都查不到」的状态"))
    print("--- 在线显示器原始属性 ---")
    for id in dm.debugOnlineIDs() {
        let v = CGDisplayVendorNumber(id)
        let m = CGDisplayModelNumber(id)
        print("   id=\(id) vendor=\(v) \(DisplayManager.fourCCString(v))"
              + "  model=\(m) \(DisplayManager.fourCCString(m))"
              + "  判为虚拟屏=\(DisplayManager.isVirtualDisplay(id, nsName: nil, hasNSScreen: true))")
    }

    let memos = dm.debugModeMemos()
    print("记住的分辨率 : " + (memos.isEmpty ? "（还没有）"
          : memos.sorted { $0.key < $1.key }
              .map { "\($0.key) → \($0.value.text)" }.joined(separator: " · ")))
    let plan = dm.autoBuiltinPlan()
    let idText = plan.displayID.map { "\($0)" } ?? "-"
    switch plan.kind {
    case .idle:           print("规则判定     : 不动")
    case .disableBuiltin: print("规则判定     : 关闭 \(plan.displayName) (id=\(idText))")
    case .enableBuiltin:  print("规则判定     : 打开 \(plan.displayName) (id=\(idText))")
    }
    print("理由         : \(plan.reason)")
    if plan.kind == .enableBuiltin {
        print("救援候选     : " + (plan.candidateIDs.isEmpty ? "（空，救不回来）"
              : plan.candidateIDs.map { "id=\($0)" }.joined(separator: " → ")))
    }
    print("日志文件     : \(dm.ruleLogPath)")

    guard apply else {
        printRecentRuleLog(15)
        print("")
        print("（仅报告。要真的执行一次，加 --apply）")
        exit(0)
    }

    print("")
    print("执行 ...")
    let changed = dm.applyAutoBuiltinRule(force: true, source: "命令行 --apply")
    print("执行结果     : " + (changed ? "✓ 改动了显示配置" : "没有需要改动的地方"))
    for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
    print("执行后在线   : " + dm.displays().map { "\($0.name)(\($0.isBuiltin ? "内置" : "外接"))" }
                              .joined(separator: ", "))
    print("执行后记录   : \(disabledLine())")
    printRecentRuleLog(10)

    // 测试用：把刚关掉的内屏开回来，免得留下一块关着的屏幕没人管。
    // 用裸二进制跑的时候 defaults 与 .app 不共享，菜单里不会出现恢复入口，
    // 所以这一步是必需的。
    if CommandLine.arguments.contains("--restore"), let (id, rec) = dm.disabled.first(where: { $0.value.isBuiltin }) {
        print("")
        print("恢复：打开 \(rec.name) ...")
        print("           : " + (dm.setEnabled(id, true) ? "✓ 已恢复" : "✗ 恢复失败"))
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
        print("恢复后在线   : " + dm.displays().map { "\($0.name)" }.joined(separator: ", "))
        print("恢复后记录   : \(disabledLine())")
    }
    exit(0)
}

// 只打印自动规则的运行记录，不查询、不改动任何状态。
// 排查「拔了外接屏内屏没亮」时，这个的输出基本就能定论。
// 用法: DisplayMaster --auto-log [条数，默认 80]
func runAutoLog() {
    _ = NSApplication.shared
    let args = CommandLine.arguments
    var n = 80
    if let i = args.firstIndex(of: "--auto-log"), i + 1 < args.count, let v = Int(args[i + 1]) { n = v }
    printRecentRuleLog(n)
    exit(0)
}

// 自动规则的判定自测：用构造出来的场景把所有分支走一遍，完全不接触真实显示器
// 用法: DisplayMaster --auto-scenarios
func runAutoScenarios() {
    typealias Input = DisplayManager.AutoBuiltinInput
    typealias Kind = DisplayManager.AutoBuiltinPlan.Kind

    // 「拔掉外接屏要把内屏开回来」这条最要紧：写错的代价是用户面对一块黑屏。
    // 真机上没法随便插拔线，所以用构造场景把它钉住。
    let cases: [(name: String, input: Input, expect: Kind, expectID: CGDirectDisplayID?)] = [
        ("开关关闭 · 有外接屏 · 内屏在线",
         Input(switchOn: false, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        ("屏幕睡眠 · 有外接屏 · 内屏在线",
         Input(switchOn: true, asleep: true, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        ("接上 1 台外接屏 · 内屏在线",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .disableBuiltin, 1),

        ("接上 2 台外接屏 · 内屏在线",
         Input(switchOn: true, asleep: false, externalCount: 2,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .disableBuiltin, 1),

        ("有外接屏 · 内屏已经关了（不该重复操作）",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        ("拔掉外接屏 · 内屏被本应用关着（必须开回来）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .enableBuiltin, 1),

        ("拔掉外接屏 · 内屏一直开着",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        // 这条是 1.1.1 补的：关闭记录本身有可能丢了（用户手动开过一次内屏、
        // 系统重建过配置）。记录一没，旧逻辑就以为自己没关过、什么都不做，
        // 而用户面对的是一块黑屏 —— 所以必须能靠记住的内屏 id 兜住。
        ("拔掉外接屏 · 内屏不在线 · 关闭记录丢了（靠记住的内屏 id 兜底）",
         Input(switchOn: true, asleep: false, externalCount: 0, knownBuiltinIDs: [7],
               screenLit: .lit),
         .enableBuiltin, 7),

        // 屏幕睡眠时不开内屏，用户就真的什么都看不到。黑屏优先于「不打扰」。
        ("拔掉外接屏 · 内屏不在线 · 屏幕正在睡眠（照样救）",
         Input(switchOn: true, asleep: true, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .enableBuiltin, 1),

        ("拔掉外接屏 · 内屏不在线 · 连内屏 id 都拿不到（只能交给系统）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               screenLit: .lit),
         .idle, nil),

        // 1.4.1：上面那条「拔掉外接屏就把内屏开回来」之所以整晚没生效，
        // 是因为外接屏数量算成了 1 —— 那块「屏」是随航断掉之后的残影。
        // 判定本身没问题，问题在喂给它的输入；这里把「喂对了」这个前提钉住。
        ("拔掉外接屏 · 只有随航残影在线（残影不计入外接屏 → 照样救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .enableBuiltin, 1),

        // ---- 1.4.1：救援不再受开关限制，以及一条必须守住的边界 ----
        // 开关关着的人同样会黑屏：外接屏插着的时候手动关掉内屏是允许的
        // （那会儿还有外接屏可看），拔了线就一块屏不剩。旧代码在这一格只
        // 回一句「开关没打开」，然后就什么都不做。
        ("开关关着 · 拔掉外接屏 · 内屏被关着（照样必须救）",
         Input(switchOn: false, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .enableBuiltin, 1),

        ("开关关着 · 有外接屏 · 内屏在线（尊重开关，不动）",
         Input(switchOn: false, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        // 这条是防「亲手造黑屏」的回归：没有外接屏时**绝不能**走到关内屏那一支。
        // 救援分支必须在「内屏在线」时就返回，而不是往下掉。
        ("没有外接屏 · 内屏在线（绝不能反过来把内屏关掉）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        // ---- 1.4.1：合盖不是故障 ----
        // 合盖之后 macOS 会把内屏从显示配置里摘掉（clamshell），得到的正是
        // 「内屏不在线」这个状态 —— 和「内屏被关掉了」长得一模一样。
        // 但合盖时内屏本来就不会亮（面板不亮），去开它没有任何收益，
        // 而 setEnabled 会先声明一次用户活动把屏幕叫醒：电脑装包里的时候
        // 每 10 秒来一次，就是白白发热。开盖会触发配置变化，那时再救不迟。
        ("合盖 · 没有外接屏 · 内屏不在线（clamshell 正常状态，别去惊动它）",
         Input(switchOn: true, asleep: false, lidClosed: true, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        ("合盖 · 没有外接屏 · 内屏不在线 · 开关也没开（同样不动）",
         Input(switchOn: false, asleep: false, lidClosed: true, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        // 合盖时不做救援，但**开盖之后必须立刻救**（这是上面那条的配套保证）
        ("合盖 + 没有外接屏 · 开盖之后（同样的状态，救）",
         Input(switchOn: true, asleep: false, lidClosed: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit),
         .enableBuiltin, 1),

        // 合盖时若内屏仍在位，一样什么都不用做
        ("合盖 · 没有外接屏 · 内屏在线（不动）",
         Input(switchOn: true, asleep: false, lidClosed: true, externalCount: 0,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         .idle, nil),

        // ---- 1.5.3：改用「屏幕亮没亮」判定（powerd 的 "…display is on" 断言）----
        // 1.5.2 的「空置够久就认账」已被实测证伪并删除：门槛一共触发 3 次，3 次全是
        // 误点亮（显示器正在入睡被当成拔线），救对 0 次。2026-09-28 22:36:19 那次
        // 「已空置 628 秒」—— 任何时长门槛都拦不住，因为**时间区分不了这两种状态**
        // （都是「在线列表为空」），只有「屏幕亮没亮」能分。所以时长不再参与判定，
        // 只剩一条：**亮着才救**。
        ("屏幕熄着 · 一台屏都查不到（入睡中，救了只会平白点亮它）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 300, screenLit: .dark),
         .idle, nil),

        // 下面三条是「时长门槛已删」的回归。旧逻辑里它们都会因为「空置够久」而放行救援，
        // 而那一次放行正是 2026-09-28 半夜被平白点亮的原因：屏幕熄着就是熄着，
        // 空 3 秒和空 628 秒没有区别。
        ("屏幕熄着 · 已空 25 秒（旧门槛会放行 —— 现在照样不救）",
         Input(switchOn: true, asleep: true, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 25, screenLit: .dark),
         .idle, nil),

        ("屏幕熄着 · 已空 628 秒（09-28 那次误点亮的现场：再久也不救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 628, screenLit: .dark),
         .idle, nil),

        ("屏幕熄着 · 未提供空置时长（时长与判定无关，照样不救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: nil, screenLit: .dark),
         .idle, nil),

        // 这一条是 1.5.3 的净收益：真黑屏不再需要干等 20 秒（旧门槛）。
        // 2026-10-04 又补了一道**很短**的去抖，见 BuiltinRestoreTiming.rescueConfirmDelay：
        // 观测到「列表为空 + 屏幕亮着」不等于立刻动手 —— 这个观测还有一个成因是过渡态
        // （系统正在唤醒、外接屏还在重协商 DP），那时提交配置会插进系统的重建过程。
        ("屏幕亮着 · 刚冒出来 0 秒（别抢在系统前面，按住）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 0, screenLit: .lit),
         .idle, nil),

        // 10-04 17:54 的现场：系统唤醒后 2 秒，列表为空、屏幕亮着，
        // 当时我们就在这一刻提交了一次显示配置。这份输入必须被按住。
        ("屏幕亮着 · 空了 2 秒（10-04 唤醒现场：按住，别插进系统的重建过程）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 2, screenLit: .lit),
         .idle, nil),

        // 边界：去抖是「小于」而不是「小于等于」。正好卡在 3.0 秒上就放行 ——
        // 多按住一轮没有收益，只会让真黑屏的人多黑几秒。
        ("屏幕亮着 · 正好空了 3.0 秒（= 去抖窗口，放行去救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 3.0, screenLit: .lit),
         .enableBuiltin, 1),

        ("屏幕亮着 · 已空 25 秒（状态稳住了，救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 25, screenLit: .lit),
         .enableBuiltin, 1),

        // ---- 2026-09-29：读不到时到底救不救 ----
        // 三条落点必须一致：读不到 = **不救**，而且不拿时长去猜（猜的那条路已被证伪）。
        // 选「宁可漏救」的理由是两个方向的代价不对等 —— 误救立刻可见（半夜亮屏，
        // 还能引发开关振荡，见下面反手保护那组），漏救可自愈（用户一动鼠标屏幕就亮，
        // 那次显示配置变化会把我们叫醒重新评估，而那时判据通常也恢复可读了）。
        ("屏幕状态读不到 · 才空 3 秒（不救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 3, screenLit: .unreadable("测试：模拟读断言失败")),
         .idle, nil),

        ("屏幕状态读不到 · 已空 25 秒（旧兜底会放行 —— 现在也绝不猜）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 25, screenLit: .unreadable("测试：模拟读断言失败")),
         .idle, nil),

        ("屏幕状态读不到 · 已空 628 秒（09-28 的现场：再久也不猜）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 628, screenLit: .unreadable("测试：模拟读断言失败")),
         .idle, nil),

        // ---- 2026-09-29：反手保护（我们自己那次写入引起的开关振荡）----
        // 09-28 22:36:19~23 实机抓到四秒内写了四次：开内屏 → 外接屏的 DP 链路跟着
        // 恢复上线 → 规则「有外接屏了就关内屏」立刻关掉 → 外接屏又掉线 → 判成黑屏
        // → 再开 → 又关。用户看到的是两块屏一起闪。
        // 只保护「关」这一个方向：开内屏是救命的，一秒都不能等。
        ("刚开回内屏 1 秒 · 有外接屏（别反手关掉它，先按住）",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit, sinceBuiltinEnable: 1),
         .idle, nil),

        // 边界：窗口是「小于」而不是「小于等于」。正好卡在 4.0 秒上就该放行 ——
        // 多按住一轮没有收益，只会让内外两块屏多亮一会儿。
        ("刚开回内屏正好 4.0 秒（= 窗口，放行去关）",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit, sinceBuiltinEnable: 4.0),
         .disableBuiltin, 1),

        ("没开过内屏 · 有外接屏（反手保护与它无关，正常关）",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit, sinceBuiltinEnable: nil),
         .disableBuiltin, 1),

        // 硬承诺不受反手保护影响：刚开回来内屏又掉了（说明它是真需要开），照开不误。
        // 注意这份输入**没给空置时长**（= 没说这个状态空了多久）→ 去抖不因此按住。
        // 这是刻意选的方向：见 AutoBuiltinInput.screensEmptyFor 的说明 —— 去抖失灵只是
        // 退回今天的行为，而选「不知道就不救」的话，字段万一没传上，救援会永远不发生。
        ("刚开回内屏 1 秒 · 内屏又不在线（没给空置时长 → 去抖不按住，照救）",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screenLit: .lit, sinceBuiltinEnable: 1),
         .enableBuiltin, 1),
    ]

    print("=== 自动关闭内置屏 · 判定自测（构造场景，不接触真实显示器）===")
    var failed = 0
    for c in cases {
        let plan = DisplayManager.decide(c.input)
        let ok = plan.kind == c.expect && plan.displayID == c.expectID
        if !ok { failed += 1 }
        let kindText: String
        switch plan.kind {
        case .idle:           kindText = "不动"
        case .disableBuiltin: kindText = "关闭 \(plan.displayName)"
        case .enableBuiltin:  kindText = "打开 \(plan.displayName)"
        }
        print("\(ok ? "✓" : "✗") \(c.name)")
        print("      判定 \(kindText)  ——  \(plan.reason)")
    }
    // ---- 「先别动」标记 ----
    // 光看 kind 分不出「被闸门按住了」和「因为别的原因不动」—— 而这两者在调用方
    // 那里处置相反：按住的那一轮**不能**记成「已算过」，否则巡检会连跳 5 次（50 秒），
    // 这段时间里刚插上又拔线的用户就一直黑着。所以把标记本身也钉住。
    // 两道闸门（反手保护 / 救援去抖）共用这一个标记，各自的代表用例都在下面。
    let settleMarks: [(name: String, input: Input, expectDeferred: Bool)] = [
        ("刚开回内屏 1 秒 · 要关它 → 反手保护按住，且带标记",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit, sinceBuiltinEnable: 1), true),
        ("空了 1 秒 · 要救它 → 救援去抖按住，同样带标记",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 1, screenLit: .lit), true),
        ("空了 25 秒 · 要救它 → 状态已稳住，正常救援，不带标记",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏",
               screensEmptyFor: 25, screenLit: .lit), false),
        ("没开过内屏 · 要关它 → 正常关闭，不带标记",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏", screenLit: .lit), false),
        ("屏幕熄着 · 不救 → 是「熄着」而不是「被按住」，不带标记",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 1, builtinDisabledName: "内置屏", screenLit: .dark), false),
    ]
    print("")
    print("--- 「先别动」闸门标记 ---")
    for c in settleMarks {
        let plan = DisplayManager.decide(c.input)
        let ok = plan.deferredBySettle == c.expectDeferred
        if !ok { failed += 1 }
        print("\(ok ? "✓" : "✗") \(c.name)  →  deferredBySettle=\(plan.deferredBySettle)")
    }

    // ---- 虚拟屏识别 ----
    // 系统在「所有真实屏都不可用」时会造一台虚拟屏，它 CGDisplayIsBuiltin 返回 0。
    // 不认出来就会被当成「外接屏还接着」，规则干脆不触发，而用户面对的是黑屏。
    // 取值参照实测（macOS 26.6）：vendor/model = 0x756E6B6E / 0x76657274，即 'unkn'/'vert'。
    let vs: [(name: String, vendor: UInt32, model: UInt32, nsName: String?,
              hasScreen: Bool, expect: Bool)] = [
        // 这里用**实测到的原始整数**，不靠手写四字符码 —— 上一版把 'virt'
        // 误写成 'vert'，判据就静默失效了，而所有用手写常量的用例还是全绿。
        ("虚拟屏：实测原始整数 vendor=1970170734 model=1986622068（'unkn'/'virt'）",
         1970170734, 1986622068, "", true, true),
        ("虚拟屏：同上，但 NSScreen 里没有这条", 1970170734, 1986622068, nil, false, true),
        ("虚拟屏：model 换成 'vert' 也要认（兼容字串变化）", 1970170734, 1986359924, "", true, true),
        ("真实外接屏：Mi Monitor 实测 EDID 25001/10145", 25001, 10145, "Mi Monitor", true, false),
        ("真实内屏：实测 EDID 1552/41032", 1552, 41032, "Built-in Retina Display", true, false),
        ("没名字 + EDID 全 0（兜底判为虚拟屏）", 0, 0, "", true, true),
        ("没名字但有 EDID（真实屏，不算虚拟）", 1234, 5678, "", true, false),
        ("EDID 全 0 但有名字（真实屏，不算虚拟）", 0, 0, "某显示器", true, false),
    ]
    // ---- 救援候选 id ----
    // 救援能不能成，取决于这个列表：记录里那条最可信，排第一；历史 id 跟上补齐、去重。
    // 只要列表里有对的那个，哪怕它的位置靠后也能救回来（打开时按顺序挨个试）。
    let cands: [(name: String, input: Input, expect: [CGDirectDisplayID])] = [
        ("记录 + 历史都有：记录排第一，历史去重后跟上",
         Input(switchOn: true, asleep: false, externalCount: 0,
               builtinDisabledID: 3, knownBuiltinIDs: [1, 3, 7],
               screenLit: .lit),
         [3, 1, 7]),
        ("只有历史 id（关闭记录丢了）",
         Input(switchOn: true, asleep: false, externalCount: 0, knownBuiltinIDs: [1, 7],
               screenLit: .lit),
         [1, 7]),
        ("什么都没有 → 拿不到候补，只能交给系统",
         Input(switchOn: true, asleep: false, externalCount: 0,
               screenLit: .lit),
         []),
        ("有外接屏时不需要候选（关内屏的 id 就在眼前）",
         Input(switchOn: true, asleep: false, externalCount: 1,
               builtinOnlineID: 1, builtinOnlineName: "内置屏",
               screenLit: .lit),
         []),
    ]
    print("")
    print("--- 救援候选 id ---")
    for c in cands {
        let got = DisplayManager.decide(c.input).candidateIDs
        let ok = got == c.expect
        if !ok { failed += 1 }
        print("\(ok ? "✓" : "✗") \(c.name)  →  [" + got.map { String($0) }.joined(separator: ", ") + "]")
    }

    print("")
    print("--- 虚拟屏识别 ---")
    for c in vs {
        let got = DisplayManager.isVirtualDisplay(vendor: c.vendor, model: c.model,
                                                  nsName: c.nsName, hasNSScreen: c.hasScreen)
        let ok = got == c.expect
        if !ok { failed += 1 }
        print("\(ok ? "✓" : "✗") \(c.name)  →  \(got ? "判为虚拟屏" : "真实屏")")
    }

    // ---- 占位屏识别 ----
    // 1.4.1：随航 / 隔空播放断掉之后，系统会在在线列表里留下一条残影，
    // 它 CGDisplayIsBuiltin 返回 0、虚拟屏判据也认不出来，于是被当成「外接屏还接着」，
    // 规则整晚按 idle 处理，用户面对黑屏。这里把每一条判据都钉住。
    // 名字那一列用**实测到的原文**：zed 这台机器上 displayNames 里留下的就是「 (AirPlay)」
    // —— 注意开头的空格，设备名是空的。
    let ps: [(name: String, dispName: String, vendor: UInt32, model: UInt32,
              lw: Int, lh: Int, expect: Bool)] = [
        ("随航残影：名字实测为「 (AirPlay)」（设备名是空的）",
         " (AirPlay)", 0, 0, 1920, 1080, true),
        ("同上，但 EDID 读到了东西（名字就够判）",
         " (AirPlay)", 1234, 5678, 1920, 1080, true),
        ("随航全名 Sidecar Display (AirPlay)",
         "Sidecar Display (AirPlay)", 0, 0, 2732, 2048, true),
        ("中文名「隔空播放」",
         "隔空播放", 0, 0, 1920, 1080, true),
        ("没有名字的外接屏（连缓存都丢了）+ 读不到 EDID",
         "外接显示器 35", 0, 0, 1920, 1080, true),
        ("有 EDID 但报不出任何模式（渲染不出东西）",
         "某某牌显示器", 1234, 5678, 0, 0, true),
        ("真实外接屏：Mi Monitor 实测 EDID 25001/10145",
         "Mi Monitor", 25001, 10145, 2560, 1440, false),
        ("真实内屏：实测 EDID 1552/41032",
         "Built-in Retina Display", 1552, 41032, 1680, 1050, false),
    ]
    print("")
    print("--- 占位屏识别 ---")
    for c in ps {
        let got = DisplayManager.isPhantomDisplay(name: c.dispName, vendor: c.vendor,
                                                  model: c.model,
                                                  logicalWidth: c.lw, logicalHeight: c.lh)
        let ok = got == c.expect
        if !ok { failed += 1 }
        print("\(ok ? "✓" : "✗") \(c.name)  →  \(got ? "判为占位屏（不计入外接屏）" : "真实屏")")
    }

    // ---- 分辨率记忆（重连恢复）----
    // 插拔没法在命令行里模拟，判定核心照样抽成纯函数把每个分支钉住。
    // zed 的现场：外接屏切到非默认档 → 拔线 → 插回来，系统落在默认档 → 应该恢复。
    func memo(_ w: Int, _ h: Int, hidpi: Bool, hz: Double) -> DisplayManager.ModeMemo {
        DisplayManager.ModeMemo(width: w, height: h, hidpi: hidpi, refresh: hz)
    }
    let mms: [(name: String, seen: DisplayManager.ModeMemo?, saved: DisplayManager.ModeMemo?,
               current: DisplayManager.ModeMemo?, allowRestore: Bool,
               expect: DisplayManager.ModeMemoryAction)] = [
        ("重新上线 · 有记忆且不同（zed 的现场：重插回落到默认档） → 恢复",
         nil, memo(2560, 1440, hidpi: true, hz: 60), memo(2560, 1440, hidpi: false, hz: 60),
         true, .restore(memo(2560, 1440, hidpi: true, hz: 60))),
        ("重新上线 · 还没有记忆（第一次用这块屏） → 记住当前档",
         nil, nil, memo(1920, 1080, hidpi: false, hz: 60),
         true, .save(memo(1920, 1080, hidpi: false, hz: 60))),
        ("重新上线 · 系统自己就恢复对了 → 不用动",
         nil, memo(2560, 1440, hidpi: true, hz: 60), memo(2560, 1440, hidpi: true, hz: 60),
         true, .save(memo(2560, 1440, hidpi: true, hz: 60))),
        ("在线期间档位被改（系统设置里改的也算） → 照单全收更新记忆",
         memo(2560, 1440, hidpi: true, hz: 60), memo(2560, 1440, hidpi: true, hz: 60),
         memo(1920, 1080, hidpi: false, hz: 60), true, .save(memo(1920, 1080, hidpi: false, hz: 60))),
        ("在线期间没变 → 不动",
         memo(2560, 1440, hidpi: true, hz: 60), memo(2560, 1440, hidpi: true, hz: 60),
         memo(2560, 1440, hidpi: true, hz: 60), true, .idle),
        // 启动播种前的第一次评估绝不恢复：app 一启动就改人分辨率是骚扰
        ("启动后第一次评估（还没播种）· 有记忆且不同 → 只记不恢复",
         nil, memo(2560, 1440, hidpi: true, hz: 60), memo(2560, 1440, hidpi: false, hz: 60),
         false, .save(memo(2560, 1440, hidpi: false, hz: 60))),
        ("档位相同、刷新率不同（60Hz 记忆 · 重连落在 120Hz）→ 也要恢复",
         nil, memo(2560, 1440, hidpi: true, hz: 60), memo(2560, 1440, hidpi: true, hz: 120),
         true, .restore(memo(2560, 1440, hidpi: true, hz: 60))),
    ]
    print("")
    print("--- 分辨率记忆 ---")
    for c in mms {
        let got = DisplayManager.modeMemoryDecision(seen: c.seen, saved: c.saved,
                                                    current: c.current, allowRestore: c.allowRestore)
        let ok = got == c.expect
        if !ok { failed += 1 }
        let text: String
        switch got {
        case .idle:             text = "不动"
        case .save(let m):      text = "记住 \(m.text)"
        case .restore(let m):   text = "恢复 \(m.text)"
        }
        print("\(ok ? "✓" : "✗") \(c.name)  →  \(text)")
    }

    print("")
    let total = cases.count + cands.count + settleMarks.count + vs.count + ps.count + mms.count
    if failed == 0 {
        print("全部 \(total) 条通过")
    } else {
        print("✗ \(failed)/\(total) 条不符合预期")
    }
    exit(failed == 0 ? 0 : 1)
}

