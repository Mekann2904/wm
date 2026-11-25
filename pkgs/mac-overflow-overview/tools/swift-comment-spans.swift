import CryptoKit
import Foundation
import SwiftParser
import SwiftSyntax

func commentRow(_ kind: String, _ start: Int, _ end: Int) -> String {
    "comment\t\(kind)\t\(start)\t\(end - start)"
}

func triviaRows(_ trivia: Trivia, _ start: Int) -> [String] {
    var rows: [String] = []
    var offset = start
    for piece in trivia {
        let end = offset + piece.sourceLength.utf8Length
        switch piece {
        case .lineComment:
            rows.append(commentRow("line", offset, end))
        case .blockComment:
            rows.append(commentRow("block", offset, end))
        case .docLineComment:
            rows.append(commentRow("doc", offset, end))
        case .docBlockComment:
            rows.append(commentRow("docblock", offset, end))
        case .unexpectedText:
            rows.append(commentRow("unexpected", offset, end))
        default:
            break
        }
        offset = end
    }
    return rows
}

func spanRows(path: String, source: String) -> [String] {
    let tree = Parser.parse(source: source)
    var rows: [String] = []
    var tokens = tree.tokens(viewMode: .sourceAccurate).makeIterator()
    while let token = tokens.next() {
        let textStart = token.positionAfterSkippingLeadingTrivia.utf8Offset
        let textLength = token.text.utf8.count
        let textEnd = textStart + textLength
        for row in triviaRows(token.leadingTrivia, token.position.utf8Offset) {
            rows.append("\(path)\t\(row)")
        }
        for row in triviaRows(token.trailingTrivia, textEnd) {
            rows.append("\(path)\t\(row)")
        }
        switch token.tokenKind {
        case .stringSegment where token.text.contains("\n"):
            rows.append("\(path)\tstring\tsegment\t\(textStart)\t\(textLength)")
        case .shebang:
            rows.append("\(path)\t\(commentRow("shebang", textStart, textEnd))")
        default:
            break
        }
    }
    return rows
}

func fingerprint(source: String) -> String {
    let tree = Parser.parse(source: source)
    var hasher = SHA256()
    var tokens = tree.tokens(viewMode: .sourceAccurate).makeIterator()
    while let token = tokens.next() {
        guard token.tokenKind != TokenKind.endOfFile else {
            continue
        }
        for part in ["\(token.tokenKind)", token.text] {
            hasher.update(data: Data(part.utf8))
            hasher.update(data: [0])
        }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first else {
    FileHandle.standardError.write(Data("usage: spans|fingerprint <file>...\n".utf8))
    exit(2)
}

var output: [String] = []
for path in arguments.dropFirst() {
    guard let source = try? String(contentsOfFile: path, encoding: .utf8) else {
        FileHandle.standardError.write(Data("unreadable: \(path)\n".utf8))
        exit(2)
    }
    switch mode {
    case "spans":
        output.append(contentsOf: spanRows(path: path, source: source))
    case "fingerprint":
        output.append("\(path)\t\(fingerprint(source: source))")
    default:
        FileHandle.standardError.write(Data("usage: spans|fingerprint <file>...\n".utf8))
        exit(2)
    }
}
FileHandle.standardOutput.write(Data((output.joined(separator: "\n") + "\n").utf8))
