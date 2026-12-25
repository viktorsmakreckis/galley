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
            ("**example**.com", "https://example.com"),
            ("docs", "https://münchen.de/ü%20x"),
            ("docs", "http://me:pw@[::1]:8080/x"),
            ("docs", "http://my_host-1:3000")
        ] {
            try assertOpens("[\(text)](\(address))")
        }
    }

    func testTextThatNamesAnotherHostAsks() throws {
        let evil = "https://evil.example/x"
        for text in [
            "https://apple.com", "HTTP://WWW.Apple.com/login", "www.apple.com", "apple.com", "apple.com:443", " apple.com. ",
            "https://apple.com – sign in", "https://evil.example@apple.com",
            "https:///apple.com/login", "https:/apple.com", "https:apple.com", "https:\\\\\\\\apple.com", "https:// apple.com",
            "https://\napple.com", "apple.com/login", "Apple.com?x=1", "apple.com#a", "apple.com:443/login", "apple.com\\\\login",
            "apple.com/?to=https://evil.example", "Visit https://apple.com", "🔒 https://apple.com", "→ HTTP://apple.com/login",
            "(https://apple.com)", "“https://apple.com”", "https://apple.com or https://evil.example",
            "`apple.com`", "**apple**.com", "~~apple.com~~", "![apple.com](logo.png)", "apple&#46;com", "apple\\.com",
            "ap\u{200B}ple.com", "h\u{34F}ttps:/\u{FE0F}/apple.com", "\u{202A}apple.com", "apple\u{3002}com", "<b>apple.com</b>", "https://apple.com…"
        ] {
            try assertAsks("[\(text)](\(evil))", evil, not: "apple.com")
        }
        try assertAsks("[https://apple.com](https://apple.com@evil.example/)", "https://apple.com@evil.example/", not: "apple.com")
        try assertAsks("[apple.com](https://support.apple.com/)", "https://support.apple.com/", not: "apple.com")
        try assertAsks("[apple.com][r]\n\n[r]: \(evil)\n", evil, not: "apple.com")
        try assertAsks("[apple.com](https:evil.example)", "https://evil.example", not: "apple.com")
        try assertAsks("[apple.com](mailto:x@evil.example)", "mailto:x@evil.example", not: "apple.com")
        try assertAsks("[apple.com](smb://evil.example/x)", "smb://evil.example/x", not: "apple.com")
        // Only the second letter of the script tells them apart, so the address shows it.
        try assertAsks("[https://apple.com](https://аpple.com/)", "https://xn--pple-43d.com/", not: "apple.com")
        try assertAsks("[аpple.com](\(evil))", evil, not: "xn--pple-43d.com")
        try assertAsks("[пример.рф](\(evil))", evil, not: "xn--e1afmkfd.xn--p1ai")
    }

    func testBlankAndLookalikeCharactersDoNotHideAnAddress() throws {
        for text in [
            "\u{2800}apple.com", "apple\u{2800}.com", "ht\u{2800}tps://apple.com", "apple\u{200A}.com", "\u{3164}apple.com",
            "ap\u{34F}ple.com", "apple.com\u{FE0F}", "apple\u{2006}.com", "apple\u{205F}.com",
            "apple\u{FF0E}com", "apple\u{2024}com", "apple\u{FF61}com", "apple\u{A4F8}com",
            "apple.com\u{FF0F}login", "apple.com\u{2215}login", "apple.com\u{2044}login", "apple.com\u{29F8}login",
            "https:\u{2215}\u{2215}apple.com", "https\u{A789}//apple.com", "Visit https\u{FF1A}\u{FF0F}\u{FF0F}apple.com",
            "\u{FF48}\u{FF54}\u{FF54}\u{FF50}\u{FF53}://apple.com"
        ] {
            try assertAsks("[\(text)](https://evil.example/x)", "https://evil.example/x", not: "apple.com")
        }
        try assertAsks("[https:\u{2215}\u{2215} sign in](https://evil.example/x)", "https://evil.example/x")
        for text in [
            "example\u{FF0E}com", "\u{2800}docs", "1\u{2044}2", "docs\u{202F}: a\u{2215}b",
            "１．はじめに", "第１章．概要", "第２章．ITの基礎"
        ] {
            try assertOpens("[\(text)](https://example.com/x)")
        }
        // Without the blank, the text would name the host that the link goes to. With it, a reader sees apple.com.
        guard case .ask = try decision("[https://apple.com\u{2800}.evil.example](https://apple.com.evil.example/)") else {
            return XCTFail("opens")
        }
    }

    func testAStatusIsNoHost() throws {
        for text in ["HTTP:404", "http:500"] {
            try assertOpens("[\(text)](https://example.com/x)")
        }
        for (text, host) in [("HTTP:404/apple.com", "404"), ("http://404", "404"), ("https:404.apple.com", "404.apple.com")] {
            guard case .ask(let question) = try decision("[\(text)](https://example.com/x)") else {
                XCTFail(text)
                continue
            }
            XCTAssertTrue(["0.0.1.148", host].contains(question.falseHost), "\(text): \(question.falseHost ?? "-")")
        }
    }

    func testTextThatOnlyHasDotsInItIsNoHost() throws {
        for text in [
            "node.js", "README.md", "setup.py", "main.rs", "install.sh", "main.tf", "e.g.", "i.e.", "U.S.", "v1.2", "1.2.3.4",
            "os.path", "System.out", "Array.from", "see apple.com", "apple", "localhost:3000", "a..com",
            "-a.com", "...", "12:30", "me@apple.com", "http://", "docs", "", "👍.com",
            "and/or", "TCP/IP", "src/main.pl", "README.md/x", "a.b/c", "http or https", "Use http:// or https://"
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

    func testTextThatStartsLikeAnAddressButNamesNoHostAsks() throws {
        for text in ["https://", "http:/", "HTTPS:///", "https: // sign in", "https:// sign in", "https://?x"] {
            try assertAsks("[\(text)](https://evil.example/x)", "https://evil.example/x")
        }
        for text in ["HTTP: a guide", "HTTPS:", "http or https"] {
            try assertOpens("[\(text)](https://example.com/x)")
        }
    }

    func testASameHostInFrontOfAPathOrInsideATextOpensAtOnce() throws {
        for text in [
            "github.com/a/b", "GitHub.com:443/a", "github.com?tab=x", "https:///github.com", "Visit https://github.com/a.",
            "https://github.com/a?from=https://example.com"
        ] {
            try assertOpens("[\(text)](https://www.github.com/a/b)")
        }
    }

    /// Browsers read all of these as `https://evil.example/x`.
    func testTheSlashesAfterTheSchemeAreWrittenOut() throws {
        let long = String(repeating: "paypal.com.", count: 40)
        let tail = String(repeating: "b", count: 500)
        for slashes in ["", "/", "//", "///", "/////", "\\", "\\\\", "/\\/", "/ /", "/\t/", "/\u{FE0F}/"] {
            let name = slashes.debugDescription
            let target = LinkTargetResolver.target(forDestination: "https:\(slashes)evil.example/x")
            XCTAssertEqual(target, .externalURL(URL(string: "https://evil.example/x")!), name)
            guard case .externalURL(let url) = LinkTargetResolver.target(forDestination: "https:\(slashes)\(long)evil.example/\(tail)") else {
                XCTFail(name)
                continue
            }
            for limit in [200, 300] {
                XCTAssertTrue(LinkAddress.shortened(url, limit: limit).contains(".paypal.com.evil.example/bbb"), name)
            }
        }
        XCTAssertEqual(LinkTargetResolver.target(forDestination: "///evil.example"), .externalURL(URL(string: "https://evil.example")!))
        XCTAssertEqual(LinkTargetResolver.target(forDestination: "smb:///x"), .externalURL(URL(string: "smb:///x")!))
    }

    /// A browser may drop such characters, so the real host could stand far from the end.
    func testAnAddressWithAnUnclearHostAsksAndShowsItWhole() throws {
        let hidden = String(repeating: "%C2%AD", count: 40)
        for address in [
            "https://evil.example\(hidden)/x", "https:%5C%5Cevil.example/x", "https://evil.example%2F.apple.com/x", "https://?evil.example"
        ] {
            try assertAsks("[docs](\(address))", address.replacingOccurrences(of: "https:%", with: "https://%"))
        }
    }

    func testAnUnclearHostThatIsTooLongToReadIsRefused() throws {
        let hidden = String(repeating: "%C2%AD", count: 1_000)
        for scheme in ["https", "smb"] {
            let address = "\(scheme)://paypal.com\(hidden).evil.example/login"
            XCTAssertEqual(try decision("[docs](\(address))"), .refuse)
            let shown = LinkAddress.shortened(try XCTUnwrap(URL(string: address)), limit: 200)
            XCTAssertLessThan(shown.count, 200)
            XCTAssertTrue(shown.contains(".evil.example/login"), shown)
        }
        let clear = "https://" + String(repeating: "paypal.com.", count: 100) + "evil.example/"
        try assertOpens("[docs](\(clear))")
    }

    func testOnlyTheSchemeItselfStandsInFrontOfAHost() throws {
        let long = String(repeating: "x", count: 5_000)
        for address in ["shortcuts:\(long)://x", "data:\(long)://x"] {
            guard case .ask(let question) = try decision("[docs](\(address))") else {
                XCTFail(String(address.prefix(20)))
                continue
            }
            XCTAssertLessThanOrEqual(question.address.count, 200)
        }
    }

    func testALongPortLeavesTheHostInSight() throws {
        let url = try XCTUnwrap(URL(string: "https://evil.example:\(String(repeating: "0", count: 200))443/x"))
        XCTAssertEqual(LinkAddress.shortened(url, limit: 200), "https://evil.example:0000…0443/x")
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
