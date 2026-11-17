import AppKit
import CoreGraphics

extension AppDelegate {
    // MARK: - 菜单构建

    func build(_ menu: NSMenu) {
        menu.removeAllItems()
        resolutionModes.removeAll()
        var cards = cardModels()
        // 开发用：把卡片数凑到指定值，用来核对翻页（真机上凑不出那么多显示器）
        if let fake = debugFakeCardCount, !cards.isEmpty, fake > cards.count {
            let originals = cards
            while cards.count < fake { cards.append(originals[cards.count % originals.count]) }
        }
        // 开发用：把某几张卡当成「已关闭」来画（核对外观用，不碰真实硬件）
        for i in debugForceOffIndices where i >= 0 && i < cards.count {
            cards[i] = cards[i].asOff()
        }
        let panelW = CardsRowView.panelWidth(count: max(cards.count, 1))

        let detailID = settingsDisplayID ?? debugPresetSettingsID
        if let id = detailID, let card = cards.first(where: { $0.id == id }) {
            buildDetailPage(menu, card, panelWidth: panelW)
        } else {
            buildMainPage(menu, cards, panelWidth: panelW)
        }
    }

    /// 主面板：一排显示器卡片（每张卡自带亮度 / 开启 / HiDPI）+ 全局开关 + 底部入口。
    ///
    /// 卡片是**横排**的，而且被关掉的屏同样占一张卡 —— 它的「开启」是关着的，
    /// 点一下就在原地开回来。以前关掉的屏会被挪到菜单底部单独列一行，
    /// 那块屏就从「一排卡片」里消失了，看起来很别扭。
    private func buildMainPage(_ menu: NSMenu, _ cards: [CardsRowView.Card], panelWidth: CGFloat) {
        guard !cards.isEmpty else {
            addDisabled(menu, "未检测到显示器")
            menu.addItem(.separator())
            menu.addItem(autoBuiltinItem(panelWidth: panelWidth))
            menu.addItem(autoBrightnessItem(panelWidth: panelWidth))
            menu.addItem(brightnessKeysItem(panelWidth: panelWidth))
            addFunctionRowItemIfRelevant(menu, panelWidth: panelWidth)
            menu.addItem(cornerItem(panelWidth: panelWidth))
            if ScreenCorners.shared.isEnabled {
                menu.addItem(cornerSizeItem())
                menu.addItem(cornerShapeItem())
            }
            menu.addItem(.separator())
            menu.addItem(refreshItem())
            addFooterItems(menu)
            return
        }

        let row = CardsRowView(frame: NSRect(x: 0, y: 0, width: panelWidth,
                                             height: CardsRowView.rowHeight))
        row.configure(cards: cards, keepingPage: cardPage,
                      modes: resolutionModes,
                      sliderTarget: self, sliderAction: #selector(brightnessChanged(_:)),
                      resolutionTarget: self, resolutionAction: #selector(resolutionChanged(_:)))
        row.onSliderRelease = { [weak self] id in self?.flushBrightness(displayID: id) }
        row.onResolutionRelease = { [weak self] id, index in
            self?.applyResolution(displayID: id, index: index)
        }
        let item = NSMenuItem(title: "显示器", action: #selector(cardsRowClicked(_:)),
                              keyEquivalent: "")
        item.target = self
        item.view = row
        menu.addItem(item)
        cardsRow = row
        // 数值标签登记下来，「写入无应答」才能就地显示在卡片上
        sliderLabels = row.valueLabels

        menu.addItem(.separator())
        menu.addItem(autoBuiltinItem(panelWidth: panelWidth))
        menu.addItem(autoBrightnessItem(panelWidth: panelWidth))
        menu.addItem(brightnessKeysItem(panelWidth: panelWidth))
        addFunctionRowItemIfRelevant(menu, panelWidth: panelWidth)
        menu.addItem(cornerItem(panelWidth: panelWidth))
        if ScreenCorners.shared.isEnabled {
            menu.addItem(cornerSizeItem())
            menu.addItem(cornerShapeItem())
        }
        menu.addItem(.separator())
        menu.addItem(refreshItem())
        addFooterItems(menu)
    }

    /// 主开关关着时不放这一项：那时 F1 / F2 已经交回系统，
    /// 再摆一个「要不要吞 F1 / F2」的开关只会让人困惑（面板也白长 40pt）。
    private func addFunctionRowItemIfRelevant(_ menu: NSMenu, panelWidth: CGFloat) {
        guard DisplayManager.shared.brightnessKeysEnabled else { return }
        menu.addItem(functionRowItem(panelWidth: panelWidth))
    }

    /// 详情页：一张横幅 + 卡片上放不下的那些（完整分辨率列表 / DDC 重检 / 忘记）。
    ///
    /// 亮度、分辨率滑块、开启、HiDPI 都已经在那张屏自己的卡片上了，这里不重复放 ——
    /// 同一个开关出现在两个地方，用户会以为它们是两件事。
    /// 详情页是「补充」，不是「另一套控件」。
    private func buildDetailPage(_ menu: NSMenu, _ card: CardsRowView.Card, panelWidth: CGFloat) {
        let back = NSMenuItem(title: "返回显示器列表", action: #selector(backToMainPage(_:)),
                              keyEquivalent: "")
        back.target = self
        let backView = BackRowView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 30))
        backView.rowWidth = panelWidth
        back.view = backView
        menu.addItem(back)

        let header = DetailHeaderView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 78))
        header.configure(card: card, width: panelWidth)
        let headerItem = NSMenuItem(title: card.title, action: nil, keyEquivalent: "")
        headerItem.view = header
        menu.addItem(headerItem)

        menu.addItem(.separator())
        addAdvancedItems(to: menu, for: card)
        menu.addItem(.separator())
        addFooterItems(menu)
    }

    private func refreshItem() -> NSMenuItem {
        let item = NSMenuItem(title: "重新扫描显示器", action: #selector(doRefresh), keyEquivalent: "r")
        item.target = self
        item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        return item
    }

    /// 底部入口：关于 / 主页 / 退出（两层共用，免得详情页像个死胡同）
    private func addFooterItems(_ menu: NSMenu) {
        let about = NSMenuItem(title: "关于 \(AppInfo.displayName)", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        about.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        menu.addItem(about)

        let repo = NSMenuItem(title: "打开项目主页", action: #selector(openRepo), keyEquivalent: "")
        repo.target = self
        repo.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        menu.addItem(repo)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 \(AppInfo.name)",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    // MARK: - 卡片模型

    /// 菜单里那一排卡片。**在线和被关掉的屏一起排**，顺序是
    /// 内屏（不论开关）→ 外接屏（不论开关），编号也按这个顺序给。
    ///
    /// 把两类屏放进同一张列表里是有意的：关掉的屏不该从那一排里消失，
    /// 否则「关掉内屏」之后菜单里就只剩外接屏，看不见自己刚关了什么。
    private func cardModels() -> [CardsRowView.Card] {
        let mgr = DisplayManager.shared
        let list = mgr.displays()
        let disabledSorted = mgr.disabled.sorted { $0.key < $1.key }
        var cards: [CardsRowView.Card] = []
        var externalIndex = 0

        func nextExternalTitle(isBuiltin: Bool) -> String {
            if isBuiltin { return "内置显示器" }
            externalIndex += 1
            return "外接显示器 \(externalIndex)"
        }

        func online(_ d: DisplayItem) -> CardsRowView.Card {
            let brightness = mgr.brightness(of: d)
            let note = brightness == nil
                ? (d.isBuiltin ? "内置屏未提供亮度接口" : (mgr.ddcNote(for: d) ?? "未知原因"))
                : nil
            let hidpi = mgr.isHiDPI(d)
            // 档位表顺手存一份给「松手切模式」用：这里算的和滑块上摆的是同一份，
            // 不然下标对不上，拖到哪一档就切错
            let steps = resolutionSteps(d)
            resolutionModes[d.id] = steps
            return CardsRowView.Card(
                id: d.id,
                title: nextExternalTitle(isBuiltin: d.isBuiltin),
                model: d.name,
                spec: specLine(d),
                isBuiltin: d.isBuiltin,
                isMain: d.isMain,
                aspect: aspect(width: d.logicalWidth, height: d.logicalHeight),
                isOn: true,
                brightness: debugFakeBrightness ?? brightness,
                note: note,
                hidpi: hidpi,
                hidpiAvailable: mgr.hidpiToggle(d) != nil,
                resolution: "\(d.logicalWidth) × \(d.logicalHeight)",
                resolutionCount: steps.count,
                resolutionIndex: steps.firstIndex {
                    $0.width == d.logicalWidth && $0.height == d.logicalHeight
                        && ($0.pixelWidth > $0.width) == hidpi
                } ?? 0,
                resolutionHiDPI: hidpi
            )
        }

        func offline(_ id: CGDirectDisplayID, _ rec: DisabledDisplay) -> CardsRowView.Card {
            CardsRowView.Card(
                id: id,
                title: nextExternalTitle(isBuiltin: rec.isBuiltin),
                model: rec.name,
                spec: rec.specLine,
                isBuiltin: rec.isBuiltin,
                isMain: false,
                aspect: aspect(width: rec.logicalWidth, height: rec.logicalHeight),
                isOn: false,
                brightness: rec.brightness,
                note: rec.brightness == nil ? "关闭前的亮度没有记录" : nil,
                hidpi: rec.hidpi,
                hidpiAvailable: false,
                resolution: "\(rec.logicalWidth) × \(rec.logicalHeight)",
                resolutionCount: 1,
                resolutionIndex: 0,
                resolutionHiDPI: rec.hidpi
            )
        }

        for d in list where d.isBuiltin { cards.append(online(d)) }
        for (id, rec) in disabledSorted where rec.isBuiltin { cards.append(offline(id, rec)) }
        for d in list where !d.isBuiltin { cards.append(online(d)) }
        for (id, rec) in disabledSorted where !rec.isBuiltin { cards.append(offline(id, rec)) }
        return cards
    }

    /// 分辨率滑块上的档位。
    ///
    /// 菜单里那份「常见档位」有三十多档（这台机器上的外接屏实测 36 档），
    /// 做成滑块就是满屏小点、每格 4pt，根本拖不准 —— 那不是滑块该干的事。
    /// 所以滑块只收**和面板原生比例一致**的那些档：一块 16:9 的屏就是
    /// 1024×576 / 1280×720 / … / 3840×2160 这么十来档，
    /// 跟系统设置里那排「更大文字 ↔ 更多空间」是同一个意思。
    ///
    /// 同一逻辑尺寸有 HiDPI 和非 HiDPI 两版时留 HiDPI：同一块屏上总是清晰的那一版
    /// 更合理。真要 1:1 的原始分辨率，详情页里有完整列表。
    ///
    /// 非 private：`--modes` 那条排查命令就是调它打印档位的。
    func resolutionSteps(_ d: DisplayItem) -> [CGDisplayMode] {
        let curated = DisplayManager.shared.uniqueModes(d)
        let native = Double(d.pixelWidth) / Double(max(d.pixelHeight, 1))

        /// 逻辑宽 → 挑中的那一档（比例一致时，宽度就能定位一档）
        var picked: [Int: CGDisplayMode] = [:]
        for m in curated {
            let a = Double(m.width) / Double(max(m.height, 1))
            guard abs(a - native) / native < 0.02 else { continue }
            if let exist = picked[m.width] {
                if m.pixelWidth > exist.pixelWidth { picked[m.width] = m }
            } else {
                picked[m.width] = m
            }
        }
        var steps = picked.values.sorted { $0.width < $1.width }

        // 比例一个都没命中（很冷门的面板）：退回常见档位列表，别让滑块空掉
        if steps.count < 2 {
            var byWidth: [Int: CGDisplayMode] = [:]
            for m in curated where byWidth[m.width] == nil || m.pixelWidth > byWidth[m.width]!.pixelWidth {
                byWidth[m.width] = m
            }
            steps = byWidth.values.sorted { $0.width < $1.width }
        }
        return steps
    }

    /// 面板规格「5120 × 2880 · 60 Hz」。
    ///
    /// 刻意用**物理**分辨率：当前逻辑分辨率由分辨率滑块那一行说，
    /// 这里再说一遍就是同一句话重复两遍（还只隔三行）。
    private func specLine(_ d: DisplayItem) -> String {
        var s = "\(d.pixelWidth) × \(d.pixelHeight)"
        if let hz = CGDisplayCopyDisplayMode(d.id)?.refreshRate, hz >= 1 {
            s += " · \(Int(hz.rounded())) Hz"
        }
        return s
    }

    /// 缩略图里那块屏的长宽比，跟着真实分辨率走 —— 带鱼屏一眼就认得出来
    private func aspect(width: Int, height: Int) -> CGFloat {
        guard width > 0, height > 0 else { return 16.0 / 9.0 }
        return CGFloat(width) / CGFloat(height)
    }

    /// 「有外接屏时自动关闭内置屏」。
    ///
    /// 放在主面板而不是塞进某台显示器的卡片里，是因为它管的是「两台屏之间的关系」，
    /// 不属于任何单独一台屏。
    private func autoBuiltinItem(panelWidth: CGFloat) -> NSMenuItem {
        let on = DisplayManager.shared.autoDisableBuiltinWhenExternal
        let row = ToggleRowView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 40))
        row.configure(title: "有外接屏时自动关闭内置屏",
                      subtitle: "接上外接屏就关掉笔记本内屏，拔掉后自动开回来",
                      on: on, width: panelWidth)
        let mi = NSMenuItem(title: "有外接屏时自动关闭内置屏",
                            action: #selector(toggleAutoBuiltin(_:)), keyEquivalent: "")
        mi.target = self
        mi.state = on ? .on : .off
        mi.view = row
        mi.toolTip = "接上外接显示器就关掉笔记本内屏，拔掉后自动开回来"
        return mi
    }

    /// 「外接屏亮度跟随环境光」。
    ///
    /// 传感器读数来自系统对内置屏的环境光补偿（见 AmbientLight 的说明），
    /// 映射后同步到所有在线外接屏。需要内置屏在线才有读数；内置屏被
    /// 「自动关内屏」关掉时自动降级为保持当前亮度，不用用户操心。
    private func autoBrightnessItem(panelWidth: CGFloat) -> NSMenuItem {
        let mgr = DisplayManager.shared
        let on = mgr.autoBrightnessExternals
        let row = ToggleRowView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 40))
        row.configure(title: "外接屏亮度跟随环境光",
                      subtitle: "借助笔记本环境光传感器，所有外接屏同步自动调节",
                      on: on, width: panelWidth)
        let mi = NSMenuItem(title: "外接屏亮度跟随环境光",
                            action: #selector(toggleAutoBrightness(_:)), keyEquivalent: "")
        mi.target = self
        mi.state = on ? .on : .off
        mi.view = row
        mi.toolTip = "根据环境光线自动调节所有外接显示器的亮度"
        return mi
    }

    /// 「用键盘 F1 / F2 调亮度」。
    ///
    /// 这是整个应用**唯一需要系统权限**的功能：亮度键走的是系统事件通道，
    /// 想拦下来只能建事件监听，而事件监听从 macOS 10.15 起必须授予
    /// 「辅助功能」权限（MonitorControl / BetterDisplay 也都是这套）。
    ///
    /// 所以状态那一行必须把「没授权」直说 —— 让用户按了键发现没反应再回来猜，
    /// 比多一行字糟糕得多。
    private func brightnessKeysItem(panelWidth: CGFloat) -> NSMenuItem {
        let mgr = DisplayManager.shared
        let on = mgr.brightnessKeysEnabled
        let row = ToggleRowView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 40))
        row.configure(title: "用键盘 F1 / F2 调亮度",
                      subtitle: mgr.brightnessKeysStateLine(),
                      on: on, width: panelWidth)
        let mi = NSMenuItem(title: "用键盘 F1 / F2 调亮度",
                            action: #selector(toggleBrightnessKeys(_:)), keyEquivalent: "")
        mi.target = self
        mi.state = on ? .on : .off
        mi.view = row
        mi.toolTip = "接管键盘上的亮度键（F1 变暗 / F2 变亮），按鼠标所在的那台显示器调。"
            + "需要辅助功能权限；不授权时 F1 / F2 保持系统原生行为。"
        return mi
    }

    /// 「屏幕圆角」。
    ///
    /// 纯观感功能：在每块屏的四个角盖一层黑色圆角，让外接屏看起来像 MacBook Pro 的
    /// 圆角面板（见 `ScreenCorners`）。
    ///
    /// 它**不碰任何显示配置** —— 打开只是多了四块透明小窗口，关掉就是撤掉它们。
    /// 所以既不需要权限，也不需要「生效前先问你」这类确认。
    private func cornerItem(panelWidth: CGFloat) -> NSMenuItem {
        let corners = ScreenCorners.shared
        let on = corners.isEnabled
        let row = ToggleRowView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 40))
        row.configure(title: "屏幕圆角",
                      subtitle: on
                          ? "已打开 · " + corners.sizeLabel()
                          : "给每块屏的四个角加圆角，像 MacBook Pro 的圆角面板",
                      on: on, width: panelWidth)
        let mi = NSMenuItem(title: "屏幕圆角",
                            action: #selector(toggleScreenCorners(_:)), keyEquivalent: "")
        mi.target = self
        mi.state = on ? .on : .off
        mi.view = row
        mi.toolTip = "在每块屏幕的四个角盖一层黑色圆角。不影响显示配置，关掉即刻恢复。"
        return mi
    }

    /// 「圆角大小」子菜单。**只在开关打开时出现** —— 关着的时候调它看不到任何变化，
    /// 摆在那儿只会让人以为没生效。
    ///
    /// 用 `tag` 传档位下标（而不是 `representedObject` 塞 Double）：`tag` 是 Int，
    /// 在菜单项这条路径上最不容易出类型转换的意外，且和 `ScreenCorners.presets` 一一对应。
    private func cornerSizeItem() -> NSMenuItem {
        let corners = ScreenCorners.shared
        let item = NSMenuItem(title: "圆角大小", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
        let sub = NSMenu()
        for (i, preset) in ScreenCorners.presets.enumerated() {
            let mi = NSMenuItem(title: preset.title,
                                action: #selector(setCornerScale(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = i
            mi.state = abs(corners.scale - preset.scale) < 0.0005 ? .on : .off
            sub.addItem(mi)
        }
        item.submenu = sub
        return item
    }

    /// 「圆角形状」子菜单。结构同「圆角大小」，只在开关打开时出现。
    ///
    /// 选项存在的理由：**「生硬」到什么程度是可感的个人判断**，不是能靠公式定下来的。
    /// 有人要「折角消失就好」，有人要「整颗角都像苹果图标」—— 与其替用户拍一个，
    /// 不如三档摆出来让他当场切（切换立刻重铺，不用重启）。
    private func cornerShapeItem() -> NSMenuItem {
        let corners = ScreenCorners.shared
        let item = NSMenuItem(title: "圆角形状", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "point.topleft.down.to.point.bottomright.curvepath",
                             accessibilityDescription: nil)
        let sub = NSMenu()
        for (i, shape) in CornerShape.allCases.enumerated() {
            let mi = NSMenuItem(title: shape.title,
                                action: #selector(setCornerShape(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = i
            mi.state = corners.shape == shape ? .on : .off
            sub.addItem(mi)
        }
        item.submenu = sub
        return item
    }

    /// 「接管标准功能键 F1 / F2」——只在主开关打开时出现。
    ///
    /// **为什么需要它。** 同一句「按 F1」，不同键盘走的路完全不一样：
    /// 苹果键盘默认把 F 行当媒体键发（走 `NX_SYSDEFINED`），而多数第三方键盘
    /// 把 F 行当**标准功能键**发（走普通按键，`keyCode=122/120`）。系统设置里那句
    /// 「将 F1、F2 等键用作标准功能键」只管苹果键盘，拨它对第三方的没有任何作用。
    ///
    /// 2026-09-27 真机上就是这么栽的：权限、监听、键码解析、目标屏**全都正常**，
    /// 只是按键压根没走我们接的那条通道 —— 应用日志写着「已接管」而按下去毫无反应。
    ///
    /// 代价很小，但要说清楚：打开后不带修饰键的普通 F1 / F2 会被**同时**交给
    /// 本应用和别的应用 —— 这条通道是 `.listenOnly`，按 API 契约吞不了键
    /// （带 ⌘/⌃/⌥ 的组合连响应都不响应）。所以它做成可关的独立开关，
    /// 而不是偷偷和主开关绑死：谁希望 F1 / F2 完全留给别的应用，关掉即可。
    private func functionRowItem(panelWidth: CGFloat) -> NSMenuItem {
        let mgr = DisplayManager.shared
        let on = mgr.brightnessKeysFunctionRow
        let row = ToggleRowView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 40))
        row.configure(title: "响应标准功能键 F1 / F2",
                      subtitle: on ? "键盘把 F1 / F2 当普通键发时也能调"
                                   : "关着 —— 这类键盘按 F1 / F2 无反应",
                      on: on, width: panelWidth)
        let mi = NSMenuItem(title: "响应标准功能键 F1 / F2",
                            action: #selector(toggleBrightnessKeysFunctionRow(_:)),
                            keyEquivalent: "")
        mi.target = self
        mi.state = on ? .on : .off
        mi.view = row
        mi.toolTip = "有些键盘（多数第三方机械键盘）的 F1 / F2 发的是标准功能键，"
            + "不是系统媒体键 —— 这时必须打开这一项才能响应它们。\n"
            + "这一项走只读监听，不会吞掉任何按键：别的应用照旧收得到 F1 / F2，"
            + "⌘F1 / ⌃F2 这类组合也完全不受影响。"
        return mi
    }

    private func resolutionSubmenu(for d: DisplayItem) -> NSMenu {
        let menu = NSMenu()
        let showAll = DisplayManager.shared.showAllResolutions
        let modes = DisplayManager.shared.uniqueModes(d, includeAll: showAll)
        if modes.isEmpty { addDisabled(menu, "没有可切换的分辨率") }

        let hidpiNow = DisplayManager.shared.isHiDPI(d)
        for m in modes {
            let isHiDPI = m.pixelWidth > m.width
            let mi = NSMenuItem(title: "\(m.width)×\(m.height)" + (isHiDPI ? "  HiDPI" : ""),
                                action: #selector(selectMode(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = ModeRef(display: d.id, mode: m)
            // 必须同时比对「逻辑尺寸 + 渲染倍率」，否则 HiDPI 与非 HiDPI 两项会同时打勾
            mi.state = (m.width == d.logicalWidth && m.height == d.logicalHeight && isHiDPI == hidpiNow)
                ? .on : .off
            menu.addItem(mi)
        }

        // 显示器 EDID 常把缩放档位按 32 像素步长枚举出一两百个，默认折叠掉
        let hidden = DisplayManager.shared.hiddenModeCount(d)
        if hidden > 0 || showAll {
            menu.addItem(.separator())
            let t = NSMenuItem(title: showAll ? "只显示常用分辨率" : "显示所有分辨率",
                               action: #selector(toggleAllResolutions(_:)), keyEquivalent: "")
            t.target = self
            t.state = showAll ? .on : .off
            t.toolTip = showAll ? "回到常见档位列表" : "还有 \(hidden) 项被折叠"
            t.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: nil)
            menu.addItem(t)
        }
        return menu
    }

    /// 详情页里那些「卡片上放不下」的项：完整分辨率列表 / DDC 重检 / 忘记这台屏。
    ///
    /// 亮度、分辨率滑块、开启（关闭）、HiDPI 都已经在卡片上了，这里刻意不再放一遍 ——
    /// 同一个开关出现在两个地方，用户会以为它们是两件事。
    /// 分辨率下拉是滑块之外的逃生口：滑块只收面板原生比例那一批，
    /// 剩下的（给老游戏用的 640×480 之类）还得有个地方能点到。
    private func addAdvancedItems(to menu: NSMenu, for card: CardsRowView.Card) {
        let mgr = DisplayManager.shared
        let d = mgr.displays().first { $0.id == card.id }

        if let d = d {
            let resItem = NSMenuItem(title: "全部分辨率", action: nil, keyEquivalent: "")
            resItem.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
            resItem.toolTip = "滑块上只放面板原生比例那一批，这里是完整列表"
            resItem.submenu = resolutionSubmenu(for: d)
            menu.addItem(resItem)
        } else {
            let placeholder = NSMenuItem(title: "全部分辨率（这台屏关着，先在卡片上打开它）",
                                         action: nil, keyEquivalent: "")
            placeholder.isEnabled = false
            placeholder.image = NSImage(systemSymbolName: "rectangle.on.rectangle",
                                        accessibilityDescription: nil)
            menu.addItem(placeholder)
        }

        // —— 亮度不可控的原因（卡片上写不下全文）——
        if let d = d, let warn = mgr.brightnessWarning(for: d) {
            addDisabled(menu, "   ⚠︎ \(warn)")
        } else if let note = card.note, card.brightness == nil {
            addDisabled(menu, "   ⚠︎ \(note)")
        }

        // 显示器被关掉之后又拔了线，这条记录就永远等不到它回来了 ——
        // 自动清理只认「按 EDID 发现它回来了」，剩下的得让用户能手动收尾。
        if !card.isOn {
            menu.addItem(.separator())
            let forget = NSMenuItem(title: "忘记这台显示器（从列表移除）",
                                    action: #selector(forgetDisplay(_:)), keyEquivalent: "")
            forget.target = self
            forget.representedObject = NSNumber(value: card.id)
            forget.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            menu.addItem(forget)
        }

        // —— 外接屏的 DDC 诊断与重检（卡片上没有，因为它不是「日常会拨的开关」）——
        if let d = d, !d.isBuiltin {
            menu.addItem(.separator())
            let reprobe = NSMenuItem(title: "重新检测 DDC", action: #selector(reprobeDDC(_:)), keyEquivalent: "")
            reprobe.target = self
            reprobe.representedObject = NSNumber(value: d.id)
            reprobe.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
            menu.addItem(reprobe)
        }
    }

    private func addDisabled(_ menu: NSMenu, _ title: String) {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        menu.addItem(mi)
    }
}
