import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// A replace rule whose replacement starts with `@js:` is a script, as in legado-E and MD3
/// (`RegexExtensions.kt` `CharSequence.replace`): on the regex path each match is handed to
/// the script as `result`, and what it returns is the replacement, its backslashes escaped
/// (`quoteReplacementJs`) before `Matcher.appendReplacement`. Upstream Legado has no such
/// replacement and inserts the text. We inserted the script itself, so every chapter showed
/// it in place of the text (回饋中心 #320, 3.0.3 (167)).
@Suite("Replace rules with @js: replacements", .serialized)
struct ReplaceRuleScriptTests {

    private static func rule(_ pattern: String, _ replacement: String, regex: Bool = true) -> ReplaceRule {
        ReplaceRule(name: "ReplaceRuleScriptTests", pattern: pattern, replacement: replacement, isRegex: regex)
    }

    /// The text both entry points leave, required to agree.
    private static func applied(_ rules: [ReplaceRule], to text: String) -> String {
        let string = ReplaceRuleEngine.apply(rules, to: text)
        let attributed = NSMutableAttributedString(string: text)
        ReplaceRuleEngine.apply(rules, to: attributed, from: 0)
        #expect(attributed.string == string)
        return string
    }

    @Test("the script's return value replaces each match")
    func scriptReplacesMatch() {
        #expect(Self.applied([Self.rule("[\\s\\S]+", "@js:result.replace(/a/g,'b')")], to: "aaa") == "bbb")
    }

    @Test("the script runs once per match, with that match as result")
    func scriptRunsPerMatch() {
        let rules = [Self.rule("\\d+", "@js:'<' + result + '>'")]
        #expect(Self.applied(rules, to: "a1b20") == "a<1>b<20>")
    }

    /// `[\s\S]*` matches the whole chapter and then the empty string at its end, which is
    /// why #320's screenshot showed the script twice. The script runs for both.
    @Test("a whole-text rule also runs on the trailing empty match")
    func wholeTextRule() {
        #expect(Self.applied([Self.rule("[\\s\\S]*", "@js:result.replace(/a/g,'b')")], to: "aaa") == "bbb")
    }

    /// #320's rule: its script assigns to `r`, which neither fork binds (legado-E binds
    /// `result`, `chapter`, `book`, `java`; MD3 the first three), so Rhino throws on the first
    /// line and `ContentProcessor` logs the error and keeps the chapter.
    @Test("a script that throws leaves the text as it was")
    func scriptErrorKeepsText() {
        let script = "@js:\nr=r.replace(/女ヨ/gi,'妇')\nr=r.replace(/操/gi,'草')"
        let text = "第一章\n操女ヨ"
        #expect(Self.applied([Self.rule("[\\s\\S]*", script)], to: text) == text)
    }

    @Test("the rules after a failing script still apply")
    func rulesAfterScriptErrorApply() {
        let rules = [Self.rule("a", "@js:undefinedName.call()"), Self.rule("a", "b")]
        #expect(Self.applied(rules, to: "aa") == "bb")
    }

    /// Rhino's `undefined` comes back as null, and Kotlin's `null.toString()` is "null"
    /// (`RhinoScriptEngine.unwrapReturnValue`, then `.toString()` in `RegexExtensions.kt`).
    @Test("a script that returns nothing inserts null, as Legado does")
    func undefinedInsertsNull() {
        #expect(Self.applied([Self.rule("a", "@js:void 0")], to: "xay") == "xnully")
    }

    /// `quoteReplacementJs` escapes only backslashes, so `appendReplacement` still expands
    /// `$1` in what the script returns, while a backslash stays a backslash.
    @Test("the script's output keeps backslashes and expands $n, as appendReplacement does")
    func scriptOutputQuoting() {
        let rules = [Self.rule("(a)", "@js:'x$1\\\\'")]
        #expect(Self.applied(rules, to: "a") == "xa\\")
    }

    /// `appendReplacement` throws on `$1` when the pattern has no group, and the text stays.
    @Test("a script output naming a group the pattern lacks leaves the text as it was")
    func missingGroupKeepsText() {
        let text = "總價 $100"
        #expect(Self.applied([Self.rule(".+", "@js:result")], to: text) == text)
        #expect(Self.applied([Self.rule("(價)", "@js:'$1$2'")], to: "總價") == "總價")
        #expect(Self.applied([Self.rule("(價)", "@js:'[$1]'")], to: "總價") == "總[價]")
    }

    /// Java reads a further digit only while it still names a group: with ten groups `$12`
    /// is group 1 then "2", for every match.
    @Test("$12 under ten groups is group 1 and a literal 2, in scripts and templates")
    func multiDigitGroupReference() {
        let tenGroups = "(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)"
        let text = "abcdefghij-abcdefghij"
        #expect(Self.applied([Self.rule(tenGroups, "@js:'$12'")], to: text) == "a2-a2")
        #expect(Self.applied([Self.rule(tenGroups, "$12")], to: text) == "a2-a2")
        #expect(Self.applied([Self.rule(tenGroups, "@js:'$10'")], to: text) == "j-j")
    }

    @Test("a replacement without @js: keeps the template behaviour")
    func templateUnchanged() {
        #expect(Self.applied([Self.rule("第(\\d+)章", "Chapter $1")], to: "第12章") == "Chapter 12")
    }

    /// Legado runs the script only for regex rules; a plain rule is `String.replace`.
    @Test("a plain rule inserts @js: text literally")
    func plainRuleIsLiteral() {
        #expect(Self.applied([Self.rule("a", "@js:1", regex: false)], to: "a") == "@js:1")
    }

    /// A replace rule comes from anywhere and runs on every book: it gets legado-E's
    /// `RegexJsExtensions` and none of the source bridge's network, cookie or file calls.
    @Test("a script sees no network, cookie or file bridge")
    func noSourceBridge() {
        let probe = "@js:[typeof java.ajax, typeof java.getCookie, typeof java.readFile, typeof cookie,"
            + " typeof source, typeof cache, typeof fetch, typeof XMLHttpRequest].join(',')"
        let expected = Array(repeating: "undefined", count: 8).joined(separator: ",")
        #expect(Self.applied([Self.rule("a", probe)], to: "a") == expected)
        let api = "@js:[typeof java.log, typeof java.t2s, typeof java.s2t, typeof java.get, typeof java.put].join(',')"
        #expect(Self.applied([Self.rule("a", api)], to: "a") == "function,function,function,function,function")
        #expect(Self.applied([Self.rule("a", "@js:java.t2s('體')")], to: "a") == "体")
    }

    /// legado-E keeps one `RuleData` for a `replace` call: `put` in one match, `get` in the next.
    @Test("put and get share values across one rule's matches, and a new text starts empty")
    func putGetAcrossMatches() {
        let counter = "@js:var n = Number(java.get('n') || 0) + 1; java.put('n', String(n)); n"
        let rules = [Self.rule("x", counter)]
        #expect(ReplaceRuleEngine.apply(rules, to: "x x x") == "1 2 3")
        #expect(ReplaceRuleEngine.apply(rules, to: "x x") == "1 2")
    }

    @Test("what a script declares stays in its own match")
    func declarationsStayInTheirMatch() {
        let script = "@js:var seen = (typeof seen === 'undefined') ? 'new' : 'old'; seen"
        #expect(Self.applied([Self.rule("a", script)], to: "a a") == "new new")
    }

    /// #320's script reads an undeclared `r`. Another rule, on another book, that left an `r`
    /// behind must not hand it that book's text.
    @Test("a name one rule leaves behind is not there for another rule's script")
    func noGlobalsAcrossRules() {
        #expect(ReplaceRuleEngine.apply([Self.rule("[\\s\\S]+", "@js:r=result; result")], to: "甲書正文") == "甲書正文")
        let reader = Self.rule("[\\s\\S]+", "@js:r=r.replace(/a/g,'b')")
        #expect(Self.applied([reader], to: "乙書") == "乙書")
    }

    /// The normalizer turns Rhino's `.length()` into `__yueduJavaLength()`.
    @Test("a Java-style length() call works, directly and through eval")
    func javaLength() {
        #expect(Self.applied([Self.rule("a+", "@js:java.t2s(result).length()")], to: "aaa") == "3")
        #expect(Self.applied([Self.rule("a+", "@js:eval('result.length()')")], to: "aa") == "2")
    }

    @Test("the off-main entry point runs the script too")
    func offMain() async {
        let rules = [Self.rule("a", "@js:result.toUpperCase()")]
        #expect(await ReplaceRuleEngine.applyingOffMain(rules, to: "abc") == "Abc")
    }
}
