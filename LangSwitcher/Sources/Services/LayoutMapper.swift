import Foundation

// MARK: - Layout Mapper
// Maps characters from one keyboard layout to another based on physical key positions

final class LayoutMapper {
    
    /// Convert text typed in `sourceLayout` to what it would be in `targetLayout`
    /// by mapping each character through physical key position
    static func convert(
        text: String,
        from sourceLayoutID: String,
        to targetLayoutID: String
    ) -> String? {
        guard let reverseSource = LayoutCharacterMap.reverseCharacterMap(for: sourceLayoutID) else {
            NSLog("[LangSwitcher] LayoutMapper.convert: no characterMap for source '\(sourceLayoutID)'")
            return nil
        }
        guard let targetMap = LayoutCharacterMap.characterMap(for: targetLayoutID) else {
            NSLog("[LangSwitcher] LayoutMapper.convert: no characterMap for target '\(targetLayoutID)'")
            return nil
        }
        
        // Punctuation preservation rule:
        // If the source char is NOT a letter and the converted result is also NOT a letter,
        // keep the original character. This handles cases like "?" -> "," where the user
        // intentionally typed "?" and it should stay "?", not become ",".
        // But ";" -> "ж" still converts because the target is a letter.
        let isPolishSource = sourceLayoutID.lowercased().contains("polish")
        let reverseSourceOption = LayoutCharacterMap.reverseOptionCharacterMap(for: sourceLayoutID) ?? [:]
        let targetOptionMap = LayoutCharacterMap.optionCharacterMap(for: targetLayoutID) ?? [:]

        var result = ""
        var unmappedCount = 0
        for char in text {
            if let physicalKey = reverseSource[char],
               let targetChar = targetMap[physicalKey] {
                // Punctuation preservation: if source is non-letter and target is also non-letter,
                // the user likely typed this punctuation intentionally — keep it as-is
                if !char.isLetter && !targetChar.isLetter {
                    result.append(char)
                } else {
                    result.append(targetChar)
                }
            } else if isPolishSource,
                      let baseKey = LayoutCharacterMap.polishDiacriticBases[char],
                      let targetChar = targetMap[baseKey] {
                result.append(targetChar)
            } else if let optionKey = reverseSourceOption[char] {
                if let targetOptionChar = targetOptionMap[optionKey], targetOptionChar.isLetter {
                    result.append(targetOptionChar)
                } else if let targetBaseChar = targetMap[optionKey] {
                    result.append(targetBaseChar)
                } else {
                    result.append(char)
                }
            } else {
                // Character not in mapping (e.g., space, numbers that don't change, emoji)
                result.append(char)
                if char.isLetter {
                    unmappedCount += 1
                }
            }
        }
        
        NSLog("[LangSwitcher] LayoutMapper.convert: '\(text)' -> '\(result)' (unmappedLetters=\(unmappedCount))")
        return result
    }

    /// Maps a trailing punctuation trigger character (e.g. `/` -> `.` or `?` -> `,` from US to RussianWin)
    /// when a word was auto-corrected across layouts. Preserves whitespace, newlines, and non-punctuation.
    static func convertTriggerPunctuation(
        _ char: Character,
        from sourceLayoutID: String,
        to targetLayoutID: String
    ) -> Character {
        guard !char.isWhitespace, !char.isNewline, !char.isLetter, !char.isNumber else {
            return char
        }
        guard let reverseSource = LayoutCharacterMap.reverseCharacterMap(for: sourceLayoutID),
              let targetMap = LayoutCharacterMap.characterMap(for: targetLayoutID),
              let physicalKey = reverseSource[char],
              let targetChar = targetMap[physicalKey],
              targetChar.isPunctuation else {
            return char
        }
        return targetChar
    }
    
    /// Try to detect which layout a text was likely typed in
    /// Returns the layout ID with the highest confidence
    static func detectSourceLayout(
        text: String,
        candidateLayouts: [String]
    ) -> String? {
        // Simple heuristic: check which layout's character set contains most of the characters
        var bestMatch: String?
        var bestScore = 0
        let currentLayoutID = KeyboardLayoutDetector.getCurrentLayout()?.id
        
        for layoutID in candidateLayouts {
            guard let layoutChars = LayoutCharacterMap.characterSet(for: layoutID) else {
                NSLog("[LangSwitcher] detectSourceLayout: no characterMap for '\(layoutID)'")
                continue
            }
            let score = text.filter { layoutChars.contains($0) }.count
            NSLog("[LangSwitcher] detectSourceLayout: layout '\(layoutID)' score=\(score) for '\(text)'")
            if score > bestScore {
                bestScore = score
                bestMatch = layoutID
            } else if score == bestScore && score > 0,
                      let currentID = currentLayoutID,
                      layoutID.caseInsensitiveCompare(currentID) == .orderedSame {
                bestMatch = layoutID
            }
        }
        
        NSLog("[LangSwitcher] detectSourceLayout: best match = '\(bestMatch ?? "nil")' (score=\(bestScore))")
        return bestMatch
    }
}
