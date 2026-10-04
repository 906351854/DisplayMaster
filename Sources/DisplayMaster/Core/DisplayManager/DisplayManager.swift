import AppKit
import CoreGraphics
import IOKit
import IOKit.pwr_mgt

struct DisplayItem {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltin: Bool
    let isMain: Bool
    let pixelWidth: Int
    let pixelHeight: Int
    let logicalWidth: Int
    let logicalHeight: Int
    let modes: [CGDisplayMode]
}

/// 被本 app 关闭的显示器记录。
///
/// 除了名字，还存下 EDID 三要素（厂商/型号/序列号）。
/// 原因：显示器重新上线时系统**可能给它分配一个全新的 displayID**，
/// 只按 id 记账的话，旧的记录会永远清不掉 —— 菜单里就会一直多出一张
/// 灰着的卡片，而那块屏其实早就亮着了。
struct DisabledDisplay {
    let name: String
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    /// 是不是笔记本内屏。
    ///
    /// 拔掉外接屏之后要靠这个字段认出「哪条记录是内屏」，好把它开回来。
    /// 认不出来的话，用户可能面对一块怎么点都没反应的黑屏。
    let isBuiltin: Bool

    // 下面这几个是「关闭那一刻的快照」。
    //
    // 关掉之后 CoreGraphics 对这些一律返回垃圾值（分辨率读成 0、CGDisplayIsBuiltin
    // 把外接屏报成内屏），但菜单里那张卡还得把「这是台什么屏、刚才多亮」画出来 ——
    // 卡片上留一片空白比数字不准更让人困惑。所以关闭前先抄一份。
    let logicalWidth: Int
    let logicalHeight: Int
    /// 面板的物理分辨率。卡片规格那一行写的是它，逻辑分辨率由分辨率滑块去说。
    /// 旧记录里没有这一项，读到 0 就退回逻辑分辨率。
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    /// 关闭前的亮度 0...1。nil = 当时就不可控（或旧格式记录里没有）
    let brightness: Double?
    /// 关闭前是不是 HiDPI
    let hidpi: Bool

    init(name: String, vendor: UInt32, model: UInt32, serial: UInt32, isBuiltin: Bool,
         logicalWidth: Int = 0, logicalHeight: Int = 0,
         pixelWidth: Int = 0, pixelHeight: Int = 0, refreshRate: Double = 0,
         brightness: Double? = nil, hidpi: Bool = false) {
        self.name = name
        self.vendor = vendor
        self.model = model
        self.serial = serial
        self.isBuiltin = isBuiltin
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.brightness = brightness
        self.hidpi = hidpi
    }

    /// 有没有可用于比对的硬件信息
    var hasHardwareID: Bool { vendor != 0 || model != 0 || serial != 0 }

    /// 卡片上那行面板规格「5120 × 2880 · 60 Hz」。
    /// 物理分辨率优先；旧记录里没存过就退回逻辑分辨率，别让那一行空着。
    var specLine: String {
        let w = pixelWidth > 0 ? pixelWidth : logicalWidth
        let h = pixelHeight > 0 ? pixelHeight : logicalHeight
        guard w > 0, h > 0 else { return "关闭时的分辨率未记录" }
        var s = "\(w) × \(h)"
        if refreshRate >= 1 { s += " · \(Int(refreshRate.rounded())) Hz" }
        return s
    }
}

/// 显示器统一管理：枚举 / 开关 / 分辨率 / 亮度
final class DisplayManager {
    static let shared = DisplayManager()

    /// 进程共享的偏好域。GUI 跑在 .app 里，standard 的域就是 bundle id
    /// （com.zed.displaymaster）；救援守护跑的是 .app 外的裸副本（见
    /// KeepAliveAgent），没有 bundle id，standard 会落进**进程名域**
    /// （DisplayMasterRescue）—— GUI 写的救援状态（已关闭的内屏记录、
    /// 历史内屏 id）它一个都读不到，黑屏救援就此静默失效（2026-09-16
    /// 实测踩坑：守护活着、巡检在跑，但判定永远是「无需救援」）。
    /// 所以裸进程显式用 suiteName 指回 GUI 的域：非沙箱下 suite 域就是
    /// ~/Library/Preferences/<suite>.plist，和 GUI 的 standard 是同一个文件。
    static let prefs: UserDefaults = {
        Bundle.main.bundleIdentifier != nil
            ? .standard
            : (UserDefaults(suiteName: "com.zed.displaymaster") ?? .standard)
    }()

    // 这一层只放「存储状态 + 生命周期入口」，方法实现按职责分在
    // DisplayManager+*.swift 里。
    //
// 注意：下面若干成员没有写 private，是因为类的实现被拆在多个文件里，
// 而 Swift 的 private 只到文件级。它们是模块内部状态，不是对外 API。

    // MARK: - 状态

    /// 被本 app 关闭的显示器（id -> 记录）。CGGetOnlineDisplayList 里查不到它们，
    /// 所以必须自己记住才能重新打开 —— 而且必须落盘，否则 app 一重启这块屏就失联了。
    var disabled: [CGDirectDisplayID: DisabledDisplay] = [:]

    static let disabledKey = DefaultsKey.disabledDisplays

    /// 显示器名称缓存（id -> 名字）
    static let nameCacheKey = DefaultsKey.displayNames

    /// DDC 通道需要重建（屏幕配置刚变过：睡眠唤醒、插拔、分辨率变更）
    var ddcDirty = false
    // MARK: 读写节流
    /// 外接屏读 DDC 的间隔下限：打开菜单就会触发读，不加节流会被菜单反复猛敲。
    let minReadInterval: TimeInterval = 2.0
    /// 写间隔下限：外接屏走 I²C，拖滑块时的高频写是「把显示器写死」的主因。
    let minWriteIntervalExternal: TimeInterval = 0.10
    let minWriteIntervalBuiltin: TimeInterval = 0.03

    var lastRead: [CGDirectDisplayID: Date] = [:]
    var lastWrite: [CGDirectDisplayID: Date] = [:]
    var pendingBrightness: [CGDirectDisplayID: Double] = [:]
    var flushScheduled: Set<CGDirectDisplayID> = []

    /// 亮度键连按时「我们刚请求写入的值」。
    ///
    /// 为什么不能只靠 `brightness(of:)`：写入被节流推迟时，读回来的还是上一档的
    /// 缓存值，第二下算出的目标就和第一下一样 —— 表现为「按住不放亮度不涨」。
    /// 见 `brightnessBaseForKeyStep`。
    var keyStepLastValue: [CGDirectDisplayID: (value: Double, at: Date)] = [:]

    /// 调试用：把外接屏一律当成占位屏（`--auto-test --fake-no-external`）。
    ///
    /// 1.4.1 那次黑屏的现场条件（外接屏接着、内屏被关着、拔线后只剩一条随航残影）
    /// 没法按需复现 —— 总不能为了测一次去插拔 iPad。开着它，规则看到的世界
    /// 就是「外接屏都不在」，于是在真机上也能把「黑屏救援」这条路走一遍。
    static var debugHideExternals = false

    /// 上一次评估时「外接屏在不在」。
    ///
    /// 之所以记这个，而不是每次配置变化都无脑执行：用户有时就是想在内屏上干点活
    /// （比如把窗口拖回来），这时候手动把内屏开回来，如果规则当场又把它关掉，
    /// 那这个功能就变成骚扰了。只在「接上」和「拔掉」这两个瞬间动手，
    /// 中间的手动操作都归用户自己。
    var lastExternalPresent: Bool?

    /// 重试链的编号。每开一条新链就自增，旧链的回调一比较编号就知道自己过期了，
    /// 免得几轮插拔叠在一起时同时跑好几条重试链。
    var restoreChain = 0

    var safetyTimer: Timer?

    // MARK: 救援闸门（见 DisplayManager+AutoRule.swift 里的 `rescueGateAllowsAttempt`）
    // 「开内屏」这条路是无条件重试的，对能救回来的状态是对的；但对**救不回来**的
    // 状态就会变成常驻发热。这几个状态负责认出来「这一轮还是同一份输入」。

    /// 连续失败次数。每失败一次退避一级，成功或输入变了就清零。
    var rescueFailStreak = 0
    /// 最早允许再试的时刻。
    var rescueGateUntil: Date?
    /// 上一次尝试时的输入指纹（在线集合 + 睡眠态 + 合盖态）。指纹一变就立刻放行。
    var rescueFingerprint: String?
    /// 上一次**得出结论「不用动手」**时的输入指纹。周期巡检靠它去重：
    /// `decide` 是纯函数，同一份输入再算一遍必然还是同一个答案，而算一遍要枚举
    /// 所有屏的模式列表。试过又失败的情况**不记**（留 nil），那种节奏归闸门管。
    var lastIdleFingerprint: String?
    /// 连续跳过了几次周期巡检。见 `BuiltinRestoreTiming.maxPeriodicSkips`。
    var skippedPeriodicChecks = 0
    /// 「一台能看的屏都查不到」是什么时候开始的。非 nil 表示当前正处于这个状态，
    /// 一恢复就清空 —— 于是它天然表达「已经空了多少秒」。
    ///
    /// **参与判定，但只参与一道很短的去抖**（3 秒，见
    /// `BuiltinRestoreTiming.rescueConfirmDelay`）：状态刚形成的那几秒里先按住不动，
    /// 因为唤醒瞬间系统必然经过一个「一台屏都查不到」的过渡态。除此之外它只是
    /// 写进理由文本供复盘。
    ///
    /// ⚠️ **不要把它改回长门槛。** 1.5.2 曾拿它当救援门槛（「空置 20 秒才认账」），
    /// 已被实测证伪并删除：门槛触发 3 次、3 次全是误点亮 —— 秒级的时间区分不了
    /// 「显示器正在入睡」和「真的没屏了」，两者观测完全一样。3 秒和 20 秒差一个
    /// 数量级，拦的是**完全不同的东西**：前者拦「状态还没落定」，后者想拦「这是不是
    /// 假黑屏」——后者做不到，别再试。
    var screensEmptySince: Date?

    /// 上一次由本应用亲手**打开**内屏是什么时候（反手保护的计时起点）。
    ///
    /// 只用来拦住「刚开回来又马上关掉」这一种组合：我们那次写入自己会改变判定输入
    /// （开内屏 → 屏幕被叫醒 → 外接屏的链路跟着恢复上线 → 规则立刻又想关掉内屏），
    /// 2026-09-28 22:36 实机抓到四秒内写了四次。见
    /// `BuiltinRestoreTiming.reverseSettleDelay` 与 `applyReverseSettle`。
    var lastBuiltinEnableAt: Date?
    /// 「静默期到期后重算一次」这条延时任务的编号（用法同 `restoreChain`）。
    ///
    /// 静默期有两个来源，取**先到期**的那个：反手保护（`lastBuiltinEnableAt` +  `reverseSettleDelay`）
    /// 和状态去抖（`screensEmptySince` + `rescueConfirmDelay`）。见 `scheduleSettleRecheck`。
    var settleRecheckChain = 0
    /// 救援分支「按住」的日志限频戳（见 `shouldLogIdleRescue`）。
    var lastIdleRescueLogAt: Date?
    /// 上一次「打开」是不是被系统**确定性拒绝**了（见 setEnabled 里的说明）。
    /// 确定性拒绝不值得再拉长重试链 —— 那个 id 现在根本不是一台显示器。
    var lastEnableWasRejected = false
    /// 最近一次「打开/关闭」失败的具体原因（诊断用）。
    ///
    /// 为什么要有它：2026-09-18 那 15 小时里，日志只留下一句「1 个候选都没开成」，
    /// 既不知道是哪个 id、也不知道卡在哪一步 —— 事后再想定位就只剩猜。
    /// 失败路径本身不写日志（那个频率会把日志刷爆），由调用方在报「没开成」时带出去。
    var lastEnableFailureDetail: String?
    /// 救援失败日志的限频戳：失败可以连着来，日志不能跟着刷。
    var lastRescueFailLogAt: Date?

    // MARK: 外接屏自动亮度（环境光镜像）
    // 实现在 DisplayManager+AutoBrightness.swift；同样因为 extension 不能加
    // 存储属性，状态放在这儿。

    /// 自动亮度巡检定时器（开关打开时在跑，关掉就停）
    var alsTimer: Timer?
    /// 每台外接屏最近一次自动写入的目标值（死区判断的基准）
    var alsLastApplied: [CGDirectDisplayID: Double] = [:]
    /// 「传感器读不到」这类降级日志的限频戳 —— 巡检 2 秒一次，不能每次都刷日志
    var alsLastFailLog: Date?
    /// 用户手动拖过亮度滑块后的抑制期（这之前自动亮度不插手，避免两边打架）
    var alsManualSuppressUntil: Date?

    // MARK: 分辨率记忆（重连恢复）
    // 实现和判定都在 DisplayManager+ModeMemory.swift；extension 不能加存储属性，
    // 所以这两个状态放这儿。

    /// 上一次评估时每台在线屏的档位快照（EDID 键 -> 档位）。
    /// 靠它区分「一直在线、档位被人改了」（照单全收记下来）和「重新上线」
    /// （该把记住的档位恢复回去）这两种情况。
    var modeMemorySeen: [String: DisplayManager.ModeMemo] = [:]
    /// 启动后是否已经播种过。播种前的第一次评估只记不恢复 ——
    /// 启动那一刻谁的档位都不该被改。
    var modeMemorySeeded = false

    /// 刚做完一次「恢复」的现场（EDID 键 -> 记录），见 DisplayManager+ModeMemory。
    struct ModeRestoreRecord {
        let memo: ModeMemo          // 恢复的目标档
        let bounce: ModeMemo        // 恢复前的落点（系统默认档）
        let at: Date
        var reasserted: Bool        // 已经补切过一次了吗
    }
    var lastModeRestore: [String: ModeRestoreRecord] = [:]

    /// 等待「落定」的新上线屏（EDID 键 -> displayID + 首见时刻）。
    /// 实测重连风暴里，刚上线的屏模式读数会跳变（先读到 A，零点几秒后落定到 B），
    /// 立刻判定的话「首见档位」是随机的 —— 所以新屏先挂起，满 2.5 秒再判。
    var modeMemoryPending: [String: (id: CGDirectDisplayID, firstSeen: Date)] = [:]
    /// 落定评估的兜底定时器（最后一次配置变化后 2.6 秒扫一遍挂起表）
    var modeMemorySettleWork: DispatchWorkItem?

    /// 亮度键读不到亮度时的限频日志戳（见 `logKeyFailure`）
    var lastKeyFailLogAt: Date?

    /// 亮度键成功调了一次的限频日志戳（见 `logKeyStep`）。
    /// 成功也要留痕：否则「调成功了」和「根本没走到这一步」在日志上一样是空白。
    var lastKeyStepLogAt: Date?

    /// 上一次报过的「标准 F1/F2 通道失败原因」。轮询每 3 秒会重试一次，
    /// 拿它做**变化才报**：否则一句「没有输入监控权限」每 3 秒刷一次屏，
    /// 有用的日志会被淹掉。
    var lastFunctionRowErrorLogged: String?

    /// 「授权后自动接管」的轮询定时器（见 `startBrightnessKeyWatcher`）。
    ///
    /// 存在意义：授权动作发生在系统设置进程里，应用无从感知；没有这个轮询，
    /// 用户在设置里拨开开关之后必须**再打开一次菜单**才会生效 —— 而「我明明授权了
    /// 却没反应」正是这个功能最容易被报的故障。
    var keyWatchTimer: Timer?

    /// 亮度写入结果回调（用于在菜单里就地提示「通道没应答」）
    var onBrightnessWriteResult: ((CGDirectDisplayID, Bool) -> Void)?

    private init() {
        DDC.shared.refresh()
        loadDisabled()
    }

    func refresh() {
        // 屏幕配置刚变过（尤其显示器睡眠唤醒）时，I²C 通道很可能已经哑了，
        // 趁打开菜单这一次机会先把句柄重建好，后面读亮度就不会又慢又失败。
        if ddcDirty {
            ddcDirty = false
            DDC.shared.forceReprobe()
        }
        reconcileDisabled()
    }

    // MARK: - 屏幕配置变化 / 唤醒

    /// 屏幕配置刚变过（显示器睡眠唤醒、插拔、分辨率变更）。
    ///
    /// 唤醒之后 I²C 通道会哑掉：句柄还在、也不报错，但读不出也写不进，
    /// 表现就是「亮度滑块还在，拖了却没反应」。这里标记通道待重建。
    func screenConfigurationChanged() {
        ddcDirty = true
        // 节流表一并清掉：唤醒后第一次打开菜单必须真的去读一次，
        // 否则会拿到唤醒前的旧缓存值
        lastRead.removeAll()
        lastWrite.removeAll()
        pendingBrightness.removeAll()

        // 先把这次通知看到的东西记下来 —— 这是「通知到底有没有到」唯一的证据。
        // 排查「拔了线内屏没亮」时，第一步就是看这里有没有对应时间的记录。
        // 被剔掉的虚拟屏 / 占位屏也一并记：1.4.1 那次黑屏，真凶就是一行
        // 「在线 [ (AirPlay)]」—— 一块用户看不见的随航残影被当成了外接屏。
        let scan = scanDisplays(includeModes: false)
        let snapshot = scan.items
            .map { "\($0.name)\($0.isBuiltin ? "(内置)" : "")" }
            .joined(separator: ", ")
        let virtuals = virtualDisplayIDs().sorted()
        ruleLog("配置变化：在线 [\(snapshot.isEmpty ? "无" : snapshot)] · 已关闭 \(disabled.count) 台"
                + " · 睡眠 \(displaysAsleep() ? "是" : "否")"
                + (isLidClosed() ? " · 合盖" : "")
                + (virtuals.isEmpty ? "" : " · 另排除虚拟屏 \(virtuals.map { String($0) }.joined(separator: ","))")
                + (scan.phantoms.isEmpty ? ""
                   : " · 另排除占位屏 " + scan.phantoms.map { "\($0.id)「\($0.name)」" }.joined(separator: ",")))

        // 显示器从睡眠里回来需要一点时间才恢复应答，延后重建一次；
        // 若那时还没好，下次打开菜单时 refresh() 会再试（ddcDirty 还在）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.ddcDirty else { return }
            self.ddcDirty = false
            DDC.shared.forceReprobe()
            self.lastRead.removeAll()
            self.lastWrite.removeAll()
        }

        // 分辨率记忆：区分「一直在线改了档位」和「重新上线」，后者把记住的档位恢复回去
        trackModeMemory(items: scan.items)

        // 插拔外接屏、系统改显示配置，都会走到这里 —— 也就是自动关内屏规则的触发点。
        // 延后一点：系统刚改完配置，这时候立刻再改一次容易失败。
        // 真失败了也不怕：打开内屏那条路自带重试和巡检兜底。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.applyAutoBuiltinRule(source: "配置变化")
        }
    }

}
