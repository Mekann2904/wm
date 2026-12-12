import Foundation

/// How many words follow a command's name on a command line; one rule for the core's commands
/// and the plugins'.
public enum CommandArguments: Equatable {
    /// None. One more word is refused.
    case noWords
    /// At most one; a missing word is `missing`.
    case oneWord(missing: String)
    /// The daemon reads the words and answers for a wrong one.
    case manyWords

    /// Why `words` do not follow the rule, or nil when they do.
    package func refusal(for words: [String]) -> String? {
        switch self {
        case .noWords where !words.isEmpty: return "takes no argument"
        case .oneWord where words.count > 1: return "takes one argument"
        default: return nil
        }
    }

    /// The words a command runs with for `words`: those the request brought, or the rule's where
    /// it left its only one out.
    package func accepted(_ words: [String]) -> [String] {
        switch self {
        case .noWords: return []
        case .oneWord(missing: let missing): return [words.first ?? missing]
        case .manyWords: return words
        }
    }
}
