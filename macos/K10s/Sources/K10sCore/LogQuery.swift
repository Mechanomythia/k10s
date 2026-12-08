import Foundation

// The log filter query language (ADR 0011). Case-insensitive throughout.
//
//   query   = or
//   or      = and { "OR" and }
//   and     = unary { ["AND"] unary }      ; juxtaposition means AND
//   unary   = ("NOT" | "-") unary | primary
//   primary = "(" or ")" | field | atom
//   field   = name ":" atom                 ; name: pod | container | level
//   atom    = word | "\"" phrase "\"" | "/" regex "/"

/// The level a log line is shown and filtered as: the first of error, warn that it mentions.
public enum LogLevel: String, CaseIterable, Sendable {
    case error, warn, info
}

public func logLevel(_ line: String) -> LogLevel {
    let lower = line.lowercased()
    if ["error", "fatal", "panic"].contains(where: { lower.contains($0) }) { return .error }
    if lower.contains("warn") { return .warn }
    return .info
}

public struct LogQueryError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct LogQuery {
    enum Field: String, CaseIterable { case pod, container, level }

    enum Matcher {
        case text(String)
        case regex(NSRegularExpression)

        func matches(_ s: String) -> Bool {
            switch self {
            case .text(let t): return s.range(of: t, options: .caseInsensitive) != nil
            case .regex(let r): return r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
            }
        }
    }

    indirect enum Node {
        case match(Field?, Matcher)
        case not(Node)
        case and(Node, Node)
        case or(Node, Node)
    }

    let root: Node?

    /// The query that matches every line.
    public init() { root = nil }
    init(root: Node?) { self.root = root }

    public var isEmpty: Bool { root == nil }

    public static func parse(_ query: String) throws -> LogQuery {
        var p = Parser(tokens: try lex(query))
        return LogQuery(root: try p.parse())
    }

    /// `pod` is the line's pod (or the pod of a single-pod view); `container` the line's container, if known.
    public func matches(text: String, pod: String = "", container: String = "") -> Bool {
        guard let root else { return true }
        return Self.eval(root, text: text, pod: pod, container: container)
    }

    /// Words and phrases the query looks for (not under NOT and not in a field), to highlight in shown lines.
    public var highlights: [String] {
        var out: [String] = []
        func walk(_ n: Node) {
            switch n {
            case .match(nil, .text(let t)): out.append(t)
            case .match: break
            case .not: break
            case .and(let a, let b), .or(let a, let b): walk(a); walk(b)
            }
        }
        if let root { walk(root) }
        return out
    }

    /// The container of a line from an all-containers stream, which the engine prefixes "[container] ".
    public static func containerPrefix(of line: String) -> String? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let name = line[line.index(after: line.startIndex)..<close]
        return name.isEmpty || name.contains(" ") ? nil : String(name)
    }

    private static func eval(_ n: Node, text: String, pod: String, container: String) -> Bool {
        switch n {
        case .match(nil, let m): return m.matches(text)
        case .match(.pod?, let m): return m.matches(pod)
        case .match(.container?, let m): return m.matches(container)
        case .match(.level?, let m):
            // level:warn is exact, so level:e does not also match error lines.
            let level = logLevel(text).rawValue
            if case .text(let t) = m { return t.lowercased() == level }
            return m.matches(level)
        case .not(let a): return !eval(a, text: text, pod: pod, container: container)
        case .and(let a, let b): return eval(a, text: text, pod: pod, container: container) && eval(b, text: text, pod: pod, container: container)
        case .or(let a, let b): return eval(a, text: text, pod: pod, container: container) || eval(b, text: text, pod: pod, container: container)
        }
    }

    // MARK: lexer

    enum Token: Equatable {
        case lparen, rparen, and, or, not, minus
        case word(String), phrase(String), regex(String)
        case field(String)
    }

    static func lex(_ s: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(s)
        var i = 0
        /// Reads up to the closing `end`; a backslash keeps the next character (and itself, for regexes).
        func delimited(_ end: Character, keepEscapes: Bool) -> String? {
            var out = ""
            i += 1
            while i < chars.count {
                let c = chars[i]
                if c == "\\", i + 1 < chars.count {
                    if keepEscapes && chars[i + 1] != end { out.append(c) }
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                if c == end { i += 1; return out }
                out.append(c)
                i += 1
            }
            return nil
        }
        func atom() throws -> Token? {
            guard i < chars.count else { return nil }
            switch chars[i] {
            case "\"":
                guard let p = delimited("\"", keepEscapes: false) else { throw LogQueryError("Unclosed quote.") }
                return .phrase(p)
            case "/":
                guard let r = delimited("/", keepEscapes: true) else {
                    throw LogQueryError("Unclosed /regex/. Quote text that starts with a slash: \"/healthz\".")
                }
                return .regex(r)
            default:
                var w = ""
                while i < chars.count, !chars[i].isWhitespace, !"()\"".contains(chars[i]) {
                    w.append(chars[i]); i += 1
                    // Stop after "name:" when a quoted phrase or /regex/ follows.
                    if w.last == ":", i < chars.count, chars[i] == "/" { break }
                }
                return w.isEmpty ? nil : .word(w)
            }
        }

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c == "(" { tokens.append(.lparen); i += 1; continue }
            if c == ")" { tokens.append(.rparen); i += 1; continue }
            if c == "-", i + 1 < chars.count, !chars[i + 1].isWhitespace {
                tokens.append(.minus); i += 1; continue
            }
            guard let t = try atom() else { continue }
            guard case .word(let w) = t else { tokens.append(t); continue }
            switch w {
            case "AND": tokens.append(.and)
            case "OR": tokens.append(.or)
            case "NOT": tokens.append(.not)
            default:
                // name:value, name:"phrase" or name:/regex/. A trailing colon ("error:") and text whose
                // part before the colon is not all letters ("12:30") are plain text.
                if let colon = w.firstIndex(of: ":"), colon != w.startIndex, w[..<colon].allSatisfy(\.isLetter) {
                    let name = String(w[..<colon])
                    let rest = String(w[w.index(after: colon)...])
                    let attached = rest.isEmpty && i < chars.count && "\"/".contains(chars[i])
                    if rest.isEmpty, !attached, let f = Field(rawValue: name.lowercased()) {
                        throw LogQueryError("\(f.rawValue): needs a value.")
                    }
                    if !rest.isEmpty || attached {
                        guard let f = Field(rawValue: name.lowercased()) else {
                            throw LogQueryError("Unknown field \(name). Fields are pod, container and level; quote other text with a colon.")
                        }
                        tokens.append(.field(f.rawValue))
                        if attached, let a = try atom() { tokens.append(a) } else { tokens.append(.word(rest)) }
                        continue
                    }
                }
                tokens.append(.word(w))
            }
        }
        return tokens
    }

    // MARK: parser

    struct Parser {
        let tokens: [Token]
        var pos = 0

        var peek: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func parse() throws -> Node? {
            guard !tokens.isEmpty else { return nil }
            let n = try or()
            if let t = peek {
                throw LogQueryError(t == .rparen ? "Unexpected )." : "Unexpected \(Self.describe(t)).")
            }
            return n
        }

        mutating func or() throws -> Node {
            var left = try and()
            while peek == .or {
                pos += 1
                guard startsUnary else { throw LogQueryError("OR needs a term on both sides.") }
                left = .or(left, try and())
            }
            return left
        }

        mutating func and() throws -> Node {
            var left = try unary()
            while true {
                if peek == .and {
                    pos += 1
                    guard startsUnary else { throw LogQueryError("AND needs a term on both sides.") }
                } else if !startsUnary {
                    return left
                }
                left = .and(left, try unary())
            }
        }

        mutating func unary() throws -> Node {
            if peek == .not || peek == .minus {
                let op = peek == .not ? "NOT" : "-"
                pos += 1
                guard startsUnary else { throw LogQueryError("\(op) needs a term after it.") }
                return .not(try unary())
            }
            return try primary()
        }

        var startsUnary: Bool {
            switch peek {
            case .none, .rparen?, .and?, .or?: return false
            default: return true
            }
        }

        mutating func primary() throws -> Node {
            guard let t = peek else { throw LogQueryError("Missing a term.") }
            pos += 1
            switch t {
            case .lparen:
                guard startsUnary else { throw LogQueryError(peek == .rparen ? "Empty ( )." : "Missing a term after (.") }
                let n = try or()
                guard peek == .rparen else { throw LogQueryError("Missing ).") }
                pos += 1
                return n
            case .field(let name):
                let field = Field(rawValue: name)!
                guard let v = peek, let m = try Self.matcher(v) else { throw LogQueryError("\(name): needs a value.") }
                pos += 1
                if field == .level, case .text(let t) = m, LogLevel(rawValue: t.lowercased()) == nil {
                    throw LogQueryError("level: is error, warn or info.")
                }
                return .match(field, m)
            default:
                guard let m = try Self.matcher(t) else { throw LogQueryError("Unexpected \(Self.describe(t)).") }
                return .match(nil, m)
            }
        }

        static func matcher(_ t: Token) throws -> Matcher? {
            switch t {
            case .word(let w), .phrase(let w): return .text(w)
            case .regex(let r):
                do {
                    return .regex(try NSRegularExpression(pattern: r, options: .caseInsensitive))
                } catch {
                    throw LogQueryError("Bad regex /\(r)/.")
                }
            default: return nil
            }
        }

        static func describe(_ t: Token) -> String {
            switch t {
            case .lparen: return "("
            case .rparen: return ")"
            case .and: return "AND"
            case .or: return "OR"
            case .not: return "NOT"
            case .minus: return "-"
            case .word(let w), .phrase(let w): return w
            case .regex(let r): return "/\(r)/"
            case .field(let f): return "\(f):"
            }
        }
    }
}
