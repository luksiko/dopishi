import Cocoa
import SwiftUI
import Carbon

// MARK: - Status Bar Badge Renderer

struct StatusBarBadgeRenderer {

    /// Resolve 2-letter uppercase badge code (e.g. "RU", "EN", "UK") from a KeyboardLayout
    static func languageCode(for layout: KeyboardLayout?) -> String {
        guard let layout = layout else { return "EN" }
        return languageCode(layoutId: layout.id, languageCode: layout.languageCode, localizedName: layout.localizedName)
    }

    /// Pure function mapping layout identifiers, language codes and names to badge text
    static func languageCode(layoutId: String, languageCode: String, localizedName: String) -> String {
        // Priority 1: use valid ISO language code if known (e.g. "en", "ru", "it-IT", "uk_UA")
        var code = languageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hyphenIndex = code.firstIndex(of: "-") {
            code = String(code[..<hyphenIndex])
        }
        if let underscoreIndex = code.firstIndex(of: "_") {
            code = String(code[..<underscoreIndex])
        }
        if !code.isEmpty && code.lowercased() != "unknown" {
            return String(code.prefix(2)).uppercased()
        }

        // Priority 2: match known layout IDs (ensure "russian" comes before "us")
        let idLower = layoutId.lowercased()
        if idLower.contains("russian") { return "RU" }
        if idLower.contains("ukrainian") { return "UK" }
        if idLower.contains("german") { return "DE" }
        if idLower.contains("french") { return "FR" }
        if idLower.contains("spanish") { return "ES" }
        if idLower.contains("italian") { return "IT" }
        if idLower.contains("tajik") { return "TG" }
        if idLower.contains("kazakh") { return "KZ" }
        if idLower.contains("belarusian") { return "BE" }
        if idLower.contains("turkish") { return "TR" }
        if idLower.contains("hebrew") { return "HE" }
        if idLower.contains("greek") { return "EL" }
        if idLower.contains(".us") || idLower.contains("us-") || idLower.contains("us_") || idLower.hasSuffix(".us") || idLower.contains("abc") || idLower.contains("english") {
            return "EN"
        }

        // Priority 3: first 2 characters of localized name
        let trimmedName = localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.count >= 2 {
            return String(trimmedName.prefix(2)).uppercased()
        }

        return "EN"
    }

    /// Renders an NSImage with the language text enclosed in a rounded-corner frame
    static func renderBadge(text: String, hasAttentionDot: Bool = false) -> NSImage {
        let font = NSFont.systemFont(ofSize: 9.0, weight: .bold)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraphStyle
        ]

        let textSize = (text as NSString).size(withAttributes: attrs)
        let badgeWidth = max(24.0, ceil(textSize.width) + 8.0)
        let badgeHeight: CGFloat = 16.0
        let imageSize = NSSize(width: badgeWidth, height: badgeHeight)

        let image = NSImage(size: imageSize, flipped: false) { rect in
            let borderRect = NSRect(x: 1.0, y: 1.0, width: badgeWidth - 2.0, height: badgeHeight - 2.0)
            let path = NSBezierPath(roundedRect: borderRect, xRadius: 3.5, yRadius: 3.5)
            path.lineWidth = 1.2
            NSColor.black.setStroke()
            path.stroke()

            let textY = (badgeHeight - font.capHeight) / 2.0 + font.descender
            let textRect = NSRect(x: 0, y: textY, width: badgeWidth, height: textSize.height)
            (text as NSString).draw(in: textRect, withAttributes: attrs)

            if hasAttentionDot {
                let dotRect = NSRect(x: badgeWidth - 5.0, y: badgeHeight - 5.0, width: 4.0, height: 4.0)
                let dotPath = NSBezierPath(ovalIn: dotRect)
                NSColor.systemOrange.setFill()
                dotPath.fill()
            }
            return true
        }
        image.isTemplate = !hasAttentionDot
        return image
    }
}

// MARK: - Status Bar Controller
// Manages the menu bar icon and dropdown menu

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {

    static weak var shared: StatusBarController?
    static let openSettingsNotification = Notification.Name("OpenSettingsRequested")

    private var statusBar: NSStatusBar
    private var statusItem: NSStatusItem
    private var menu: NSMenu
    private let settingsManager: SettingsManager
    private var settingsWindow: NSWindow?
    private var lastActiveExternalApp: NSRunningApplication?

    private var l10n: LocalizationManager { LocalizationManager.shared }

    private var currentTargetApp: NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           bid != Bundle.main.bundleIdentifier,
           bid != "com.apple.dock",
           bid != "com.apple.systemuiserver" {
            return front
        }
        return lastActiveExternalApp
    }

    init(settingsManager: SettingsManager) {
        self.settingsManager = settingsManager
        self.statusBar = NSStatusBar.system
        self.statusItem = statusBar.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu()

        super.init()
        Self.shared = self

        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           bid != Bundle.main.bundleIdentifier {
            self.lastActiveExternalApp = front
        }

        menu.delegate = self
        setupStatusBarButton()
        setupMenu()
        setupObservers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        settingsManager.refreshSystemLayouts()
        setupMenu()
    }

    // MARK: - Setup

    private func setupStatusBarButton() {
        updateStatusBarIcon()
        statusItem.menu = menu
    }

    /// Updates status bar icon based on user settings and current layout
    @objc func updateStatusBarIcon() {
        guard let button = statusItem.button else { return }
        let hasAttention = AttentionCenter.shared.hasWarningOrCriticalIssues

        switch settingsManager.statusBarIconStyle {
        case .keyboardIcon:
            if hasAttention {
                let base = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Dopishi")
                let size = base?.size ?? NSSize(width: 18, height: 16)
                let image = NSImage(size: size, flipped: false) { rect in
                    base?.draw(in: rect)
                    let dotRect = NSRect(x: size.width - 4.5, y: size.height - 4.5, width: 4.0, height: 4.0)
                    let dotPath = NSBezierPath(ovalIn: dotRect)
                    NSColor.systemOrange.setFill()
                    dotPath.fill()
                    return true
                }
                button.image = image
            } else {
                let image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Dopishi")
                image?.isTemplate = true
                button.image = image
            }
        case .languageBadge:
            let currentLayout = KeyboardLayoutDetector.getCurrentLayout()
            let badgeText = StatusBarBadgeRenderer.languageCode(for: currentLayout)
            let image = StatusBarBadgeRenderer.renderBadge(text: badgeText, hasAttentionDot: hasAttention)
            button.image = image
        }

        let tooltip = l10n.t("menu.tooltip").replacingOccurrences(of: "%@", with: settingsManager.hotkeyDescription)
        button.toolTip = tooltip
    }

    private func setupObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardLayoutDidChange),
            name: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardLayoutDidChange),
            name: .keyboardLayoutSelectionChanged,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardLayoutDidChange),
            name: .enabledLayoutsDidChange,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(statusBarIconStyleChanged),
            name: .statusBarIconStyleChanged,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openSettings),
            name: Self.openSettingsNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recentDictationsChanged),
            name: DictationService.recentDictationsChangedNotification,
            object: nil
        )

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(keyboardLayoutDidChange),
            name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil
        )

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(applicationDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    @objc private func applicationDidActivate(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let bid = app.bundleIdentifier,
           bid != Bundle.main.bundleIdentifier,
           bid != "com.apple.dock",
           bid != "com.apple.systemuiserver" {
            lastActiveExternalApp = app
        }
    }

    @objc private func keyboardLayoutDidChange() {
        Task { @MainActor in
            self.updateStatusBarIcon()
        }
    }

    @objc private func statusBarIconStyleChanged() {
        Task { @MainActor in
            self.updateStatusBarIcon()
        }
    }

    private func setupMenu() {
        menu.removeAllItems()

        // ── 1. Attention Center (Only shown when there are issues) ──
        AttentionCenter.shared.refreshIssues()
        if AttentionCenter.shared.hasActiveIssues {
            let attentionHeader = NSMenuItem(title: l10n.t("attention.header"), action: nil, keyEquivalent: "")
            attentionHeader.isEnabled = false
            let attentionAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 12),
                .foregroundColor: NSColor.systemOrange
            ]
            attentionHeader.attributedTitle = NSAttributedString(
                string: "⚠️ " + l10n.t("attention.header"),
                attributes: attentionAttrs
            )
            menu.addItem(attentionHeader)

            for issue in AttentionCenter.shared.activeIssues {
                let item = NSMenuItem(
                    title: "  " + l10n.t(issue.titleKey),
                    action: #selector(handleAttentionIssue(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = issue.id.rawValue
                menu.addItem(item)
            }
            menu.addItem(NSMenuItem.separator())
        }

        // ── 1b. Compact Status Header ───────────────────────────────
        let statusTitle: String
        if settingsManager.isTemporarilyPaused {
            let remainingMinutes = max(1, Int(ceil((settingsManager.temporaryPauseUntil?.timeIntervalSinceNow ?? 0) / 60.0)))
            statusTitle = l10n.t("menu.statusPaused").replacingOccurrences(of: "%d", with: "\(remainingMinutes)")
        } else {
            let shortHotkey = settingsManager.useDoubleShift ? "⇧⇧" : settingsManager.hotkeyDescription
            statusTitle = l10n.t("menu.statusActive").replacingOccurrences(of: "%@", with: shortHotkey)
        }
        let statusItemHeader = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItemHeader.isEnabled = false
        statusItemHeader.attributedTitle = NSAttributedString(
            string: statusTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        menu.addItem(statusItemHeader)
        menu.addItem(NSMenuItem.separator())

        // ── 2. App Context & Active Control ─────────────────────────
        if let app = currentTargetApp, let bundleID = app.bundleIdentifier {
            let appName = app.localizedName ?? bundleID
            let isExcluded = settingsManager.isAppExcluded(bundleID: bundleID)
            let title = l10n.t("menu.appActive").replacingOccurrences(of: "%@", with: appName)
            let appItem = NSMenuItem(title: title, action: #selector(toggleCurrentAppExclusion(_:)), keyEquivalent: "")
            appItem.target = self
            appItem.state = isExcluded ? .off : .on
            appItem.representedObject = bundleID
            menu.addItem(appItem)
        }

        if settingsManager.isTemporarilyPaused {
            let remainingMinutes = max(1, Int(ceil((settingsManager.temporaryPauseUntil?.timeIntervalSinceNow ?? 0) / 60.0)))
            let title = l10n.t("menu.resumeNow").replacingOccurrences(of: "%d", with: "\(remainingMinutes)")
            let resumeItem = NSMenuItem(title: title, action: #selector(resumeAction), keyEquivalent: "")
            resumeItem.target = self
            menu.addItem(resumeItem)
        } else {
            let pauseItem = NSMenuItem(title: l10n.t("menu.pause30Min"), action: #selector(pause30MinAction), keyEquivalent: "")
            pauseItem.target = self
            menu.addItem(pauseItem)
        }

        menu.addItem(NSMenuItem.separator())

        // ── 3. Core Feature Toggles (Matching Settings Tabs) ────────
        let autoCorrectItem = NSMenuItem(
            title: l10n.t("settings.tab.autoCorrection"),
            action: #selector(toggleAutoCorrection),
            keyEquivalent: ""
        )
        autoCorrectItem.target = self
        autoCorrectItem.state = settingsManager.autoCorrectionEnabled ? .on : .off
        menu.addItem(autoCorrectItem)

        let completionsItem = NSMenuItem(
            title: l10n.t("settings.tab.completions"),
            action: #selector(toggleAutoCompletion),
            keyEquivalent: ""
        )
        completionsItem.target = self
        completionsItem.state = settingsManager.autoCompletionEnabled ? .on : .off
        menu.addItem(completionsItem)

        let dictationBaseTitle = l10n.t("settings.tab.dictation")
        let dictationTitle = settingsManager.dictationKey == .disabled
            ? dictationBaseTitle
            : "\(dictationBaseTitle) (\(settingsManager.dictationKey.displayName))"
        let dictationToggleItem = NSMenuItem(
            title: dictationTitle,
            action: #selector(toggleDictation),
            keyEquivalent: ""
        )
        dictationToggleItem.target = self
        dictationToggleItem.state = settingsManager.dictationEnabled ? .on : .off
        menu.addItem(dictationToggleItem)

        if settingsManager.dictationEnabled {
            let recent = DictationService.shared.recentDictations
            if !recent.isEmpty {
                let recentMenu = NSMenu()
                for entry in recent {
                    let singleLine = entry.replacingOccurrences(of: "\n", with: " ⏎ ")
                    let label = singleLine.count > 50 ? String(singleLine.prefix(50)) + "…" : singleLine
                    let item = NSMenuItem(
                        title: label,
                        action: #selector(copyRecentDictation(_:)),
                        keyEquivalent: ""
                    )
                    item.representedObject = entry
                    item.target = self
                    recentMenu.addItem(item)
                }
                let recentParent = NSMenuItem(
                    title: l10n.t("menu.recentDictations"),
                    action: nil,
                    keyEquivalent: ""
                )
                recentParent.submenu = recentMenu
                menu.addItem(recentParent)
            }
        }

        menu.addItem(NSMenuItem.separator())

        // ── 4. Active Layout & History ──────────────────────────────
        let layoutsSubmenu = NSMenu()
        let currentLayout = KeyboardLayoutDetector.getCurrentLayout()
        for layout in settingsManager.enabledLayouts {
            let isCurrent = layout.id == currentLayout?.id
            let item = NSMenuItem(
                title: layout.displayName,
                action: #selector(selectLayoutAction(_:)),
                keyEquivalent: ""
            )
            item.state = isCurrent ? .on : .off
            item.representedObject = layout.id
            item.target = self
            layoutsSubmenu.addItem(item)
        }
        let activeCode = StatusBarBadgeRenderer.languageCode(for: currentLayout)
        let layoutsParentTitle = activeCode.isEmpty
            ? l10n.t("menu.layoutsSubmenu")
            : "\(l10n.t("menu.layoutsSubmenu")): \(activeCode)"
        let layoutsParentItem = NSMenuItem(
            title: layoutsParentTitle,
            action: nil,
            keyEquivalent: ""
        )
        layoutsParentItem.submenu = layoutsSubmenu
        menu.addItem(layoutsParentItem)

        let historyItem = NSMenuItem(
            title: "\(l10n.t("settings.tab.history"))…",
            action: #selector(openHistorySettings),
            keyEquivalent: ""
        )
        historyItem.target = self
        menu.addItem(historyItem)

        menu.addItem(NSMenuItem.separator())

        // ── 5. Settings & Quit ──────────────────────────────────────
        let settingsItem = NSMenuItem(
            title: l10n.t("menu.settings"),
            action: #selector(openSettingsDefault),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updatesItem = NSMenuItem(
            title: l10n.t("menu.checkForUpdates"),
            action: #selector(checkForUpdates),
            keyEquivalent: ""
        )
        updatesItem.target = self
        menu.addItem(updatesItem)

        let aboutItem = NSMenuItem(
            title: l10n.t("menu.about"),
            action: #selector(openAboutSettings),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: l10n.t("menu.quit"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func toggleCurrentAppExclusion(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        if settingsManager.isAppExcluded(bundleID: bundleID) {
            settingsManager.removeExcludedApp(bundleID: bundleID)
        } else {
            settingsManager.addExcludedApp(bundleID: bundleID)
        }
        setupMenu()
    }

    @objc private func resumeAction() {
        settingsManager.resumeFromPause()
        setupMenu()
    }

    @objc private func pause30MinAction() {
        settingsManager.pauseTemporarily(minutes: 30)
        setupMenu()
    }

    @objc private func toggleAutoCorrection() {
        settingsManager.autoCorrectionEnabled.toggle()
        setupMenu()
    }

    @objc private func toggleAutoCompletion() {
        settingsManager.autoCompletionEnabled.toggle()
        setupMenu()
    }

    @objc private func toggleDictation() {
        settingsManager.dictationEnabled.toggle()
        setupMenu()
    }

    @objc private func recentDictationsChanged() {
        setupMenu()
    }

    @objc private func copyRecentDictation(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        TransientPasteboard.writePersistentString(text)
    }

    @objc private func openHistorySettings() {
        openSettings(tab: SettingsSidebarTab.history.rawValue)
    }

    @objc private func openAboutSettings() {
        openSettings(tab: SettingsSidebarTab.about.rawValue)
    }

    @objc private func openSettingsDefault() {
        openSettings(tab: SettingsSidebarTab.general.rawValue)
    }

    @objc private func handleAttentionIssue(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let issueType = AttentionIssueType(rawValue: idString) else { return }
        AttentionCenter.shared.resolve(issue: issueType)
        updateStatusBarIcon()
    }

    @objc private func selectLayoutAction(_ sender: NSMenuItem) {
        if let targetID = sender.representedObject as? String {
            KeyboardLayoutDetector.switchToLayout(targetID)
        }
    }

    @objc func openSettings() {
        openSettings(tab: SettingsSidebarTab.general.rawValue)
    }

    func openSettings(tab: Int = SettingsSidebarTab.general.rawValue) {
        settingsManager.selectedSettingsTab = tab
        NSApp.activate(ignoringOtherApps: true)

        if let window = settingsWindow {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }

        let settingsView = SettingsView()
            .environmentObject(settingsManager)
            .environmentObject(l10n)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 720, height: 520)
        window.title = l10n.t("settings.windowTitle")
        window.center()
        window.contentView = NSHostingView(rootView: settingsView)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        settingsWindow = window
    }

    @objc private func checkForUpdates() {
        UpdateManager.shared.checkForUpdates()
    }

    /// Refresh the menu (call after settings change)
    func refreshMenu() {
        setupMenu()
        updateStatusBarIcon()
    }
}
