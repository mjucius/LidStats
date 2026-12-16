import AppKit

final class MenuStatsSettings: NSObject {
    private struct Row {
        let view: NSStackView
        let visible: NSButton
        let color: NSColorWell
        let initialColor: NSColor
        let up: NSButton
        let down: NSButton
    }

    private let stats: MenuStats
    private var order: [MenuStats.Metric]
    private var rows: [MenuStats.Metric: Row] = [:]
    private let controls = NSStackView()
    private let stackNetwork = NSButton(checkboxWithTitle: "Stack upload and download", target: nil, action: nil)
    private var flowWells: [MenuStats.Flow: (well: NSColorWell, initialColor: NSColor)] = [:]
    private var flowRow = NSStackView()
    private let textSize = NSPopUpButton()
    private let textWidth = NSPopUpButton()
    private let highContrast = NSButton(checkboxWithTitle: "High-contrast text", target: nil, action: nil)

    init(stats: MenuStats, appearance: NSAppearance) {
        self.stats = stats
        order = stats.order
        super.init()
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 8
        for metric in order {
            let visible = NSButton(checkboxWithTitle: "Show \(metric.title)", target: nil, action: nil)
            visible.state = stats.hidden.contains(metric) ? .off : .on
            visible.setAccessibilityLabel("Show \(metric.title)")
            visible.widthAnchor.constraint(equalToConstant: 132).isActive = true
            let initialColor = stats.color(for: metric, dark: dark)
            let color = NSColorWell(style: .minimal)
            color.color = initialColor
            color.setAccessibilityLabel("\(metric.title) color")
            let up = moveButton("up", metric: metric, action: #selector(moveUp(_:)))
            let down = moveButton("down", metric: metric, action: #selector(moveDown(_:)))
            let view = NSStackView(views: [visible, color, up, down])
            view.spacing = 10
            controls.addArrangedSubview(view)
            rows[metric] = Row(view: view, visible: visible, color: color, initialColor: initialColor,
                               up: up, down: down)
        }
        stackNetwork.state = stats.stackNetwork ? .on : .off
        controls.addArrangedSubview(stackNetwork)
        var flowViews: [NSView] = [NSTextField(labelWithString: "System Power colors:")]
        for (flow, title, condition) in [
            (MenuStats.Flow.charging, "CHG higher", "charger input exceeds system draw"),
            (.balanced, "Close", "the charger is connected and the two stay within 10 W of each other"),
            (.draining, "SYS higher", "system draw exceeds charger input")
        ] {
            let initialColor = stats.color(for: flow, dark: dark)
            let well = NSColorWell(style: .minimal)
            well.color = initialColor
            well.setAccessibilityLabel("System Power color when \(condition)")
            well.toolTip = "Color of CHG and SYS when \(condition)."
            flowViews += [NSTextField(labelWithString: title), well]
            flowWells[flow] = (well, initialColor)
        }
        flowRow = NSStackView(views: flowViews)
        flowRow.spacing = 6
        controls.addArrangedSubview(flowRow)
        textSize.addItems(withTitles: MenuStats.TextSize.allCases.map(\.title))
        textSize.selectItem(at: MenuStats.TextSize.allCases.firstIndex(of: stats.textSize) ?? 0)
        textSize.setAccessibilityLabel("Menu bar text size")
        textWidth.addItems(withTitles: MenuStats.TextWidth.allCases.map(\.title))
        textWidth.selectItem(at: MenuStats.TextWidth.allCases.firstIndex(of: stats.textWidth) ?? 0)
        textWidth.setAccessibilityLabel("Menu bar text width")
        textWidth.toolTip = "Narrower text takes less menu bar space."
        let sizeRow = NSStackView(views: [NSTextField(labelWithString: "Menu bar text size:"), textSize,
                                          NSTextField(labelWithString: "Width:"), textWidth])
        sizeRow.spacing = 6
        controls.setCustomSpacing(16, after: flowRow)
        controls.addArrangedSubview(sizeRow)
        highContrast.state = stats.highContrastText ? .on : .off
        highContrast.toolTip = "Draw stats in plain white or black, with color shown in thin strips beside them. "
            + "Always on while Increase Contrast is on in System Settings → Accessibility → Display."
        controls.addArrangedSubview(highContrast)
        updateArrows()
    }

    func run(startsAtLogin: Bool, needsLoginApproval: Bool) -> Bool? {
        let login = NSButton(checkboxWithTitle: "Start at Login", target: nil, action: nil)
        login.state = startsAtLogin ? .on : .off
        login.toolTip = "Open LidStats when you log in."
        controls.setCustomSpacing(16, after: highContrast)
        controls.addArrangedSubview(login)
        let autoKeepAwake = NSButton(checkboxWithTitle: "Ask to Keep Awake on Launch", target: nil, action: nil)
        autoKeepAwake.state = (UserDefaults.standard.object(forKey: "keepAwakeOnLaunch") as? Bool ?? true) ? .on : .off
        controls.addArrangedSubview(autoKeepAwake)
        if needsLoginApproval {
            controls.addArrangedSubview(NSTextField(labelWithString: "Allow LidStats in System Settings → Login Items."))
        }
        let prompt = NSAlert()
        prompt.messageText = "LidStats Settings"
        prompt.accessoryView = controls
        controls.frame.size = controls.fittingSize
        prompt.addButton(withTitle: "Save")
        prompt.addButton(withTitle: "Cancel")
        prompt.addButton(withTitle: "Restore Defaults")
        NSApp.activate(ignoringOtherApps: true)

        let colorPanel = NSColorPanel.shared
        let workedWhenModal = colorPanel.worksWhenModal
        colorPanel.worksWhenModal = true
        defer { colorPanel.worksWhenModal = workedWhenModal }
        let response = prompt.runModal()
        for row in rows.values { row.color.deactivate() }
        for entry in flowWells.values { entry.well.deactivate() }
        if response == .alertFirstButtonReturn {
            var hidden: Set<MenuStats.Metric> = []
            var colors: [MenuStats.Metric: NSColor] = [:]
            for (metric, row) in rows {
                if row.visible.state != .on { hidden.insert(metric) }
                colors[metric] = row.color.color == row.initialColor ? stats.customColor(for: metric) : row.color.color
            }
            var flowColors: [MenuStats.Flow: NSColor] = [:]
            for (flow, entry) in flowWells {
                flowColors[flow] = entry.well.color == entry.initialColor ? stats.customColor(for: flow) : entry.well.color
            }
            stats.save(order: order, hidden: hidden, colors: colors, flowColors: flowColors,
                       stackNetwork: stackNetwork.state == .on,
                       textSize: MenuStats.TextSize.allCases[max(0, textSize.indexOfSelectedItem)],
                       textWidth: MenuStats.TextWidth.allCases[max(0, textWidth.indexOfSelectedItem)],
                       highContrastText: highContrast.state == .on)
            UserDefaults.standard.set(autoKeepAwake.state == .on, forKey: "keepAwakeOnLaunch")
            return login.state == .on
        } else if response == .alertThirdButtonReturn {
            stats.save(order: MenuStats.Metric.allCases, hidden: MenuStats.defaultHidden, colors: [:], flowColors: [:],
                       stackNetwork: true, textSize: MenuStats.defaultTextSize,
                       textWidth: MenuStats.defaultTextWidth, highContrastText: false)
        }
        return nil
    }

    private func moveButton(_ direction: String, metric: MenuStats.Metric, action: Selector) -> NSButton {
        let label = "Move \(metric.title) \(direction)"
        let image = NSImage(systemSymbolName: "chevron.\(direction)", accessibilityDescription: label)
        let button = NSButton(image: image ?? NSImage(), target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(metric.rawValue)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        return button
    }

    @objc private func moveUp(_ sender: NSButton) { move(sender, by: -1) }

    @objc private func moveDown(_ sender: NSButton) { move(sender, by: 1) }

    private func move(_ sender: NSButton, by step: Int) {
        guard let identifier = sender.identifier, let metric = MenuStats.Metric(rawValue: identifier.rawValue),
              let index = order.firstIndex(of: metric), let row = rows[metric] else { return }
        let destination = index + step
        guard order.indices.contains(destination) else { return }
        order.swapAt(index, destination)
        controls.removeArrangedSubview(row.view)
        row.view.removeFromSuperview()
        controls.insertArrangedSubview(row.view, at: destination)
        updateArrows()
    }

    private func updateArrows() {
        for (index, metric) in order.enumerated() {
            rows[metric]?.up.isEnabled = index > 0
            rows[metric]?.down.isEnabled = index < order.count - 1
        }
    }
}
