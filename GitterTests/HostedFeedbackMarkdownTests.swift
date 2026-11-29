import Testing

@testable import Gitter

struct HostedFeedbackMarkdownTests {
    private typealias Markdown = HostedFeedbackMarkdown

    @Test func parsesProseAndParagraphsWithoutFlatteningSoftBreaks() {
        let source = "\nPlease check café 👩🏽‍💻.\nThe e\u{0301} case too.\n\n\nAlso check the value.\n"
        let expected: [Markdown.Block] = [
            .prose([.init(text: "Please check café 👩🏽‍💻.\nThe e\u{0301} case too.", style: .plain)]),
            .prose([.init(text: "Also check the value.", style: .plain)])
        ]
        #expect(Markdown.parse(source) == expected)
        let serialized = Markdown.serialize(expected)
        #expect(serialized?.utf8.elementsEqual(
            "Please check café 👩🏽‍💻.\nThe e\u{0301} case too.\n\nAlso check the value.".utf8) == true)
    }

    @Test func recognizesEquivalentEmphasisDelimiters() {
        let expected: [Markdown.Block] = [.prose([
            .init(text: "Read ", style: .plain),
            .init(text: "this", style: .bold),
            .init(text: ", ", style: .plain),
            .init(text: "that", style: .italic),
            .init(text: ", and ", style: .plain),
            .init(text: "both", style: .boldItalic),
            .init(text: ".", style: .plain)
        ])]
        #expect(Markdown.parse("Read __this__, _that_, and ***both***.") == expected)
        #expect(Markdown.serialize(expected) == "Read **this**, *that*, and ***both***.")
        #expect(Markdown.parse("**Et voilà\n東京**") == [.prose([.init(text: "Et voilà\n東京", style: .bold)])])
    }

    @Test func preservesLiteralPunctuationAndOrdinaryTypingWhitespace() {
        let expected: [Markdown.Block] = [.prose([
            .init(text: "file_name has [brackets] and *stars*. ", style: .plain)
        ])]
        #expect(Markdown.parse(#"file_name has \[brackets\] and \*stars\*. "#) == expected)
        let serialized = Markdown.serialize(expected)
        #expect(serialized.flatMap(Markdown.parse) == expected)
        #expect(Markdown.serialize([.prose([.init(text: " title ", style: .bold)])]) == " **title** ")
    }

    @Test func adjacentEmphasisUsesDelimitersThatCanOpenAndClose() {
        let bold = Markdown.Span(text: "one", style: .bold)
        let italic = Markdown.Span(text: "two", style: .italic)
        let interspersed = Markdown.Span(text: " and ", style: .plain)
        let prefix = Markdown.Span(text: "before", style: .plain)
        let suffix = Markdown.Span(text: "after", style: .plain)
        let examples: [([Markdown.Span], String)] = [
            ([bold, italic], "**one**_two_"),
            ([prefix, bold, italic], "before**one**_two_"),
            ([bold, italic, suffix], "__one__*two*after"),
            ([bold, interspersed, italic], "**one** and *two*")
        ]
        for (spans, source) in examples {
            #expect(Markdown.serialize([.prose(spans)]) == source)
            #expect(Markdown.parse(source) == [.prose(spans)])
        }
        #expect(Markdown.serialize([.prose([prefix, bold, italic, suffix])]) == nil)
    }

    @Test func serializedLiteralLineStartsStayLiteral() {
        for source in ["\\# Heading", #"1\. item"#, #"\- item"#, "Text\n\\===", "Title\n\\--"] {
            let parsed = Markdown.parse(source)
            #expect(parsed != nil)
            #expect(parsed.flatMap(Markdown.serialize) == source)
        }
        let nbsp: [Markdown.Block] = [.prose([.init(text: "\u{00A0}", style: .plain)])]
        #expect(Markdown.parse("\u{00A0}") == nbsp)
        #expect(Markdown.serialize(nbsp) == "\u{00A0}")
    }

    @Test func emphasisSpanBoundariesMustMatchTheJoinedGraphemeBoundaries() {
        let misaligned: [Markdown.Block] = [.prose([
            .init(text: "🇦", style: .plain), .init(text: "🇧🇨", style: .bold)
        ])]
        #expect(Markdown.parse("🇦**🇧🇨**") == nil)
        #expect(Markdown.serialize(misaligned) == nil)

        let aligned: [Markdown.Block] = [.prose([
            .init(text: "🇦🇧", style: .plain), .init(text: "🇨🇩", style: .bold)
        ])]
        #expect(Markdown.parse("🇦🇧**🇨🇩**") == aligned)
        #expect(Markdown.serialize(aligned) == "🇦🇧**🇨🇩**")
    }

    @Test func inlineCodeUsesCommonMarkPaddingAndKeepsInteriorBackticks() {
        let examples = ["names[index]", "a`b", "`leading", "trailing`", " leading", "trailing ", " spaced ", "  ", "👩🏽‍💻`e\u{0301}"]
        for text in examples {
            let expected: [Markdown.Block] = [.prose([
                .init(text: "Use ", style: .plain),
                .init(text: text, style: .inlineCode),
                .init(text: ".", style: .plain)
            ])]
            let serialized = Markdown.serialize(expected)
            #expect(serialized.flatMap(Markdown.parse) == expected, Comment(rawValue: text))
        }
        #expect(Markdown.parse("Keep `` `λ` ``.") == [.prose([
            .init(text: "Keep ", style: .plain), .init(text: "`λ`", style: .inlineCode),
            .init(text: ".", style: .plain)
        ])])
        #expect(Markdown.parse("`   `") == [.prose([.init(text: "   ", style: .inlineCode)])])
        #expect(Markdown.serialize([.prose([.init(text: "   ", style: .inlineCode)])]) == "`   `")
        #expect(Markdown.serialize([.prose([.init(text: "a``b", style: .inlineCode)])]) == "```a``b```")
    }

    @Test func preservesIndentedCodeBlankLinesUnicodeAndLanguage() {
        let source = "Check:\n\n~~~Swift\n\n\tlet value = \"λ\"\n\n    /approve\n\n~~~~\n\nDone."
        let expected: [Markdown.Block] = [
            .prose([.init(text: "Check:", style: .plain)]),
            .codeBlock(text: "\n\tlet value = \"λ\"\n\n    /approve\n", language: "Swift"),
            .prose([.init(text: "Done.", style: .plain)])
        ]
        #expect(Markdown.parse(source) == expected)
        #expect(Markdown.serialize(expected) == "Check:\n\n```Swift\n\n\tlet value = \"λ\"\n\n    /approve\n\n```\n\nDone.")
        #expect(Markdown.parse("```c#\nstring value;\n ```` ") == [.codeBlock(text: "string value;", language: "c#")])
    }

    @Test func aPastedFenceCannotCloseItsCodeBlock() {
        let code = "    ````\n\n`````\nstill code"
        let blocks: [Markdown.Block] = [.codeBlock(text: code, language: nil)]
        #expect(Markdown.serialize(blocks) == "``````\n    ````\n\n`````\nstill code\n``````")
        #expect(Markdown.serialize(blocks).flatMap(Markdown.parse) == blocks)
    }

    @Test func emptyDraftsAndEmptyFencesHaveDistinctRepresentations() {
        #expect(Markdown.parse("") == [])
        #expect(Markdown.parse(" \t\n\n") == [])
        #expect(Markdown.serialize([]) == "")
        #expect(Markdown.serialize([.prose([])]) == "")
        #expect(Markdown.parse("```\n```") == [.codeBlock(text: "", language: nil)])
        #expect(Markdown.serialize([.codeBlock(text: "", language: nil)]) == "```\n```")
        #expect(Markdown.parse("```\n\n```") == nil)
    }

    @Test(arguments: [
        "# Heading", "Heading\n=====", "Title\n--", "> A quote", "1. item", "- [ ] task", "    indented code", "before\n***\nafter",
        "| A | B |\n| --- | --- |", "[link](https://example.test)", "![image](url)", "<b>html</b>",
        "before  \nafter", "before\\\nafter", "a &amp; b", "Some ~text~", "Some ~~text~~",
        "See https://example.test", "See www.example.test", "See ftp://example.test", "team@example.test",
        "Hello :wave:", "GitHub PR GH-17", "GitLab issue GL-17", "{+ new **text** +}", "{- removed -}",
        "Hello @reviewer", "See team/project#42", "Follow !17", "Edit $1", "Mark ~bug", "Milestone %\"v1.0\"",
        "See &42", "See ^test-plan", "At abc1234 now", "Inline math $a+b$", "$`x=y`$", "/approve", "Text\n /assign @bob",
        "```suggestion\nreplace()\n```", "```mermaid\ngraph LR\n```", "```geojson\n{}\n```",
        "```math\nx^2\n```", "```glql\nquery\n```", "```swift linenums\ncode()\n```",
        "   ```swift\n   code()\n   ```", "```\nunclosed", "A color `#F00`", "A color `\\#F00`",
        "`rgb(255, 0, 0)`", "`hsl(0, 100%, 50%)`",
        "** bold **", "*nested _italic_*", "`first\nsecond`", "``mismatched`", "some_word_", "a_b_c_d_", "Text\r\nmore",
        "a*\u{0301}*", "    \u{0301}indented code", "```\u{00A0}swift\nx\n```"
    ])
    func unsupportedSourceStaysInMarkdown(_ source: String) {
        #expect(Markdown.parse(source) == nil)
    }

    @Test func literalPathsAndCodeStayAvailable() {
        #expect(Markdown.parse("Open src/main.swift and see `rgb(value)` or `{+ literal +}`.") == [.prose([
            .init(text: "Open src/main.swift and see ", style: .plain),
            .init(text: "rgb(value)", style: .inlineCode),
            .init(text: " or ", style: .plain),
            .init(text: "{+ literal +}", style: .inlineCode),
            .init(text: ".", style: .plain)
        ])])
    }

    @Test func serializationRefusesEditsThatWouldCreateDifferentMarkdown() {
        #expect(Markdown.serialize([.prose([.init(text: "first\nsecond", style: .inlineCode)])]) == nil)
        #expect(Markdown.serialize([.codeBlock(text: "run()", language: "swift extra")]) == nil)
        #expect(Markdown.serialize([.codeBlock(text: "run()", language: "suggestion")]) == nil)
        #expect(Markdown.serialize([.prose([.init(text: "\\#F00", style: .inlineCode)])]) == nil)
        #expect(Markdown.serialize([.prose([.init(text: "/approve", style: .plain)])]) == nil)
        #expect(Markdown.serialize([.prose([.init(text: "See @reviewer", style: .plain)])]) == nil)
        #expect(Markdown.serialize([.prose([.init(text: "First\n\nSecond", style: .bold)])]) == nil)
    }
}
