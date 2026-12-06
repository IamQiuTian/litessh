import Foundation

/// Splits a string into words the way a POSIX shell would for simple input:
/// whitespace separates words, single quotes are literal, double quotes allow
/// backslash escapes, and a backslash outside quotes escapes the next character.
/// No variable expansion or globbing happens.
public enum ShellWords {
    public struct UnterminatedQuote: Error, Equatable {}

    public static func split(_ text: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var hasWord = false
        var quote: Character?
        var escaping = false

        for character in text {
            if escaping {
                current.append(character)
                escaping = false
                continue
            }
            if quote == "'" {
                if character == "'" {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "\\" {
                escaping = true
                hasWord = true
                continue
            }
            if quote == "\"" {
                if character == "\"" {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                hasWord = true
                continue
            }
            if character.isWhitespace {
                if hasWord {
                    words.append(current)
                    current = ""
                    hasWord = false
                }
                continue
            }
            current.append(character)
            hasWord = true
        }

        if quote != nil || escaping {
            throw UnterminatedQuote()
        }
        if hasWord {
            words.append(current)
        }
        return words
    }
}
