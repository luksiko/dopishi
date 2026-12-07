import Foundation
import ApplicationServices

// MARK: - Auto-Correction Gate
// Pure policy: where the silent auto-correction may run.
// Secure fields, sensitive data, and unknown focus fail closed (deny).

enum AutoCorrectionGate {
    
    /// Roles the auto-correction may touch. Deliberately narrow:
    /// any other focused control (a button, a menu) must never hijack
    /// the selection.
    static let textInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox",
        "AXWebArea",
        "AXGenericElement",
        "AXParagraph",
        "AXGroup",
        "AXCell"
    ]
    
    /// Accessibility identifier marking a password field — appears either
    /// as the role itself or, Safari-style, as the subrole of an AXTextField.
    static let secureIdentifier = "AXSecureTextField"
    
    /// Apps where silent rewriting is dangerous even in plain fields
    /// (shell commands must never be reinterpreted as prose, password managers must never be inspected).
    static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Main",
        "com.agilebits.onepassword7",
        "com.1password.1password",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.apple.keychainaccess"
    ]
    
    /// Dedicated password managers and credential vaults that must never receive suggestions or text inspection.
    static let passwordManagerBundleIDs: Set<String> = [
        "com.agilebits.onepassword7",
        "com.1password.1password",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.apple.keychainaccess"
    ]
    
    /// Terminal and console applications.
    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Main",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp-GDK",
        "io.alacritty",
        "net.kovidgoyal.kitty",
        "co.zeit.hyper",
        "com.github.wez.wezterm"
    ]
    
    static func isTerminalApp(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return terminalBundleIDs.contains(bundleID)
    }

    // MARK: - Browser & Incognito Private Window Exclusion

    /// Web browsers supporting private / incognito browsing windows
    /// (Safari, Chrome, Firefox, Brave, Vivaldi, Comet, Zen, Arc, Edge, Opera).
    static let privateCapableBrowserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "org.mozilla.firefox",
        "org.mozilla.nightly",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.vivaldi.Vivaldi",
        "com.permacomputing.comet",
        "org.comet.comet",
        "com.comet.browser",
        "ai.comet.browser",
        "app.zen-browser.zen",
        "io.github.zen_browser.zen",
        "org.mozilla.zen",
        "company.thebrowser.Arc",
        "com.microsoft.edgemac",
        "com.operasoftware.Opera"
    ]

    static func isPrivateCapableBrowser(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        if privateCapableBrowserBundleIDs.contains(bundleID) { return true }
        let lower = bundleID.lowercased()
        return lower.contains("safari") || lower.contains("chrome") || lower.contains("firefox") ||
               lower.contains("brave") || lower.contains("vivaldi") || lower.contains("comet") ||
               lower.contains("zen")
    }

    /// Multilingual tokens that identify a browser window as private / incognito.
    static let incognitoKeywords: [String] = [
        "incognito", "инкогнито", "inkognito", "incógnito", "inprivate",
        "private browsing", "частный доступ", "приватный просмотр",
        "приватний перегляд", "анонімний перегляд", "navigation privée",
        "privates surfen", "navegación privada", "privates fenster",
        "private window", "приватное окно", "частное окно",
        "private tab", "приватная вкладка", "приватна вкладка",
        "onglet privé", "pestaña privada", "privater tab",
        "ventana privada", "fenêtre privée", "privater modus",
        "modo incógnito", "navegación de incógnito",
        "(private)", "- private", "– private", "— private"
    ]

    /// Determines if the current window or frontmost browser is in private / incognito mode.
    /// Strictly excludes Safari, Chrome, Firefox, Brave, Vivaldi, Comet, Zen and others from text logging.
    static func isPrivateOrIncognitoWindow(
        bundleID: String?,
        windowTitle: String? = nil,
        windowElement: AXUIElement? = nil
    ) -> Bool {
        guard let bundleID, isPrivateCapableBrowser(bundleID: bundleID) else { return false }

        // 1. Direct window title inspection
        if let title = windowTitle?.lowercased() {
            for keyword in incognitoKeywords {
                if title.contains(keyword) { return true }
            }
        }

        // 2. AXUIElement window inspection (if provided)
        if let win = windowElement {
            AXUIElementSetMessagingTimeout(win, 0.1)
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
               let str = (titleRef as? String)?.lowercased() {
                for keyword in incognitoKeywords {
                    if str.contains(keyword) { return true }
                }
            }

            var descRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXDescriptionAttribute as CFString, &descRef) == .success,
               let desc = (descRef as? String)?.lowercased() {
                for keyword in incognitoKeywords {
                    if desc.contains(keyword) { return true }
                }
            }

            // Inspect window children (e.g. Incognito avatar/profile button in Chrome/Brave/Vivaldi)
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(20) {
                    var childTitleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXTitleAttribute as CFString, &childTitleRef) == .success,
                       let childTitle = (childTitleRef as? String)?.lowercased() {
                        for keyword in incognitoKeywords {
                            if childTitle.contains(keyword) { return true }
                        }
                    }
                    var childDescRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXDescriptionAttribute as CFString, &childDescRef) == .success,
                       let childDesc = (childDescRef as? String)?.lowercased() {
                        for keyword in incognitoKeywords {
                            if childDesc.contains(keyword) { return true }
                        }
                    }
                }
            }
        }

        return false
    }
    
    // MARK: - Secret Sanitizer Patterns (Cotypist-grade Privacy Protection)
    
    private static let privateKeyRegex = try? NSRegularExpression(
        pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
        options: []
    )
    
    private static let passwordAssignmentRegex = try? NSRegularExpression(
        pattern: #"(?i)(\b(?:pass(?:word|wort|wd|phrase)?|kennwort|secret|пароль)[ \t]*[:=][ \t]*)(\S+)"#,
        options: []
    )
    
    private static let shellExportSecretRegex = try? NSRegularExpression(
        pattern: #"(?i)^[ \t]*(?:export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*(?:TOKEN|KEY|SECRET|PASSWORD|PASSWD|AUTH)[ \t]*=[ \t]*(\S+)"#,
        options: [.anchorsMatchLines]
    )
    
    private static let apiTokensRegex = try? NSRegularExpression(
        pattern: #"\b(?:sk-(?:proj-)?[0-9A-Za-z_-]{20,}|(?:sk|rk)_(?:live|test)_[0-9A-Za-z]{16,}|(?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[0-9A-Za-z]{20,}|AIza[0-9A-Za-z_-]{35}|xox[baprs]-[0-9A-Za-z-]{10,}|eyJ[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}(?:\.[0-9A-Za-z_-]{5,})?)\b"#,
        options: []
    )
    
    private static let ibanRegex = try? NSRegularExpression(
        pattern: #"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,3})?\b"#,
        options: []
    )
    
    private static let basicAuthUrlRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z][A-Za-z0-9+.\-]*://[^\s/:@]+:[^\s/@]+@"#,
        options: []
    )
    
    private static let creditCardRegex = try? NSRegularExpression(
        pattern: #"\b(?:\d[ -]*?){13,16}\b"#,
        options: []
    )

    private static let emailRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
        options: []
    )
    
    /// True for password fields, via role or subrole.
    static func isSecureField(role: String?, subrole: String?) -> Bool {
        role == secureIdentifier || subrole == secureIdentifier
    }
    
    /// Checks whether the text contains sensitive information like API keys,
    /// private keys, passwords, bearer tokens, or financial identifiers.
    static func containsSensitiveInformation(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(location: 0, length: text.utf16.count)
        
        if let privateKeyRegex, privateKeyRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if let passwordAssignmentRegex, passwordAssignmentRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if let shellExportSecretRegex, shellExportSecretRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if let apiTokensRegex, apiTokensRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if let ibanRegex, ibanRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if let basicAuthUrlRegex, basicAuthUrlRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        if let creditCardRegex, creditCardRegex.firstMatch(in: text, range: range) != nil {
            return true
        }
        return false
    }
    
    /// Checks if a single word or buffer matches high-risk secret patterns (API keys, JWT, passwords).
    static func isPotentialSecret(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        if containsSensitiveInformation(word) { return true }
        
        // High-entropy password heuristic: length >= 10 with digits + punctuation + mixed case
        if word.count >= 10 {
            let hasLower = word.contains(where: \.isLowercase)
            let hasUpper = word.contains(where: \.isUppercase)
            let hasDigit = word.contains(where: \.isNumber)
            let hasPunct = word.contains(where: \.isPunctuation) || word.contains(where: \.isSymbol)
            if hasLower && hasUpper && hasDigit && hasPunct {
                return true
            }
        }
        return false
    }
    
    /// Redacts sensitive patterns in a string (e.g. replacing tokens or emails with placeholders).
    static func sanitize(text: String) -> String? {
        guard !text.isEmpty else { return nil }
        if containsSensitiveInformation(text) { return nil }
        
        var clean = text
        let range = NSRange(location: 0, length: clean.utf16.count)
        if let emailRegex {
            clean = emailRegex.stringByReplacingMatches(in: clean, range: range, withTemplate: "[email]")
        }
        return clean
    }
    
    /// Combined rule for the automatic flow. Manual hotkey conversion
    /// (explicit user intent) bypasses this gate entirely.
    static func allowsAutoCorrection(
        role: String?,
        subrole: String?,
        bundleID: String?,
        text: String? = nil,
        excludedBundleIDs: Set<String> = defaultExcludedBundleIDs
    ) -> Bool {
        // Unknown focus (no AX permission, unreadable UI) fails closed
        guard let role, textInputRoles.contains(role) else { return false }
        guard !isSecureField(role: role, subrole: subrole) else { return false }
        // Unknown app is transient (AX already proved readable) — allow
        if let bundleID, excludedBundleIDs.contains(bundleID) { return false }
        // Sensitive text contents (passwords, tokens, API keys) fail closed
        if let text, containsSensitiveInformation(text) { return false }
        return true
    }
    
    /// Combined rule for inline autocompletion and ghost text suggestions.
    /// Suggestions and ghost text are supported in terminal emulators, while
    /// password managers and secure inputs remain strictly blocked.
    static func allowsCompletions(
        role: String?,
        subrole: String?,
        bundleID: String?,
        text: String? = nil,
        excludedBundleIDs: Set<String> = defaultExcludedBundleIDs
    ) -> Bool {
        // Password fields fail closed
        guard !isSecureField(role: role, subrole: subrole) else { return false }
        // Password managers always fail closed
        if let bundleID, passwordManagerBundleIDs.contains(bundleID) { return false }
        // Sensitive text contents fail closed
        if let text, containsSensitiveInformation(text) { return false }
        
        // Terminal apps support inline suggestions & ghost text
        if let bundleID, isTerminalApp(bundleID: bundleID) {
            let userCustomExclusions = excludedBundleIDs.subtracting(defaultExcludedBundleIDs)
            if userCustomExclusions.contains(bundleID) { return false }
            return true
        }
        
        guard let role, textInputRoles.contains(role) else { return false }
        if let bundleID, excludedBundleIDs.contains(bundleID) { return false }
        return true
    }
}
