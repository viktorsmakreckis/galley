import Foundation
import XCTest
@testable import GalleyCore

final class LinkOpenPolicyTests: XCTestCase {
    /// Follows the first link of `markdown`, the way a click does.
    private func decision(_ markdown: String, file: StaticString = #filePath, line: UInt = #line) throws -> LinkOpenDecision {
        let engine = DualGrammarEngine(markdown)
        let link = try XCTUnwrap(
            LinkTargetResolver.link(at: XCTUnwrap(UTF16CodeUnitOffset(exact: 1)), in: engine, references: .init(engine: engine)),
            markdown, file: file, line: line
        )
        guard case .externalURL(let url) = link.target else {
            XCTFail("\(markdown) stays in Galley", file: file, line: line)
            return .open
        }
        return LinkOpenPolicy.decision(for: url, displayText: link.displayText)
    }

    private func assertOpens(_ markdown: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try decision(markdown), .open, markdown, file: file, line: line)
    }

    private func assertAsks(
        _ markdown: String, _ address: String, not falseHost: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(
            try decision(markdown), .ask(LinkOpenQuestion(address: address, falseHost: falseHost)), markdown, file: file, line: line
        )
    }

    func testWebAndMailOpenAtOnceAndEverythingElseAsks() throws {
        for address in ["https://example.com/a", "http://example.com", "HTTPS://EXAMPLE.COM", "mailto:a@example.com"] {
            try assertOpens("[docs](\(address))")
            try assertOpens("<\(address)>")
        }
        try assertOpens("<me@example.com>")
        for address in [
            "smb://host/share", "ssh://host", "shortcuts://run-shortcut?name=x", "SMB://host/share", "javascript:alert(1)",
            "data:text/plain,x", "nobody:thing", "ftp://example.com/x", "https+x://example.com"
        ] {
            try assertAsks("[docs](\(address))", address)
        }
        try assertAsks("[ftp.example.com](ftp://ftp.example.com/x)", "ftp://ftp.example.com/x")
    }

    func testTextThatNamesTheSameHostOpensAtOnce() throws {
        for (text, address) in [
            ("https://example.com", "https://example.com/another/path"),
            ("http://example.com/a", "https://www.EXAMPLE.com:8080/b"),
            ("www.Example.com", "https://example.com"),
            ("example.com", "https://example.com./x"),
            ("example.com.", "https://example.com"),
            ("example.com:8080", "https://example.com"),
            ("https://example.com/very/lo…", "https://example.com/very/long"),
            ("https://example.com…", "https://example.com/very/long"),
            ("https://me@example.com", "https://example.com"),
            ("münchen.de", "https://xn--mnchen-3ya.de"),
            ("https://xn--mnchen-3ya.de", "https://münchen.de"),
            ("ex\u{AD}ample.com", "https://example.com"),
            ("**example**.com", "https://example.com")
        ] {
            try assertOpens("[\(text)](\(address))")
        }
    }

    func testTextThatNamesAnotherHostAsks() throws {
        let evil = "https://evil.example/x"
        for text in [
            "https://apple.com", "HTTP://WWW.Apple.com/login", "www.apple.com", "apple.com", "apple.com:443", " apple.com. ",
            "https://apple.com – sign in", "https://evil.example@apple.com",
            "`apple.com`", "**apple**.com", "~~apple.com~~", "![apple.com](logo.png)", "apple&#46;com", "apple\\.com",
            "ap\u{200B}ple.com", "\u{202A}apple.com", "apple\u{3002}com", "<b>apple.com</b>", "https://apple.com…"
        ] {
            try assertAsks("[\(text)](\(evil))", evil, not: "apple.com")
        }
        try assertAsks("[https://apple.com](https://apple.com@evil.example/)", "https://apple.com@evil.example/", not: "apple.com")
        try assertAsks("[apple.com](https://support.apple.com/)", "https://support.apple.com/", not: "apple.com")
        try assertAsks("[apple.com][r]\n\n[r]: \(evil)\n", evil, not: "apple.com")
        try assertAsks("[apple.com](https:evil.example)", "https:evil.example", not: "apple.com")
        try assertAsks("[apple.com](mailto:x@evil.example)", "mailto:x@evil.example", not: "apple.com")
        try assertAsks("[apple.com](smb://evil.example/x)", "smb://evil.example/x", not: "apple.com")
        // Only the second letter of the script tells them apart, so the address shows it.
        try assertAsks("[https://apple.com](https://аpple.com/)", "https://xn--pple-43d.com/", not: "apple.com")
        try assertAsks("[аpple.com](\(evil))", evil, not: "xn--pple-43d.com")
        try assertAsks("[пример.рф](\(evil))", evil, not: "xn--e1afmkfd.xn--p1ai")
    }

    func testTextThatOnlyHasDotsInItIsNoHost() throws {
        for text in [
            "node.js", "README.md", "setup.py", "main.rs", "install.sh", "main.tf", "e.g.", "i.e.", "U.S.", "v1.2", "1.2.3.4",
            "os.path", "System.out", "Array.from", "see apple.com", "apple", "apple.com/login", "localhost:3000", "a..com",
            "-a.com", "...", "12:30", "me@apple.com", "http://", "https:// apple.com", "docs", "", "👍.com"
        ] {
            XCTAssertNil(LinkOpenPolicy.hostNamed(by: text), text)
        }
        // A browser takes the backslash for a slash.
        XCTAssertEqual(LinkOpenPolicy.hostNamed(by: "https://apple.com\\@evil.example"), "apple.com")
        XCTAssertEqual(LinkOpenPolicy.hostNamed(by: "http://[::1]:80/x"), "::1")
        for text in ["notion.so", "allegro.pl", "bbc.co.uk", "t.co", "x.ai", "europa.eu", "ASP.NET"] {
            XCTAssertEqual(LinkOpenPolicy.hostNamed(by: text), text.lowercased())
        }
    }

    func testALongAddressKeepsTheHostInSight() throws {
        let long = String(repeating: "a", count: 5_000)
        func shown(_ address: String) throws -> String {
            guard case .ask(let question) = try decision("[apple.com](\(address))") else {
                XCTFail(address)
                return ""
            }
            XCTAssertLessThan(question.address.count, 300)
            return question.address
        }
        let user = try shown("https://apple.com\(long)@evil.example/\(long)?end=1")
        XCTAssertTrue(user.hasPrefix("https://apple.com"))
        XCTAssertTrue(user.contains("@evil.example/a"), user)
        XCTAssertTrue(user.hasSuffix("a?end=1"))
        XCTAssertTrue(try shown("https://apple.com.\(long).evil.example/x").hasSuffix(".evil.example/x"))
        XCTAssertTrue(try shown("https://evil.example?\(long)").hasPrefix("https://evil.example?aaa"))
        XCTAssertTrue(try shown("data:text/html,\(long)").hasPrefix("data:text/html,aaa"))
    }

    func testInvisibleCharactersAreWrittenOut() throws {
        try assertAsks("[apple.com](<https://evil.example/\u{202E}gpj.x\u{7}>)", "https://evil.example/%E2%80%AEgpj.x%07", not: "apple.com")
        XCTAssertEqual(LinkAddress.shortened("a\u{202E}b\u{2028}c\u{0}\u{200B}.md", limit: 50), "a%E2%80%AEb%E2%80%A8c%00%E2%80%8B.md")
        XCTAssertEqual(LinkAddress.shortened("Größe 👩‍👩‍👧 日本.md", limit: 50), "Größe 👩‍👩‍👧 日本.md")
        XCTAssertEqual(LinkAddress.shortened("0123456789", limit: 7), "012…789")
    }

    func testTheTextOfALinkIsWhatThePageShows() {
        func text(_ markdown: String, at offset: Int = 1) -> String? {
            let engine = DualGrammarEngine(markdown + "\n\n[r]: r.md\n")
            return LinkTargetResolver.link(
                at: UTF16CodeUnitOffset(exact: offset)!, in: engine, references: .init(engine: engine)
            )?.displayText
        }
        XCTAssertEqual(text("[a **b _c_** `d` ~~e~~ \\* &amp;](x.md)"), "a b c d e * &")
        XCTAssertEqual(text("[![pic *one*](p.png) two](x.md)"), "pic one two")
        XCTAssertEqual(text("[one][r]"), "one")
        XCTAssertEqual(text("[r]"), "r")
        XCTAssertEqual(text("<https://example.com/a>"), "https://example.com/a")
        XCTAssertEqual(text("> [one\n> two](x.md)", at: 4), "one\ntwo")
    }
}
