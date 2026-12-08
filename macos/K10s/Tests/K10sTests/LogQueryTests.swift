import K10sCore
import XCTest

final class LogQueryTests: XCTestCase {
    private func q(_ s: String) throws -> LogQuery { try LogQuery.parse(s) }

    private func error(_ s: String) -> String? {
        do { _ = try LogQuery.parse(s); return nil } catch { return (error as? LogQueryError)?.message }
    }

    func testEmptyMatchesEverything() throws {
        XCTAssertTrue(try q("").isEmpty)
        XCTAssertTrue(try q("   ").matches(text: "anything"))
    }

    func testWordsAreCaseInsensitiveSubstringsAndImplicitAnd() throws {
        let query = try q("error db")
        XCTAssertTrue(query.matches(text: "ERROR: DB down"))
        XCTAssertFalse(query.matches(text: "error: cache down"))
    }

    func testPhrase() throws {
        let query = try q("\"connection refused\"")
        XCTAssertTrue(query.matches(text: "dial tcp: Connection refused"))
        XCTAssertFalse(query.matches(text: "connection was refused"))
    }

    func testExclude() throws {
        for s in ["error -healthz", "error NOT healthz", "error AND NOT healthz"] {
            let query = try q(s)
            XCTAssertTrue(query.matches(text: "error in handler"), s)
            XCTAssertFalse(query.matches(text: "error GET /healthz"), s)
        }
    }

    func testAndBindsTighterThanOr() throws {
        let query = try q("a b OR c")
        XCTAssertTrue(query.matches(text: "c"))
        XCTAssertTrue(query.matches(text: "a b"))
        XCTAssertFalse(query.matches(text: "a"))
    }

    func testParentheses() throws {
        let query = try q("a (b OR c)")
        XCTAssertFalse(query.matches(text: "c"))
        XCTAssertTrue(query.matches(text: "a c"))
        XCTAssertTrue(try q("-(a OR b)").matches(text: "c"))
        XCTAssertFalse(try q("-(a OR b)").matches(text: "b"))
    }

    func testLowerCaseOperatorsArePlainWords() throws {
        XCTAssertFalse(try q("a or b").matches(text: "a b"))
        XCTAssertTrue(try q("a or b").matches(text: "a or b"))
    }

    func testRegex() throws {
        let query = try q("/5\\d\\d / NOT GET")
        XCTAssertTrue(query.matches(text: "POST /x 503 12ms"))
        XCTAssertFalse(query.matches(text: "GET /x 503 12ms"))
        XCTAssertFalse(query.matches(text: "POST /x 200 12ms"))
        XCTAssertTrue(try q("/a\\/b/").matches(text: "x a/b y"))
    }

    func testFields() throws {
        let pod = try q("-pod:canary")
        XCTAssertTrue(pod.matches(text: "x", pod: "abc12"))
        XCTAssertFalse(pod.matches(text: "x", pod: "web-canary-1"))
        XCTAssertTrue(try q("container:side").matches(text: "x", container: "sidecar"))
        XCTAssertTrue(try q("pod:\"web 1\"").matches(text: "x", pod: "web 1"))
        XCTAssertTrue(try q("pod:/^web-\\d$/").matches(text: "x", pod: "web-3"))
    }

    func testLevel() throws {
        XCTAssertTrue(try q("level:error").matches(text: "panic: boom"))
        XCTAssertTrue(try q("level:warn").matches(text: "WARNING disk"))
        XCTAssertFalse(try q("level:warn").matches(text: "error and warn"))
        XCTAssertTrue(try q("level:info").matches(text: "started"))
        XCTAssertEqual(logLevel("Fatal"), .error)
    }

    func testColonTextIsNotAField() throws {
        XCTAssertTrue(try q("12:30").matches(text: "at 12:30:00"))
        XCTAssertTrue(try q("error:").matches(text: "Error: x"))
    }

    func testHighlights() throws {
        XCTAssertEqual(try q("error \"db down\" -healthz pod:x /re/ OR warn").highlights, ["error", "db down", "warn"])
    }

    func testContainerPrefix() {
        XCTAssertEqual(LogQuery.containerPrefix(of: "[app] hello"), "app")
        XCTAssertNil(LogQuery.containerPrefix(of: "[INFO some] hello"))
        XCTAssertNil(LogQuery.containerPrefix(of: "hello"))
    }

    func testErrors() {
        XCTAssertEqual(error("\"open"), "Unclosed quote.")
        XCTAssertNotNil(error("/open"))
        XCTAssertEqual(error("(a"), "Missing ).")
        XCTAssertEqual(error("a)"), "Unexpected ).")
        XCTAssertEqual(error("a OR"), "OR needs a term on both sides.")
        XCTAssertEqual(error("AND a"), "Unexpected AND.")
        XCTAssertEqual(error("a NOT"), "NOT needs a term after it.")
        XCTAssertEqual(error("/[/"), "Bad regex /[/.")
        XCTAssertEqual(error("level:debug"), "level: is error, warn or info.")
        XCTAssertEqual(error("pod:"), "pod: needs a value.")
        XCTAssertNotNil(error("foo:bar"))
    }
}
