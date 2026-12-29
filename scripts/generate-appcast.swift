#!/usr/bin/env swift
import Foundation
import CryptoKit

// Usage: swift scripts/generate-appcast.swift <version> <build-number> <tag> <universal-zip> [arm64-zip] [output-path] [--notes <path>]
// Environment: SPARKLE_PRIVATE_ED_KEY (base64 encoded 32-byte private key)

var positionalArgs: [String] = []
var notesPath: String? = nil

var i = 1
while i < CommandLine.arguments.count {
    let arg = CommandLine.arguments[i]
    if arg == "--notes" || arg == "--notes-file" {
        guard i + 1 < CommandLine.arguments.count else {
            print("Error: \(arg) requires a file path argument")
            exit(1)
        }
        notesPath = CommandLine.arguments[i + 1]
        i += 2
    } else if arg.hasPrefix("--notes=") {
        notesPath = String(arg.dropFirst("--notes=".count))
        i += 1
    } else {
        positionalArgs.append(arg)
        i += 1
    }
}

guard positionalArgs.count >= 4 else {
    print("Usage: swift scripts/generate-appcast.swift <version> <build-number> <tag> <universal-zip> [arm64-zip] [output-path] [--notes <path>]")
    exit(1)
}

let version = positionalArgs[0].replacingOccurrences(of: "^v", with: "", options: .regularExpression)
let buildNumber = positionalArgs[1]
let tag = positionalArgs[2]
let universalZipPath = positionalArgs[3]

var arm64ZipPath: String? = nil
var outputPath = "appcast.xml"

if positionalArgs.count == 5 {
    // Either [arm64-zip] or [output-path]
    let arg = positionalArgs[4]
    if arg.hasSuffix(".xml") {
        outputPath = arg
    } else {
        arm64ZipPath = arg
    }
} else if positionalArgs.count >= 6 {
    arm64ZipPath = positionalArgs[4]
    outputPath = positionalArgs[5]
}

func resolvePrivateEdKey() -> Curve25519.Signing.PrivateKey? {
    var rawKey: String? = ProcessInfo.processInfo.environment["SPARKLE_PRIVATE_ED_KEY"]
    if rawKey == nil || rawKey?.isEmpty == true {
        let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
        let projectRoot = URL(fileURLWithPath: scriptDir).deletingLastPathComponent().path
        let candidatePaths = [
            FileManager.default.currentDirectoryPath + "/.sparkle_ed_key",
            projectRoot + "/.sparkle_ed_key",
            NSHomeDirectory() + "/.config/dopishi/sparkle_ed_key"
        ]
        for path in candidatePaths {
            if let content = try? String(contentsOfFile: path, encoding: .utf8) {
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    rawKey = trimmed
                    break
                }
            }
        }
    }

    guard let keyStr = rawKey, let keyData = Data(base64Encoded: keyStr) else {
        return nil
    }

    return try? Curve25519.Signing.PrivateKey(rawRepresentation: keyData)
}

guard let signingKey = resolvePrivateEdKey() else {
    print("Error: SPARKLE_PRIVATE_ED_KEY not found in environment, .sparkle_ed_key, or ~/.config/dopishi/sparkle_ed_key!")
    print("Sparkle updates MUST be signed with Ed25519 or the updater will reject them as improperly signed.")
    exit(1)
}

func escapeHTML(_ string: String) -> String {
    return string
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

func renderInlineMarkdown(_ line: String) -> String {
    var result = escapeHTML(line)

    // Inline code: `code`
    result = result.replacingOccurrences(
        of: "`([^`]+)`",
        with: "<code>$1</code>",
        options: .regularExpression
    )
    // Bold: **text**
    result = result.replacingOccurrences(
        of: "\\*\\*(.+?)\\*\\*",
        with: "<strong>$1</strong>",
        options: .regularExpression
    )
    // Italic: *text*
    result = result.replacingOccurrences(
        of: "(?<!\\*)\\*([^*]+)\\*(?!\\*)",
        with: "<em>$1</em>",
        options: .regularExpression
    )
    // Links: [label](url) (allow http/https only)
    if let regex = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\((https?://[^\\s)]+)\\)") {
        let range = NSRange(result.startIndex..., in: result)
        result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "<a href=\"$2\">$1</a>")
    }
    return result
}

func markdownToHTML(_ markdown: String) -> String {
    let lines = markdown.components(separatedBy: .newlines)
    var htmlLines: [String] = []
    var inUnorderedList = false
    var inOrderedList = false

    func closeLists() {
        if inUnorderedList {
            htmlLines.append("</ul>")
            inUnorderedList = false
        }
        if inOrderedList {
            htmlLines.append("</ol>")
            inOrderedList = false
        }
    }

    for rawLine in lines {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            closeLists()
            continue
        }

        if trimmed.hasPrefix("### ") {
            closeLists()
            htmlLines.append("<h3>\(renderInlineMarkdown(String(trimmed.dropFirst(4))))</h3>")
        } else if trimmed.hasPrefix("## ") {
            closeLists()
            htmlLines.append("<h2>\(renderInlineMarkdown(String(trimmed.dropFirst(3))))</h2>")
        } else if trimmed.hasPrefix("# ") {
            closeLists()
            htmlLines.append("<h1>\(renderInlineMarkdown(String(trimmed.dropFirst(2))))</h1>")
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            if inOrderedList {
                htmlLines.append("</ol>")
                inOrderedList = false
            }
            if !inUnorderedList {
                htmlLines.append("<ul>")
                inUnorderedList = true
            }
            htmlLines.append("<li>\(renderInlineMarkdown(String(trimmed.dropFirst(2))))</li>")
        } else if let match = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            if inUnorderedList {
                htmlLines.append("</ul>")
                inUnorderedList = false
            }
            if !inOrderedList {
                htmlLines.append("<ol>")
                inOrderedList = true
            }
            let itemText = String(trimmed[match.upperBound...])
            htmlLines.append("<li>\(renderInlineMarkdown(itemText))</li>")
        } else {
            closeLists()
            htmlLines.append("<p>\(renderInlineMarkdown(trimmed))</p>")
        }
    }
    closeLists()
    return htmlLines.joined(separator: "\n")
}

func loadDescriptionHTML(from path: String?) -> String? {
    guard let path = path else { return nil }
    guard FileManager.default.fileExists(atPath: path) else {
        print("Error: Release notes file not found at \(path)")
        exit(1)
    }
    guard let rawContent = try? String(contentsOfFile: path, encoding: .utf8) else {
        print("Error: Could not read release notes file at \(path)")
        exit(1)
    }
    let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let lower = path.lowercased()
    let bodyHTML: String
    if lower.hasSuffix(".html") || lower.hasSuffix(".htm") {
        bodyHTML = trimmed
    } else {
        bodyHTML = markdownToHTML(trimmed)
    }

    // Prevent premature termination of CDATA sections
    let safeHTML = bodyHTML.replacingOccurrences(of: "]]>", with: "]]]]><![CDATA[>")
    print("Loaded release notes from \(path) (\(trimmed.count) chars)")
    return safeHTML
}

let descriptionHTML = loadDescriptionHTML(from: notesPath)

func generateItem(
    title: String,
    version: String,
    buildNumber: String,
    tag: String,
    zipPath: String,
    hardwareRequirement: String? = nil,
    descriptionHTML: String? = nil,
    pubDate: String
) -> String? {
    let zipURL = URL(fileURLWithPath: zipPath)
    guard FileManager.default.fileExists(atPath: zipPath) else {
        print("Notice: Zip not found at \(zipPath), skipping item")
        return nil
    }
    guard let zipData = try? Data(contentsOf: zipURL) else {
        print("Error: Could not read zip data at \(zipPath)")
        return nil
    }

    let fileSize = zipData.count
    let zipFilename = zipURL.lastPathComponent

    let sig: Data
    do {
        sig = try signingKey.signature(for: zipData)
    } catch {
        print("Error: Failed to sign \(zipFilename) with Ed25519: \(error)")
        exit(1)
    }
    let signatureBase64 = sig.base64EncodedString()
    print("Successfully signed \(zipFilename) with Ed25519 (size: \(fileSize) bytes)")

    let enclosureAttrs = [
        "url=\"https://github.com/luksiko/dopishi/releases/download/\(tag)/\(zipFilename)\"",
        "sparkle:version=\"\(buildNumber)\"",
        "sparkle:shortVersionString=\"\(version)\"",
        "length=\"\(fileSize)\"",
        "type=\"application/octet-stream\"",
        "sparkle:edSignature=\"\(signatureBase64)\""
    ].joined(separator: "\n        ")

    var hwLine = ""
    if let hw = hardwareRequirement {
        hwLine = "\n      <sparkle:hardwareRequirements>\(hw)</sparkle:hardwareRequirements>"
    }

    var descriptionBlock = ""
    if let html = descriptionHTML {
        descriptionBlock = "\n      <description><![CDATA[\(html)]]></description>"
    }

    return """
        <item>
          <title>\(title)</title>
          <pubDate>\(pubDate)</pubDate>\(descriptionBlock)
          <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>\(hwLine)
          <enclosure
            \(enclosureAttrs) />
        </item>
    """
}

let rfc822Formatter = DateFormatter()
rfc822Formatter.locale = Locale(identifier: "en_US_POSIX")
rfc822Formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
let pubDate = rfc822Formatter.string(from: Date())

var items: [String] = []

// 1. Arm64 item (first in list so Apple Silicon selects it first)
if let armPath = arm64ZipPath,
   let armItem = generateItem(
       title: "Dopishi \(version) (Apple Silicon)",
       version: version,
       buildNumber: buildNumber,
       tag: tag,
       zipPath: armPath,
       hardwareRequirement: "arm64",
       descriptionHTML: descriptionHTML,
       pubDate: pubDate
   ) {
    items.append(armItem)
}

// 2. Universal item (fallback for Intel and general systems)
if let universalItem = generateItem(
    title: "Dopishi \(version)",
    version: version,
    buildNumber: buildNumber,
    tag: tag,
    zipPath: universalZipPath,
    hardwareRequirement: nil,
    descriptionHTML: descriptionHTML,
    pubDate: pubDate
) {
    items.append(universalItem)
}

guard !items.isEmpty else {
    print("Error: No items generated for appcast")
    exit(1)
}

let itemsXML = items.joined(separator: "\n")
let appcastXML = """
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Dopishi Updates</title>
    <link>https://github.com/luksiko/dopishi</link>
    <description>Most recent updates for Dopishi</description>
    <language>en</language>
\(itemsXML)
  </channel>
</rss>
"""

do {
    try appcastXML.write(toFile: outputPath, atomically: true, encoding: .utf8)
    print("Generated appcast with \(items.count) item(s) at \(outputPath)")
} catch {
    print("Error writing appcast: \(error)")
    exit(1)
}
