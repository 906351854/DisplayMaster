import AppKit
import CoreGraphics
import IOKit
import IOKit.pwr_mgt

/// 内屏救援的重试与巡检节奏。
///
/// 单独提成顶层类型的原因同 `CommonResolutions`：extension 不能新增存储属性。
private enum BuiltinRestoreTiming {
    /// 重试间隔（秒）。拔线那一刻系统的显示配置还在重建，这时候改配置失败率不低 ——
    /// 而失败的代价是一块黑屏，所以不能试一次就放弃。
    static let backoff: [TimeInterval] = [0.5, 1.0, 2.0, 4.0, 8.0, 15.0]

    /// 「同一份输入**又**失败了一次」时用的短重试链。
    ///
    /// 为什么和上面那条不一样：链上每一次重试都要付一次 `setEnabled` 的完整代价 ——
    /// 失败那条路会在 `waitForDisplayOnline` 里按 2.5 秒轮询在线列表（实测：对一台
    /// 开不回来的显示器执行一次「打开」耗时 2.6~2.8 秒，期间 RunLoop 每 80ms 醒一次，
    /// 进程完全进不了空闲）。拉满 6 次 = 白烧 15 秒。
    ///
    /// 而这一档的情形是「输入一点没变，上一次刚刚失败」——
    /// 2026-09-18 那次 92 分钟 944 次失败，绝大多数就是这条链在重复同一个必定失败的
    /// 显示 id，也是活动监视器里 743 的 12 小时电源的直接来源。
    /// 首次失败仍然拿完整链（拔线那一刻配置还在重建，值得多试几下）。
    static let repeatBackoff: [TimeInterval] = [1.0, 3.0]

    /// 巡检间隔。
    ///
    /// 1.4.0 是 60 秒，1.4.1 收到 10 秒：这个功能唯一的硬承诺是「拔线必须亮屏」，
    /// 而通知是有可能不来的（系统正在重建配置、应用刚起来还没注册）。
    /// 一次检查只是问一遍「现在该不该救」，代价远小于让用户对着黑屏等一分钟。
    static let monitorInterval: TimeInterval = 10

    /// 「反手保护」窗口（秒）：刚把内屏开回来，这段时间内不再判定要关掉它。
    ///
    /// 起因是 2026-09-28 22:36:19~22:36:23 实机抓到的开关振荡（4 秒内 4 次）：
    ///
    ///     22:36:19 救援把内屏开回来（屏幕随之被叫醒）
    ///     22:36:20 外接屏的 DP 链路跟着恢复，重新上线
    ///     22:36:21 规则看到「有外接屏了」→ 关内屏
    ///     22:36:22 内屏一关，外接屏又掉线 → 判定成黑屏 → 再开回来
    ///     22:36:23 又关
    ///
    /// 这是**自激环**：我们自己的写入改变了判定输入。而且两个方向的代价不对等 ——
    /// 「开内屏」是救命的（判断错了用户正对着一块黑屏），一秒都不该等；
    /// 「关内屏」只是省一块面板，晚几秒毫无损失。所以只保护后一个方向。
    ///
    /// 取值只要盖过「我们那次写入引发的配置重建」：实测那次 1~2 秒就抖回来了。
    /// 4 秒留了一倍余量，而最坏代价是「插上外接屏后内屏多亮 4 秒」。
    static let reverseSettleDelay: TimeInterval = 4

    /// 「一台屏都查不到」这个状态要**持续**这么久，才允许把救援提交出去（秒）。
    ///
    /// 起因是 2026-10-04 排查一条用户反馈（「外接显示器睡眠时用外接键盘唤不醒电脑」）。
    /// 逐秒对齐 `pmset -g log` 与应用日志后，本机 4 次系统唤醒**全部**是同一个形状：
    ///
    ///     系统唤醒（HID Activity）
    ///       → 在线 [无]（内屏被我们关着，外接屏还在重协商 DP 链路）
    ///       → **1~2 秒后我们就提交了一次显示配置**去补开内屏
    ///       → 再过 1~3 秒外接屏才回来
    ///
    /// 也就是说：**我们在系统正在重建显示配置的那一秒里，插进去提交了自己的配置。**
    /// 这不是判据错，而是「状态刚形成就动手」—— 那一刻的观测（列表为空 + 屏幕亮着）
    /// 和「真黑屏」一模一样，但它其实是一个**过渡态**，几秒后会自己消失。
    ///
    /// ⚠️ 这**不是**回到 §13.5 那条被实测删掉的 20 秒门槛。那条错在**拿时长顶替判据**：
    /// 「屏幕亮不亮」读不到时，用「空置够久」当放行条件，于是「显示器正在入睡」被当成
    /// 「真被拔线」（3 次触发 3 次误点亮）。这里的前提完全不同 —— 判据（屏幕亮着）已经
    /// 成立并优先判过，时长只用来回答一个更小的问题：**这个状态稳住了没有**。
    /// 所以取值差一个数量级（3 秒 vs 20 秒），而且它只推迟动手，不改变动不动手的结论。
    ///
    /// 取值依据：实测唤醒后列表为空的窗口是 1~2 秒，取 3 秒留一倍余量。
    /// 最坏代价是「真拔线时多等 3 秒才亮屏」—— 比删掉的那条（20 秒）小得多。
    static let rescueConfirmDelay: TimeInterval = 3

    /// 连续失败后的退避阶梯（秒）。见 `rescueGateAllowsAttempt`。
    ///
    /// 只对「输入一点没变、上一次又失败了」的轮次生效。真变化（插拔、开关盖、
    /// 睡眠唤醒）会先把指纹改掉，进而立刻放行 —— 硬承诺不受影响。
    ///
    /// 封顶从 5 分钟提到 30 分钟（2026-09-19）：09-18 深夜那次「在线 [无] + 内屏
    /// 不在线」的故障态持续了 15 小时，而这段时间里没有任何外部条件变化能改变
    /// 结果 —— 每 5 分钟去试一次同一个必定失败的动作，15 小时白跑 180 轮，
    /// 每轮还要付 2.5 秒的轮询唤醒与一次显示器枚举。真正能改变结果的只有
    /// 「显示配置变化」（插拔、开合盖、唤醒），而那一定会让指纹变化、立刻放行。
    /// 所以封顶拉长不会让「拔线必亮」变慢，只会让「救不回来的状态」安静下来。
    static let failBackoff: [TimeInterval] = [15, 30, 60, 300, 900, 1800]

    /// 周期巡检最多连跳几次，跳满就强制完整复算一轮（10 秒一次 → 至少每分钟算一次）。
    ///
    /// 为什么要留这道口子而不是「输入一样就永远跳过」：指纹是「在线集合 + 睡眠 +
    /// 合盖」，而**同一份在线集合内部**也可能发生对判定有意义的变化 —— 最典型的是
    /// 外接屏刚插上时 EDID 还读不出来、被 `isPhantomDisplay` 判成占位屏，几百毫秒后
    /// EDID 可读了又变回真实屏。那一下指纹没变，但「要不要关内屏」的答案变了。
    /// 60 秒的兜底延迟对这条路径可以接受（它不涉及黑屏），省下的开销却是 6 倍。
    static let maxPeriodicSkips = 5
}

/// 屏幕（背光）此刻的状态。
///
/// 单独定义而不用 `Bool?`：**「读不到」和「熄着」必须分开**。两者都表现为
/// 「没看到那条断言」，但可信度差得远 —— 「熄着」是可信的事实，「读不到」什么都
/// 证明不了。2026-09-19 就因为分不开而白跑了一轮排查：守护进程里到底是哪一种，
/// 只能从结果日志反推。
///
/// 三态是给**留痕**用的，不是给「分情况处置」用的：现在三个态的落点只有两个 ——
/// 只有 `.lit` 会去救，`.dark` 与 `.unreadable` 都按住不动。区分的价值在于事后能
/// 从日志看出「这次没救是因为屏幕确实熄着，还是因为判据坏了」。
enum ScreenLight: Equatable {
    case lit
    /// 熄着（信号可信）
    case dark
    /// 读不到，附带原因（判定与 `.dark` 同样落点：按住不救，见 `decide`）
    case unreadable(String)
}

extension DisplayManager {
    // MARK: - 有外接屏时自动关闭内置屏

    /// 开关本身（持久化）。打开之后，接上外接屏就关掉笔记本内屏，拔掉再开回来。
    var autoDisableBuiltinWhenExternal: Bool {
        get { Self.prefs.bool(forKey: DefaultsKey.autoDisableBuiltinWhenExternal) }
        set { Self.prefs.set(newValue, forKey: DefaultsKey.autoDisableBuiltinWhenExternal) }
    }

    /// 判定规则的输入。
    ///
    /// 特意抽成独立结构体：显示器插拔没法在命令行里模拟，而"拔掉外接屏要把内屏开回来"
    /// 这条分支一旦写错就是一块黑屏。把输入抽出来之后，全部情形都能脱离真实硬件走一遍
    /// （见 `--auto-scenarios`）。
    struct AutoBuiltinInput {
        var switchOn: Bool
        var asleep: Bool
        /// 笔记本是不是合着盖子。
        ///
        /// 合盖时 macOS 会把内屏从显示配置里摘掉（clamshell），得到的状态和
        /// 「内屏被本应用关掉」一模一样。**这时候不能去救**：内屏本来就不会亮
        /// （面板不亮），救援没有收益，而叫醒屏幕的动作在包里就是白白发热。
        /// 开盖会触发一次显示配置变化，那时再救一点不迟。
        var lidClosed: Bool = false
        /// 当前在线的外接屏数量。
        ///
        /// **不算虚拟屏和占位屏**（随航残影之类，见 `isPhantomDisplay`）：
        /// 它们 `CGDisplayIsBuiltin` 返回 0，当成外接屏的话这条规则就永远不触发，
        /// 而用户面前其实一块能看的屏都没有。
        var externalCount: Int
        /// 内屏此刻在不在线
        var builtinOnlineID: CGDirectDisplayID?
        var builtinOnlineName: String = ""
        /// 内屏是不是正被本应用关着
        var builtinDisabledID: CGDirectDisplayID?
        var builtinDisabledName: String = ""
        /// 历史见过的内屏 id（`knownBuiltinIDs`，最近的在前）。只在上面两条都没了的时候用
        var knownBuiltinIDs: [CGDirectDisplayID] = []
        /// 「一台能看的屏都查不到」这个状态已经持续了几秒。`nil` = 当前不是这个状态。
        ///
        /// 它在判定里有一个**很小**的职责：状态刚形成时先别动手（见
        /// `BuiltinRestoreTiming.rescueConfirmDelay`）。除此之外它就是把
        /// 「空置多久了」写进理由文本 —— 复盘时这一项是分水岭：2026-09-28 那次误点亮
        /// 之所以能一眼定性成「显示器睡了十分钟被当成拔线」而不是「刚拔线」，
        /// 全靠这个数（628 秒）。
        ///
        /// ⚠️ 别把它和 1.5.2 那条被删掉的门槛搞混。那条错在**拿时长顶替判据**：
        /// 「屏幕亮不亮」读不到时用「空置 20 秒」当放行条件，于是「显示器正在入睡」
        /// 被当成「真被拔线」（触发 3 次、3 次全误点亮、救对 0 次）。现在判据是
        /// `screenLit`，时长只在判据成立之后回答「稳住了没有」，量级也差一个数量级。
        ///
        /// `nil` 时**不因此按住**（照旧救）。这是全文唯一一处「不知道就照旧动手」，
        /// 理由是方向：这条去抖失灵只会退回今天的行为（在唤醒窗口里插一脚），
        /// 而反过来选「不知道就不救」的话，字段万一哪天没传上，救援就**永远不会发生**
        /// 且不留任何痕迹 —— 那是拿黑屏去换一个我们本来就不缺的保护。
        /// 生产路径上它不可能为 nil：设它的条件与救援分支的前置条件逐字相同。
        var screensEmptyFor: TimeInterval?
        /// 屏幕（背光）此刻的状态。
        ///
        /// 这是救援分支**主要**的放行依据（另有一道「状态稳住了没有」的去抖，见
        /// `screensEmptyFor`），来源是 powerd 的 `"…display is on"` 断言
        /// （见 `DisplayManager.screenIsLit()`），**不依赖显示器在不在线**。
        ///
        /// 故意不给默认值：调用方必须**明确说出**这一刻屏幕是什么状态，少写一个字
        /// 就编不过。这个判据曾经整条失灵（构造点漏传字段，字段恒 nil），代价是
        /// 半夜被平白点亮屏幕 —— 靠默认值兜住它，等于把这种失灵重新变成静默的。
        ///
        /// 为什么必须换掉「看时长」：显示器入睡时在线列表会只剩占位屏，和「外接屏
        /// 真被拔了」观测完全一样，1.5.2 试过用「空置 20 秒才认账」来分开它们 ——
        /// 但巡检有个「指纹不变最多连跳 5 次」的强制复算，到期时 20 秒早已过期，
        /// 于是照旧误救、照旧把屏幕点亮一次（2026-09-19 21:24:38 实机抓到）。
        /// 时间根本区分不了这两种状态，屏幕亮没亮才行：
        ///
        ///   - 熄着 → 用户此刻根本不看屏幕，**不救**；等他动一下鼠标、屏幕亮起来，
        ///     配置变化会叫醒我们重新评估，那时再救一点不迟。
        ///   - 亮着 → 一块能看的屏都没有，是真黑屏，**立即救**，一秒都不用等。
        ///   - 读不到 → **也不救**，而且不拿时长去猜（理由见 `decide`）。
        var screenLit: ScreenLight
        /// 距离上一次「本应用亲手把内屏打开」过了多少秒。`nil` = 没这么干过，
        /// 或调用方不提供（老用例）。
        ///
        /// 只服务于「反手保护」：刚开回来就别马上又关掉。见
        /// `BuiltinRestoreTiming.reverseSettleDelay`。
        var sinceBuiltinEnable: TimeInterval?
    }

    /// 自动规则「打算做什么」。只算不做，菜单提示和命令行诊断共用这一套判定，
    /// 避免出现「诊断说会关、实际却不动」这种两套逻辑打架的情况。
    struct AutoBuiltinPlan {
        enum Kind: Equatable {
            case idle                 // 什么都不用做
            case disableBuiltin       // 该关掉内屏
            case enableBuiltin        // 该把内屏开回来
        }
        let kind: Kind
        let displayID: CGDirectDisplayID?
        let displayName: String
        /// 这么决定的理由，直接是人话，可以原样打印给用户
        let reason: String
        /// 要打开内屏时，按顺序试的候选 id（第一项就是 `displayID`）。
        ///
        /// 为什么要一串而不是一个：内屏的 displayID 会变，而记录和历史都可能过期。
        /// 试不中的 id 只是失败一次，代价远小于「一块屏都开不回来」。
        /// 关内屏时为空 —— 关的时候屏就在眼前，id 必然是准的。
        var candidateIDs: [CGDirectDisplayID] = []
        /// 这个结论被某道「先别动」的闸门按住了（反手保护，或「状态刚形成」的去抖）。
        ///
        /// 两种闸门共用这一个标记，因为调用方对它们的处置**相同**，而且那个处置
        /// 和普通 idle 相反：**不要**把它记成「这一轮算过了」—— 同一份输入再算一遍
        /// 结论还是「按住」，但窗口一过就不是了；记了会让巡检连跳 5 次（50 秒），
        /// 而那段时间里刚拔线的用户就一直黑着。带这个标记的轮次会另排一次到点复算。
        var deferredBySettle: Bool = false

        static func idle(_ reason: String) -> AutoBuiltinPlan {
            AutoBuiltinPlan(kind: .idle, displayID: nil, displayName: "", reason: reason)
        }
    }

    /// 判定核心：只吃输入、只吐结论，不碰任何系统状态。所有分支都收在这里。
    ///
    /// 出来之前还要过一道「反手保护」（见 `applyReverseSettle`）—— 所以这个函数
    /// 只负责回答「按世界现在的样子，该做什么」，「这一刻做不做」由外面那层定。
    static func decide(_ i: AutoBuiltinInput) -> AutoBuiltinPlan {
        applyReverseSettle(planIgnoringReverseSettle(i), i)
    }

    /// 只看世界现状该做什么，不带任何「我们刚干过什么」的顾虑。
    private static func planIgnoringReverseSettle(_ i: AutoBuiltinInput) -> AutoBuiltinPlan {
        // ================= ① 黑屏救援：与开关无关，优先级最高 =================
        // 「没有外接屏 + 内屏也不在线」= 用户面前一块能看的屏都没有。
        //
        // 这里**刻意不检查开关**。开关管的是「有外接屏时要不要顺手关掉内屏」
        // 这个偏好；而此刻的问题不是偏好，是黑屏。1.4.0 及更早把这一整段放在
        // `guard switchOn` 后面，于是还有第二条黑屏路径：开关关着的人，
        // 手动在内屏那张卡上把它关掉（外接屏插着，这是允许的），再拔线 ——
        // 规则只会说一句「开关没打开」，然后就什么都不做了。
        if i.externalCount == 0 {
            if i.builtinOnlineID != nil {
                // 内屏好端端在位，没有故障。**必须在这里就返回**：
                // 掉到下面「有外接屏才关内屏」的逻辑里会把内屏关掉，
                // 那就等于亲手造一次黑屏。
                return .idle("没有外接屏，内屏保持打开")
            }

            // 合盖时内屏不在线是**正常的**（clamshell 把它摘掉了），不是故障。
            // 这里返回之后，开盖会触发配置变化再评估一次，不会漏。
            guard !i.lidClosed else {
                return .idle("合盖状态，内屏不在线属正常，等开盖再说")
            }

            // ---- 先确认屏幕是亮着的，再谈救 ----
            // 走到这里意味着「外接屏 0 台 + 内屏不在线」。这个状态有两种成因，
            // 观测**完全一样**，该做的事却相反：
            //   ① 显示器正在入睡 / 已经睡了 —— 在线列表只剩占位屏。这时候去救
            //      等于平白点亮一次屏幕（还会顺手声明用户活动），十几秒后又得关回去。
            //   ② 真的没屏了（内屏被关 + 外接屏被拔）—— 必须救，否则用户一直黑着。
            //
            // 分开它们的**不是时长，而是屏幕亮没亮**：①的屏幕熄着，②的亮着。
            // 所以读到信号就照实判：熄着不动，亮着立刻救，一秒都不必等。
            // 熄着时不救不会留黑屏的雷 —— 用户一动鼠标屏幕就会亮起来，
            // 那会触发一次显示配置变化，把我们叫醒重新评估。
            switch i.screenLit {
            case .dark:
                return .idle("屏幕已经熄了，现在救只会平白点亮它，等它亮起来再评估"
                             + emptyDurationSuffix(i))
            case .lit:
                break                        // 屏幕亮着 → 像是真黑屏，但要再过下面那道去抖
            case .unreadable(let why):
                // 读不到 → **不救，也不拿时长去猜**。
                //
                // 这个位置原来挂的是 1.5.2 的时间门槛（「空置够久就放行」）。实测把它
                // 证伪了：门槛一共触发 3 次，3 次**全是**误点亮（显示器正在入睡被当成
                // 拔线），救对 0 次。2026-09-28 22:36:19 那次还把内外两块屏一起点亮了
                // 11 秒、中间来回开关 4 次（用户第二天来问「屏幕怎么自己亮了」），
                // 而那时「已空置 628 秒」—— 任何时长门槛都拦不住，因为
                // **时间区分不了「正在入睡」和「真被拔线」**（两者都是「在线列表为空」）。
                //
                // 两个方向的代价不对等，所以这里明确选「漏救」：
                //   · 误救是**立刻可见**的干扰 —— 半夜自己亮屏，还可能引发开关振荡；
                //   · 漏救是**可自愈**的 —— 用户动一下鼠标/键盘屏幕就会亮，那一次
                //     显示配置变化会叫醒我们重新评估，而那时判据通常也恢复可读了。
                // 把失败面从「用户第二天来问屏幕怎么自己亮了」换成「晚几秒才亮」。
                //
                // 兜底能不能读出来另说：`screenIsLit()` 里已经先重试过了。
                return .idle("屏幕亮不亮读不到（\(why)）—— 不猜，等它亮起来再评估"
                             + emptyDurationSuffix(i))
            }

            // ---- 状态刚形成时，别抢在系统前面动手 ----
            //
            // 走到这里的观测是「列表为空 + 屏幕亮着」，看着就是真黑屏。但这个观测还有一个
            // 成因是**过渡态**：系统正在唤醒 / 显示配置正在重建（2026-10-04 实测，见
            // `BuiltinRestoreTiming.rescueConfirmDelay` 里那段逐秒时间线）。过渡态几秒后
            // 会自己消失，而我们在那一秒里提交的显示配置，正好插进系统自己的重建过程。
            //
            // 所以这里只做一件事：**要求这个状态稳住一会儿**。注意它不是「拿时长判黑屏」——
            // 屏幕亮着这个判据已经在上面判过且是放行的，时长只回答「稳住了没有」。
            if let empty = i.screensEmptyFor,
               empty < BuiltinRestoreTiming.rescueConfirmDelay {
                return AutoBuiltinPlan(
                    kind: .idle, displayID: nil, displayName: "",
                    reason: "一台屏都查不到才 \(String(format: "%.1f", empty)) 秒"
                          + "（不到 \(Int(BuiltinRestoreTiming.rescueConfirmDelay)) 秒）—— "
                          + "这个状态可能刚形成（最常见的是系统正在唤醒、外接屏还在重协商 DP），"
                          + "先等它落定；真黑屏不会因为这几秒跑掉",
                    deferredBySettle: true
                )
            }

            // 内屏的 id 优先取「已关闭」记录（那是本应用关的，最可信），
            // 后面跟上历史见过的内屏 id、名字缓存里像内屏的 id 兜底。
            // 少一层候选，记的那条一旦过期就彻底开不回来了。
            var candidates: [CGDirectDisplayID] = []
            if let id = i.builtinDisabledID { candidates.append(id) }
            for id in i.knownBuiltinIDs where !candidates.contains(id) { candidates.append(id) }

            guard let first = candidates.first else {
                return .idle("没有外接屏，内屏也不在线，且拿不到内屏的 displayID")
            }
            let fromRecord = i.builtinDisabledID != nil
            // 到这里仍然**不看 asleep**：屏幕睡眠时不开内屏，用户就真的什么都看不到，
            // 「多亮一块屏」和「面对黑屏」之间只能选前者。挡住「正在入睡」的不是
            // 睡眠标志（那时候外接屏还在线，它不睡），而是上面那条屏幕亮灭判据。
            //
            // 把「为什么判成真黑屏」的依据留在理由里：复盘时它必须能从日志一眼读出 ——
            // 2026-09-19 那次白跑了一轮排查，就是因为只看结果日志分不出
            // 「屏幕真的亮着」和「信号读不到、悄悄走了兜底」。
            // 走到这里屏幕上一定是亮的（`.dark` / `.unreadable` 都在上面返回了），
            // 下面那两条分支**出现即 bug**。
            let litNote: String
            switch i.screenLit {
            case .lit:  litNote = "；决策时屏幕亮着"
            case .dark: litNote = "；决策时屏幕熄着 ← 出现即 bug"
            case .unreadable(let why): litNote = "；屏幕状态读不到（\(why)）← 出现即 bug"
            }
            return AutoBuiltinPlan(
                kind: .enableBuiltin, displayID: first,
                displayName: fromRecord ? i.builtinDisabledName : "内置屏",
                reason: (fromRecord
                    ? "没有外接屏了，内屏却不在线 —— 把内屏开回来"
                    : "没有外接屏了，内屏不在线（关闭记录已丢，用记住的内屏 id 兜底）") + litNote,
                candidateIDs: candidates
            )
        }

        // ================= ② 以下都是「有外接屏」的情况 =================
        guard i.switchOn else { return .idle("开关没打开") }

        // 睡眠时改显示配置系统会拒绝，硬来还会把屏幕平白唤醒，所以等醒过来再说。
        guard !i.asleep else { return .idle("屏幕正在睡眠，不打扰它") }
        guard let id = i.builtinOnlineID else {
            return .idle("外接屏已接入，内屏本来就没开")
        }
        return AutoBuiltinPlan(kind: .disableBuiltin, displayID: id,
                               displayName: i.builtinOnlineName,
                               reason: "已接上 \(i.externalCount) 台外接屏")
    }

    /// 把「一台屏都查不到已经多久了」拼成理由后缀。
    ///
    /// 不进判定（判定只看屏幕亮没亮），只为复盘用：日志里能直接读出这是
    /// 「刚熄灭的那几秒」还是「已经这样十分钟了」。2026-09-28 那次要拿 `pmset`
    /// 的时间戳去减才算出 628 秒，而这个数当时正是定性的关键 —— 不该每次都靠手工对齐。
    private static func emptyDurationSuffix(_ i: AutoBuiltinInput) -> String {
        guard let empty = i.screensEmptyFor else { return "" }
        return "；一台屏都查不到已 \(Int(empty)) 秒"
    }

    /// 反手保护：刚把内屏开回来，短时间内不再判定要关掉它。
    ///
    /// 为什么需要：**我们自己的写入会改变判定输入**，构成自激环。2026-09-28 22:36
    /// 实机抓到的那一轮 ——
    ///
    ///     22:36:19 救援把内屏开回来（屏幕随之被叫醒）
    ///     22:36:20 外接屏的 DP 链路跟着恢复，重新上线
    ///     22:36:21 规则「有外接屏了就关内屏」→ 关掉
    ///     22:36:22 内屏一关，外接屏又掉线 → 判成黑屏 → 再开回来
    ///     22:36:23 又关
    ///
    /// 四秒内写了四次，用户看到的是两块屏一起闪。**只保护「关」这一个方向**：
    /// 两个方向的代价根本不对等 —— 「开内屏」是救命的（判错了用户正对着一块黑屏），
    /// 一秒都不该等；「关内屏」只是省一块面板，晚几秒毫无损失。所以这里只拦
    /// 「刚开回来又要关掉」这一种组合，`enableBuiltin` 永远原样放行，
    /// 「拔线必亮」这条硬承诺不受任何影响。
    private static func applyReverseSettle(_ plan: AutoBuiltinPlan,
                                           _ i: AutoBuiltinInput) -> AutoBuiltinPlan {
        guard plan.kind == .disableBuiltin else { return plan }
        guard let since = i.sinceBuiltinEnable,
              since < BuiltinRestoreTiming.reverseSettleDelay else { return plan }
        return AutoBuiltinPlan(
            kind: .idle, displayID: nil, displayName: "",
            reason: "刚在 \(String(format: "%.1f", since)) 秒前把内屏开回来，"
                  + "而这次的结论是关掉它（\(plan.reason)）—— 两者互为反手，"
                  + "先按住 \(Int(BuiltinRestoreTiming.reverseSettleDelay)) 秒，"
                  + "等这场由我们自己引起的配置重建散掉",
            deferredBySettle: true
        )
    }

    /// 用真实状态拼出输入，交给 `decide`。加 --auto-test 时打印的就是它。
    func autoBuiltinPlan() -> AutoBuiltinPlan {
        let list = displays(includeModes: false)
        let builtin = list.first { $0.isBuiltin }
        // 「挑内屏」这一步要排除占位屏和虚拟屏，否则「拔掉外接屏要把内屏开回来」
        // 这条规则会被一块随航残影挡住 —— 详见 `isPhantomDisplay` / `isVirtualDisplay`。
        let externalCount = list.filter { !$0.isBuiltin }.count

        // 「一台能看的屏都查不到」是什么时候开始的。只在真的空着时维护、一恢复就清零，
        // 于是这个时间戳天然表达「已经空了多少秒」。
        // ⚠️ 它**不参与判定**（判定只看屏幕亮没亮），只把时长写进理由文本供复盘。
        if externalCount == 0, builtin == nil {
            if screensEmptySince == nil { screensEmptySince = Date() }
        } else {
            screensEmptySince = nil
        }
        // 挑「内屏」那条记录：先认 id 与记住的内屏一致的那条，认不到才退回任意一条内置记录。
        // 多这一层是因为记录里可能同时存在被误标的内屏条目（老版本在显示器离线后
        // 查 CGDisplayIsBuiltin 拿到过错误结果），挑错会把外接屏当成内屏去开。
        let record = disabled.first { $0.value.isBuiltin && $0.key == knownBuiltinID }
            ?? disabled.first { $0.value.isBuiltin }

        // 救援时要挨个试的候选：历史内屏 id，再补上名字缓存里像内屏的。
        // 名字缓存排在最后 —— 它是纯启发，只配当最后的兜底。
        var known = knownBuiltinIDs
        for id in Self.builtinIDsFromNameCache() where !known.contains(id) { known.append(id) }

        return Self.decide(AutoBuiltinInput(
            switchOn: autoDisableBuiltinWhenExternal,
            asleep: displaysAsleep(),
            lidClosed: isLidClosed(),
            externalCount: externalCount,
            builtinOnlineID: builtin?.id,
            builtinOnlineName: builtin?.name ?? "",
            builtinDisabledID: record?.key,
            builtinDisabledName: record?.value.name ?? "",
            knownBuiltinIDs: known,
            screensEmptyFor: screensEmptySince.map { Date().timeIntervalSince($0) },
            screenLit: screenIsLit(),
            sinceBuiltinEnable: lastBuiltinEnableAt.map { Date().timeIntervalSince($0) }
        ))
    }

    /// 诊断用：反手保护还剩多少秒（`nil` = 没由本应用打开过内屏；0 = 窗口已过）。
    ///
    /// 只在「要不要关内屏」这一支上有意义 —— 开内屏那个方向不受保护。
    func reverseSettleRemainingSeconds() -> TimeInterval? {
        guard let at = lastBuiltinEnableAt else { return nil }
        return max(0, BuiltinRestoreTiming.reverseSettleDelay - Date().timeIntervalSince(at))
    }

    /// 诊断用：「状态刚形成」这道去抖还剩多少秒（`nil` = 当前不在「一台屏都查不到」的状态）。
    ///
    /// 和 `reverseSettleRemainingSeconds()` 分开两条打出来，是因为它们按住的**是不同的事**，
    /// 排查时要能分清这次没救是因为「空得太短」还是「刚自己动过手」。
    func rescueConfirmRemainingSeconds() -> TimeInterval? {
        guard let since = screensEmptySince else { return nil }
        return max(0, BuiltinRestoreTiming.rescueConfirmDelay - Date().timeIntervalSince(since))
    }

    // MARK: - 救援闸门：别让「救不回来」变成常驻发热

    /// 当前输入的指纹：在线显示器集合 + 屏幕睡眠态 + 合盖态。
    ///
    /// 这三个恰好就是 `decide` 判定「要不要救内屏」的全部依据，而且都很便宜
    /// （几次 CG 查询 + 一次 IORegistry 读），远低于一次 `scanDisplays()` ——
    /// 后者要枚举每台屏的**全部模式列表**。
    ///
    /// 用它当指纹还顺手解决一个自激问题：我们自己那次失败的「打开」也会触发一次
    /// 显示配置变化回调，但它改不动这三样，所以不会把自己重新点着。
    func rescueInputFingerprint() -> String {
        let ids = Self.onlineDisplayList().sorted().map(String.init).joined(separator: ",")
        return "\(ids)|\(displaysAsleep() ? "sleep" : "awake")|\(isLidClosed() ? "closed" : "open")"
    }

    /// 现在允许动手救内屏吗？
    ///
    /// 「开内屏」这条路是**无条件重试**的 —— 判定要开就真去开，失败就重试，巡检每
    /// 10 秒再来一轮。这对能救回来的状态是对的（拔线必亮屏），对**救不回来**的状态
    /// 却是灾难：
    ///
    /// 实测 2026-09-18：内屏连续 92 分钟一次都没开成，GUI 巡检和守护巡检每 20 秒
    /// 各试一轮，日志里 965 行有 944 行是同一条「1 个候选都没开成」。每次失败的代价
    /// 也不是一个 if：`setEnabled` 失败前要按 2.5 秒轮询在线列表，期间 RunLoop 每
    /// 80ms 醒一次，进程根本进不了空闲；再加上每轮都全量枚举一遍显示器模式列表。
    /// 结果是活动监视器里 743 的 12 小时电源（正常菜单栏应用是个位数）。
    ///
    /// 闸门的两条规则：
    ///   ① **指纹变了就立刻放行**并清零退避 —— 真拔线、真插上、开合盖、睡眠唤醒
    ///      都属于这一类，「拔线必亮」的硬承诺不受任何影响；
    ///   ② 指纹没变而上次又失败了，按连续失败次数退避（30/60/120/300 秒封顶）。
    ///      指纹没变意味着「同一份输入又算了一遍」，而前面那 900 多次已经给出过
    ///      同一个答案：开不成。
    func rescueGateAllowsAttempt(now: Date = Date()) -> Bool {
        let fp = rescueInputFingerprint()
        if fp != rescueFingerprint {
            rescueFingerprint = fp
            rescueFailStreak = 0
            rescueGateUntil = nil
            return true
        }
        if let until = rescueGateUntil, now < until { return false }
        return true
    }

    /// 试了一次、没成：记一级退避。
    func noteRescueAttemptFailed(now: Date = Date()) {
        rescueFailStreak += 1
        let i = min(rescueFailStreak - 1, BuiltinRestoreTiming.failBackoff.count - 1)
        rescueGateUntil = now.addingTimeInterval(BuiltinRestoreTiming.failBackoff[max(0, i)])
    }

    /// 成了：退避和失败日志的限频一起清零。
    func noteRescueAttemptSucceeded() {
        rescueFailStreak = 0
        rescueGateUntil = nil
        lastRescueFailLogAt = nil
    }

    /// 救援失败的日志限频。
    ///
    /// 头两次照打（现场最重要：失败到底发生在哪一步、候选是谁），之后最多每分钟
    /// 一条 —— 后面那些内容一模一样，写它们只是把日志刷干净、顺便耗点电。
    func logRescueFailure(_ text: String, now: Date = Date()) {
        if rescueFailStreak <= 2 {
            lastRescueFailLogAt = now
            ruleLog(text)
            return
        }
        if let last = lastRescueFailLogAt, now.timeIntervalSince(last) < 60 { return }
        lastRescueFailLogAt = now
        ruleLog(text)
    }

    /// 救援分支「按住」时的日志限频：同一条理由最多 5 分钟记一次。
    ///
    /// 为什么要记：不记的话，熄屏之后日志上一片空白 —— 事后既看不出软件「知道
    /// 这一刻没屏可看」，也看不出它为什么没动手；判据失灵会完全静默。
    /// 为什么要限频：巡检 10 秒一轮，不设上限一天能刷出几千行一模一样的内容。
    func shouldLogIdleRescue(now: Date = Date()) -> Bool {
        if let last = lastIdleRescueLogAt, now.timeIntervalSince(last) < 300 { return false }
        lastIdleRescueLogAt = now
        return true
    }

    /// 周期巡检这一轮能不能直接跳过。
    ///
    /// 巡检的职责只有一个：**兜底「配置变化通知丢了」**。通知丢了意味着确实发生过一次
    /// 显示配置变化却没喊我们 —— 而那种情况下指纹必然已经变了。所以指纹和上次得出
    /// 「不用动手」时一样时，再算一遍不会有新结论（`decide` 是纯函数）。
    ///
    /// 但不能无限跳（见 `maxPeriodicSkips`：同一份在线集合内部也可能翻转），
    /// 所以跳满 5 次就放行一次完整复算，一分钟内至少算一次。
    ///
    /// 附带效果：干掉了常态下每 10 秒一行的「巡检：检查完毕，无需动作」——
    /// 用户正常用着（外接屏 + 内屏关掉）时它一直在刷，一天上千行。
    func periodicCheckShouldSkip() -> Bool {
        guard lastIdleFingerprint == rescueInputFingerprint() else { return false }
        guard skippedPeriodicChecks < BuiltinRestoreTiming.maxPeriodicSkips else {
            skippedPeriodicChecks = 0
            return false
        }
        skippedPeriodicChecks += 1
        return true
    }

    /// 周期巡检的入口。
    func periodicRescueCheck() {
        // ① 最便宜的一档：内屏在线 / 合盖，一定不需要救援（只花几次 CG 查询）
        guard maybeNeedsRescue() else { return }
        // ② 这份输入刚算过、结论是「不用动手」→ 跳过（有上限，见 periodicCheckShouldSkip）
        if periodicCheckShouldSkip() { return }
        applyAutoBuiltinRule(force: true, source: "巡检", quiet: true)
    }

    /// 这一轮失败之后该用哪条重试链。
    ///
    /// 首次失败用完整链（拔线那一刻显示配置还在重建，值得一秒一秒试到 15 秒）；
    /// 已经在同一份输入上失败过了，就只留两次短试 —— 输入没变，上一次的答案
    /// 就是这一次的答案，没必要再烧 15 秒的空转轮询。
    private func rescueRetryChain() -> [TimeInterval] {
        if rescueFailStreak <= 1 && !lastEnableWasRejected {
            return BuiltinRestoreTiming.backoff
        }
        // 同一份输入已经连失败好几轮了：这个状态下不存在「再等等就好了」——
        // 能改变结果的只有一次显示配置变化（插拔、开合盖、唤醒），而那种情况
        // 一定会让指纹变化、闸门立刻放行。所以这里再补短链，只是把同一次空转
        // 乘以三（每轮 2.5 秒的轮询唤醒 + 一次显示器枚举）。
        if rescueFailStreak >= 5 { return [] }
        return BuiltinRestoreTiming.repeatBackoff
    }

    /// 按候选顺序把内屏开回来。返回是否真的开了。
    ///
    /// 候选是一个列表而不是一个 id：记录和历史都可能过期，而这条路的另一端
    /// 是「用户一块能看的屏都没有」。第一个候选（关闭记录里那条）几乎总是对的，
    /// 后面的只是保险 —— 试不中的 id 不对应任何显示器，只会干脆地失败。
    private func openBuiltin(plan: AutoBuiltinPlan, source: String) -> Bool {
        var ids = plan.candidateIDs
        if ids.isEmpty, let one = plan.displayID { ids = [one] }
        guard !ids.isEmpty else { return false }

        for (n, id) in ids.enumerated() {
            if setEnabled(id, true) {
                ruleLog("[\(source)] 已打开 \(plan.displayName)(id=\(id)) —— \(plan.reason)")
                return true
            }
            // 最后一个失败没必要再刷一行，下面统一报
            if n + 1 < ids.count {
                ruleLog("[\(source)] 候选 id=\(id) 没开成，换下一个（共 \(ids.count) 个）"
                        + detailSuffix())
            }
        }
        ruleLog("[\(source)] \(ids.count) 个候选都没开成（\(plan.reason)）" + detailSuffix())
        return false
    }

    /// 把「这次失败卡在哪一步」拼成日志后缀。
    ///
    /// 2026-09-18 那 15 小时里只有「1 个候选都没开成」这一句，既不知道是哪个 id、
    /// 也不知道卡在提交还是在等待 —— 于是根因只能靠猜。有了这个后缀，
    /// 下一次复现直接就能读出是哪一环。
    private func detailSuffix() -> String {
        guard let d = lastEnableFailureDetail else { return "" }
        return " —— \(d)"
    }

    /// 按规则办事。
    ///
    /// - Parameters:
    ///   - force: true 时忽略「外接屏有没有刚变化过」这一层，直接把当前该做的做掉
    ///     （用户刚打开开关、应用刚启动、或巡检时用）。
    ///   - source: 谁触发的。只进日志，事后对时间线用。
    ///   - quiet: 无事可做时不写日志。只给周期巡检用 —— 它每 10 秒一次，
    ///     常态下「检查完毕，无需动作」会一直刷屏（一次评估一行，一天上千行）。
    /// - Returns: 真的改动了显示配置才返回 true。
    @discardableResult
    func applyAutoBuiltinRule(force: Bool = false, source: String = "未标注",
                              quiet: Bool = false) -> Bool {
        // 「救内屏」这一支先过闸门，而且必须在 `autoBuiltinPlan()` **之前** ——
        // 那一步要枚举每台屏的全部模式列表，比闸门本身贵两个数量级。
        // 内屏在线时 `maybeNeedsRescue()` 直接否掉，连闸门都不用问（那是关内屏那一支）。
        let rescuePossible = maybeNeedsRescue()
        if rescuePossible, !rescueGateAllowsAttempt() { return false }

        let plan = autoBuiltinPlan()

        // ---- 被「先别动」的闸门按住的那一轮 ----
        // 两道闸门共用这一条出路：反手保护（刚自己开过内屏）和状态去抖（列表刚空掉）。
        // 它拿到的是 idle，但**不能**按普通 idle 处理：
        //   · 不记「已算过」—— 同一份输入再算一遍结论还是「按住」，而窗口一过就不是了。
        //     记了会让巡检按 maxPeriodicSkips 连跳 5 次（50 秒），那段时间里刚拔线的
        //     用户就一直黑着。
        //   · 到点自己再算一次，别干等下一个巡检周期（见 scheduleSettleRecheck）。
        if plan.deferredBySettle {
            lastIdleFingerprint = nil
            if !quiet || shouldLogIdleRescue() {
                ruleLog("[\(source)] \(plan.reason)")
            }
            scheduleSettleRecheck()
            return false
        }

        // ---- 该把内屏开回来：不设任何前置条件，**也不看开关** ----
        // 这不是「用户的一个动作」，而是一个必须修好的故障状态：用户面前没有屏幕，
        // 也没法打开菜单去点「重新扫描显示器」，只能等人来救。所以只要判定要开，
        // 每一次评估都真去开一次，失败就重试。
        //
        // 不看开关是 1.4.1 改的，见 `decide` 里那段：开关关着的人手动关掉内屏再拔线，
        // 同样会黑屏。开关管的是偏好，不是要不要救人。
        if plan.kind == .enableBuiltin {
            // 走到这里 externalCount 必然是 0（见 decide），别再枚举一次了 ——
            // 这行原来是 displays()，每次失败都白搭一次全量枚举。
            lastExternalPresent = false
            if openBuiltin(plan: plan, source: source) {
                lastBuiltinEnableAt = Date()     // 反手保护的计时起点
                noteRescueAttemptSucceeded()
                lastIdleFingerprint = nil
                return true
            }
            noteRescueAttemptFailed()
            // 试过又失败 → 不记「已算过」：同一份输入的节奏交给闸门按退避决定，
            // 记成 idle 就等于连退避重试的机会都没了
            lastIdleFingerprint = nil
            // 系统干脆拒绝了那个 id（它现在不是一台显示器）时，长重试链纯属空转：
            // 这条 id 要重新有效只能靠显示配置变化，而那时指纹会变、闸门会放行。
            scheduleBuiltinRestore(step: 0, chain: rescueRetryChain())
            return false
        }

        // 这一轮没打算动手（内屏在位 / 合盖 / 开关关着 / 还没到边缘）→ 记下这算过，
        // 周期巡检在指纹不变时就不重复算了
        lastIdleFingerprint = rescueInputFingerprint()

        guard autoDisableBuiltinWhenExternal else {
            lastExternalPresent = nil       // 开关关了就别留着旧记忆，免得下次打开时误判
            return false
        }

        // ---- 其余情况：屏幕睡眠时一律按兵不动，而且**不更新记忆** ----
        // 不更新记忆这点很关键：假设接上外接屏的那一刻屏幕正好睡着，若把这轮记成
        // 「已处理」，醒来后 prev == hasExternal，就再也没人去关内屏了。
        if displaysAsleep() {
            if force, !quiet { ruleLog("[\(source)] 屏幕睡眠中，本轮跳过") }
            return false
        }

        let hasExternal = displays(includeModes: false).contains { !$0.isBuiltin }
        let prev = lastExternalPresent
        lastExternalPresent = hasExternal

        // 关内屏只在外接屏「刚接上」的那一下动手，平时保持安静 ——
        // 这样用户临时把内屏开回来干活，不会被规则立刻打回去。
        let edge = force || prev == nil || prev != hasExternal
        guard edge else { return false }
        if force, plan.kind == .idle {
            // 救援分支的「按住」也要留痕：否则熄屏之后日志上一片空白，事后分不清是
            // 「判定为不用救」还是「判定失灵了」—— 2026-09-19 就卡在这个盲区里反复排查，
            // 只能靠反推。巡检每 10 秒一次，所以这里必须限频（见 `shouldLogIdleRescue`）。
            if !quiet || (rescuePossible && shouldLogIdleRescue()) {
                ruleLog("[\(source)] 检查完毕，无需动作（\(plan.reason)）")
            }
            return false
        }
        guard plan.kind == .disableBuiltin, let id = plan.displayID else { return false }

        let ok = setEnabled(id, false, name: plan.displayName)
        ruleLog("[\(source)] "
                + (ok ? "已关闭 \(plan.displayName)(id=\(id))" : "关闭 \(plan.displayName)(id=\(id)) 失败")
                + " —— \(plan.reason)")
        return ok
    }

    // MARK: - 退出前把内屏还给用户

    /// 退出前把内屏还回来 —— 「不再需要救援进程」的支点就在这里。
    ///
    /// 1.4.3 及更早靠一个常驻的无界面进程守着「App 不在 + 内屏关着」这个状态。
    /// 代价是多一个后台进程、一份 `.app` 外的可执行副本，以及用户对「来路不明的
    /// 常驻程序」的疑虑（有人真的去「隐私与安全性」里怀疑过它）。
    ///
    /// 换个角度就简单得多：**根本不要留下这个状态**。退出这一刻把被本应用关掉的
    /// 内屏还回去，那么「拔线时内屏亮不亮」这个问题就不存在了 —— 它本来就是亮的。
    ///
    /// 判据比 `decide` 更直接：只看「内屏是不是正被我们关着」，**不看有没有外接屏**。
    /// `decide` 在有外接屏时会答「内屏本来就该关着」——那是运行期的偏好，只对
    /// 「还有规则在值守」的时候成立。退出之后没有任何规则会再兜底，留着关着的
    /// 内屏就是留一颗黑屏的雷：用户拔线时内屏本该亮起，却因为应用已经退出而无人接手。
    ///
    /// 合盖时跳过：clamshell 下内屏不在线是**正常的**，开盖系统会自己亮。
    /// 这一条同时替「合盖 + 外接屏」的用户省掉一次无谓的显示配置写入。
    ///
    /// - Returns: 真的改动了显示配置才返回 true。
    @discardableResult
    func restoreBuiltinBeforeQuit() -> Bool {
        guard !isLidClosed() else {
            ruleLog("[退出] 合盖状态，内屏不在线属正常，跳过归还")
            return false
        }

        // 内屏 id 优先取「已关闭」记录里那条 —— 那是本应用亲手关的，最可信。
        // 记录没有时退回「记住的内屏 id 且它此刻不在线」：升级换代、记录被清过，
        // 都可能只剩这一条线索，而这里判断错的代价是一块黑屏。
        let online = onlineIDs()
        var target: CGDirectDisplayID?
        var name = "内置屏"
        if let rec = disabled.first(where: { $0.value.isBuiltin }) {
            target = rec.key
            name = rec.value.name
        } else if let remembered = knownBuiltinID, !online.contains(remembered) {
            target = remembered
        }
        guard let id = target else { return false }

        // 记录可能已经陈旧（内屏其实在线）—— 那种情况什么都不用改，只把记录清掉。
        // 不清的话下次启动会拿这条陈旧记录去关一台不该关的屏。
        if online.contains(id) {
            disabled.removeValue(forKey: id)
            saveDisabled()
            ruleLog("[退出] 内屏已在线，无需归还（顺手清掉陈旧记录）")
            return false
        }

        // setEnabled 成功时内部会自己把关闭记录删掉（见 DisplayManager+Power）。
        let ok = setEnabled(id, true, name: name)
        ruleLog("[退出] "
                + (ok ? "已把内屏还给用户（\(name), id=\(id)）—— 退出后不留黑屏的雷"
                      : "归还内屏失败（\(name), id=\(id)）—— 拔线前请先手动打开内屏"))
        return ok
    }

    // MARK: - 打开内屏失败后的重试

    private func scheduleBuiltinRestore(step: Int, chain: [TimeInterval]) {
        if step == 0 { restoreChain += 1 }
        let myChain = restoreChain

        guard step < chain.count else {
            // 空链（连失败够多轮）= 不再连打，节奏完全交给退避闸门
            if !chain.isEmpty { ruleLog("重试 \(chain.count) 次仍未成功，交给巡检继续兜底") }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + chain[step]) { [weak self] in
            // 不检查开关：重试只可能是在救内屏（见 applyAutoBuiltinRule 开头）
            guard let self, myChain == self.restoreChain else { return }
            // 重新判定：也许这期间内屏已经被系统或用户打开了
            let plan = self.autoBuiltinPlan()
            if plan.deferredBySettle {
                // 不是「不需要救」，而是「这个状态刚形成，还不到时候」—— 交回给去抖那条
                // 到点复算，重试链就到此为止（继续留在链上只会一遍遍撞同一道闸门）。
                self.ruleLog("重试前复查：\(plan.reason)")
                self.lastIdleFingerprint = nil
                self.scheduleSettleRecheck()
                return
            }
            guard plan.kind == .enableBuiltin else {
                self.ruleLog("重试前复查：内屏已不需要打开，停止重试")
                return
            }
            // 换下一轮时照样把所有候选过一遍 —— id 变了也能认出来
            if self.openBuiltin(plan: plan, source: "重试第 \(step + 1) 次") {
                self.noteRescueAttemptSucceeded()
                return
            }
            self.scheduleBuiltinRestore(step: step + 1, chain: chain)
        }
    }

    // MARK: - 「先别动」那两道闸门的到点复算

    /// 闸门窗口一过，立刻把判定重算一次。
    ///
    /// 为什么不交给下一次巡检：巡检间隔 10 秒，而两道窗口分别是 4 秒和 3 秒 —— 不走这条
    /// 捷径的话，「刚插上外接屏又立刻拔线」和「真拔线」的用户都要对着黑屏多等一个巡检
    /// 周期。代价只是一个延后几秒的主线程回调，比开一条重试链便宜得多。
    ///
    /// 两道窗口各算各的剩余时间，**取最早到期的那个**回来复算：早回来一次只是再判一遍
    /// （另一道还没过就再排一次），比押错窗口要安全。只有一道在计时时就是它自己。
    private func scheduleSettleRecheck() {
        var waits: [TimeInterval] = []
        if let at = lastBuiltinEnableAt {
            waits.append(max(0, BuiltinRestoreTiming.reverseSettleDelay
                                - Date().timeIntervalSince(at)))
        }
        if let since = screensEmptySince {
            waits.append(max(0, BuiltinRestoreTiming.rescueConfirmDelay
                                - Date().timeIntervalSince(since)))
        }
        guard let remaining = waits.min() else { return }
        let wait = remaining + 0.3
        settleRecheckChain += 1
        let myChain = settleRecheckChain
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            // 期间又动过一次手的话，这条已经过期了（新的那次自己会排一条）。
            guard let self, myChain == self.settleRecheckChain else { return }
            self.applyAutoBuiltinRule(force: true, source: "静默期到期", quiet: true)
        }
    }

    // MARK: - 低频兜底巡检

    /// 低频兜底巡检。
    ///
    /// 正常的触发点是「配置变化」通知，但通知有丢的可能（系统正在切换配置、
    /// 应用刚启动还没注册、或者干脆没发）。而这个功能失效的代价是黑屏，
    /// 所以再加一层兜底：每 10 秒看一眼，**只有真的处于「没有外接屏、内屏却不在线」
    /// 这个故障态时才动手**，其余时候这次检查什么也不做。
    ///
    /// 1.4.1 起不再要求「自动关内屏」开关打开 —— 救援和那个偏好是两回事
    /// （见 `decide`），关着开关的人一样可能黑屏。只在机器根本没有内屏
    /// （Mac mini / Studio 这类）时才不装这个定时器。
    ///
    /// 定时器只做最便宜的两道判断（内屏在线？这份输入评估过吗？），
    /// 真需要全量枚举的情况交给 `periodicRescueCheck`。理由见它上面那段。
    func startSafetyMonitor() {
        guard safetyTimer == nil, !knownBuiltinIDs.isEmpty else { return }
        let t = Timer(timeInterval: BuiltinRestoreTiming.monitorInterval, repeats: true) { [weak self] _ in
            self?.periodicRescueCheck()
        }
        // .common 模式：菜单跟踪、拖动期间也照常触发（默认模式会被菜单卡住）
        RunLoop.main.add(t, forMode: .common)
        safetyTimer = t
    }

    /// 停掉周期巡检。**只有一个正当用途：指挥权交接。**
    ///
    /// 手动启动的实例确定要把位置让给 launchd 那份之后，它在自己退出的这几百毫秒
    /// 里已经救不了任何人了，但巡检表还在跑 —— 于是同一份故障会同时被两个实例
    /// 各算一遍（实测两边都会失败：同一时刻只有一个进程能提交显示配置）。
    /// 1.4.3 那会儿 GUI 和救援守护同时巡检，日志里 「[巡检]」和「[守护·巡检]」
    /// 交替出现、每 20 秒烧掉两轮空转，就是这幅景象。
    ///
    /// 交接失败（`⑥` 那条路：launchd 迟迟不来、本实例继续运行）时**不要**调它 ——
    /// 那时我们仍是唯一在值守的人，停掉巡检等于把「拔线必亮」交给运气。
    func stopSafetyMonitor() {
        safetyTimer?.invalidate()
        safetyTimer = nil
    }

    /// 巡检的初筛：内屏在线 → 一定不需要救援。只看在线列表，不看模式列表。
    ///
    /// 顺带把「合盖」也挡在这里。合盖时内屏会被 clamshell 摘掉，状态看着像故障，
    /// 但那不是故障 —— 见 `isLidClosed`。
    private func maybeNeedsRescue() -> Bool {
        if onlineIDs().contains(where: { CGDisplayIsBuiltin($0) != 0 }) { return false }
        return !isLidClosed()
    }

    // 这里是唯一一处「刻意不接开关」的地方：1.4.1 起巡检和「自动关内屏」这个偏好
    // 无关，关了开关也要继续跑（关掉开关的人一样可能黑屏）。
    // stopSafetyMonitor 只服务一个场景 —— 指挥权交接，见它自己的注释。
}
