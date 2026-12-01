import XCTest
@testable import RustXcode

final class LexerTests: XCTestCase {
    private func kinds(_ code: String) -> [(String, TokenKind)] {
        let ns = code as NSString
        return Lexer.tokenize(ns, language: .rust).map { (ns.substring(with: $0.range), $0.kind) }
    }

    func testKeywordsAndDeclarations() {
        let k = kinds("pub fn main() { let mut x = 5; }")
        XCTAssertTrue(k.contains { $0 == ("pub", .keyword) })
        XCTAssertTrue(k.contains { $0 == ("fn", .keyword) })
        XCTAssertTrue(k.contains { $0 == ("main", .otherDeclaration) })
        XCTAssertTrue(k.contains { $0 == ("x", .otherDeclaration) })
        XCTAssertTrue(k.contains { $0 == ("5", .number) })
    }

    func testStringsCharsLifetimes() {
        let k = kinds(##"let s = r#"raw "q""#; let c = 'x'; fn f<'a>(v: &'a str) {}"##)
        XCTAssertTrue(k.contains { $0 == (##"r#"raw "q""#"##, .string) })
        XCTAssertTrue(k.contains { $0 == ("'x'", .character) })
        XCTAssertTrue(k.contains { $0 == ("'a", .lifetime) })
        XCTAssertTrue(k.contains { $0 == ("str", .otherType) })
    }

    func testCommentsMacrosAttributes() {
        let k = kinds("/// doc\n#[derive(Debug)]\nstruct P; // MARK: - Section\nprintln!(\"hi\");\n/* a /* nested */ b */")
        XCTAssertTrue(k.contains { $0 == ("/// doc", .docComment) })
        XCTAssertTrue(k.contains { $0 == ("#[derive(Debug)]", .attribute) })
        XCTAssertTrue(k.contains { $0 == ("P", .typeDeclaration) })
        XCTAssertTrue(k.contains { $0 == ("MARK: - Section", .mark) })
        XCTAssertTrue(k.contains { $0 == ("println!", .macro) })
        XCTAssertTrue(k.contains { $0 == ("/* a /* nested */ b */", .comment) })
    }

    func testTypesAndCalls() {
        let k = kinds("let v: Vec<Point> = Vec::new(); v.len(); MAX_SIZE;")
        XCTAssertTrue(k.contains { $0 == ("Vec", .otherType) })
        XCTAssertTrue(k.contains { $0 == ("Point", .projectType) })
        XCTAssertTrue(k.contains { $0 == ("new", .otherFunction) })
        XCTAssertTrue(k.contains { $0 == ("len", .projectFunction) })
        XCTAssertTrue(k.contains { $0 == ("MAX_SIZE", .projectConstant) })
    }

    func testPlaceholder() {
        let k = kinds("foo(<#a: i32#>, <#b#>)")
        XCTAssertEqual(k.filter { $0.1 == .placeholder }.map(\.0), ["<#a: i32#>", "<#b#>"])
    }
}

final class OutlineTests: XCTestCase {
    func testOutline() {
        let code = """
        use std::fmt;
        pub struct Point { pub x: f64, y: f64 }
        impl Point {
            pub fn new() -> Self { Point { x: 0.0, y: 0.0 } }
        }
        enum Shape { Circle(f64), Square }
        const MAX: usize = 10;
        macro_rules! square { ($x:expr) => { $x * $x }; }
        #[cfg(test)]
        mod tests {
            #[test]
            fn works() { assert!(true); }
        }
        """
        let ns = code as NSString
        let symbols = RustOutline.parse(tokens: Lexer.tokenize(ns, language: .rust), text: ns)
        XCTAssertEqual(symbols.map(\.name), ["Point", "impl Point", "Shape", "MAX", "square!", "tests"])
        XCTAssertEqual(symbols[0].children.map(\.name), ["x", "y"])
        XCTAssertEqual(symbols[1].children.first?.kind, .method)
        XCTAssertEqual(symbols[2].children.map(\.name), ["Circle", "Square"])
        XCTAssertEqual(symbols[5].children.first?.isTest, true)
    }
}

@MainActor
final class SnippetTests: XCTestCase {
    func testSnippetConversion() {
        let (text, cursor) = Snippet.toPlaceholders("push(${1:value})$0")
        XCTAssertEqual(text, "push(<#value#>)")
        XCTAssertNil(cursor == nil ? nil : (cursor! > 0 ? nil : cursor))
        let (t2, c2) = Snippet.toPlaceholders("vec![$0]")
        XCTAssertEqual(t2, "vec![]")
        XCTAssertEqual(c2, 5)
        let (t3, _) = Snippet.toPlaceholders(#"format!("\$1 {}", ${1:x})"#)
        XCTAssertEqual(t3, #"format!("$1 {}", <#x#>)"#)
    }

    func testShellWords() {
        XCTAssertEqual(ShellWords.split(#"--name "a b" 'c d' e\ f"#), ["--name", "a b", "c d", "e f"])
    }

    func testFuzzy() {
        XCTAssertNotNil(Fuzzy.match("mrs", in: "main.rs"))
        XCTAssertNil(Fuzzy.match("xyz", in: "main.rs"))
        XCTAssertGreaterThan(Fuzzy.match("main", in: "main.rs")!.score, Fuzzy.match("main", in: "domain_info.rs")!.score)
    }

    func testHunks() {
        let diff = "@@ -1,0 +2,2 @@\n+a\n+b\n@@ -10,1 +12,1 @@\n-x\n+y\n@@ -20,2 +23,0 @@\n"
        let h = GitModel.parseHunks(diff)
        XCTAssertEqual(h[1], .added)
        XCTAssertEqual(h[2], .added)
        XCTAssertEqual(h[11], .modified)
        XCTAssertEqual(h[22], .deleted)
    }
}
