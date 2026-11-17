import Foundation

/// 所有 `UserDefaults` 键集中在这里。
///
/// **字符串值一个都不能改。** 它们已经落在用户的偏好文件里，改了就等于把「已关闭
/// 显示器」的记录、记住的内屏 id、名字缓存全部丢掉 —— 而这个功能的失败形态是
/// 用户面前一块黑屏、菜单里连它的卡片都没有。所以这里只做收口，值一律保持原样，
/// 包括早期版本留下的单值键。
enum DefaultsKey {
    /// 被本应用关闭的显示器记录（id -> 记录），见 `DisplayManager.disabled`
    static let disabledDisplays = "disabledDisplays"
    /// 记住的内屏 displayID（1.4.0 及更早的单值形式，读取时仍要兼容）
    static let knownBuiltinDisplayID = "knownBuiltinDisplayID"
    /// 记住的内屏 displayID 历史（1.4.1 起的多值形式）
    static let knownBuiltinDisplayIDs = "knownBuiltinDisplayIDs"
    /// 显示器名称缓存（id -> 名字）。显示器离线后 CoreGraphics 查不到名字，靠它兜底
    static let displayNames = "displayNames"
    /// 分辨率菜单是否展示全部档位
    static let showAllResolutions = "showAllResolutions"
    /// 有外接屏时自动关闭内置屏
    static let autoDisableBuiltinWhenExternal = "autoDisableBuiltinWhenExternal"
    /// 外接屏亮度跟随环境光（内置屏 ALC 亮度镜像，见 AmbientLight）
    static let autoBrightnessExternals = "autoBrightnessExternals"
    /// 接管键盘 F1 / F2 亮度键（需要辅助功能权限，见 BrightnessKeyMonitor）
    static let brightnessKeys = "brightnessKeys"
    /// 连「普通按键通道」的标准 F1 / F2 一起接管。
    ///
    /// 和 `brightnessKeys` 分开存：主开关表达「想不想要这个功能」，这一项表达
    /// 「要不要连普通 F1/F2 也一起吞」。第三方键盘（F 行按标准功能键发的那些）
    /// 没有它就没反应，而苹果键盘完全不需要它（见 BrightnessKeyMonitor 的两条通道）。
    static let brightnessKeysFunctionRow = "brightnessKeysFunctionRow"
    /// 每台显示器记住的分辨率（EDID 三要素 -> 档位），重新上线时恢复
    static let rememberedModes = "rememberedModes"
    /// 屏幕圆角：在每块屏的四个角盖一层黑色圆角（见 `ScreenCorners`）
    static let screenCorners = "screenCorners"
    /// 圆角半径占屏幕宽度的比例。存比例而不是点数，是为了让不同尺寸的屏观感一致 ——
    /// 详细理由见 `ScreenCorners.defaultScale`。
    static let screenCornerScale = "screenCornerScale"
    /// 圆角曲线的形状（`CornerShape` 的 `rawValue`）。存字符串而不是索引：
    /// 以后往枚举**中间**插一档时，索引会让老用户的设置悄悄跳到另一档。
    static let screenCornerShape = "screenCornerShape"
}
