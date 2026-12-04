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

    @Test func headingsKeepTextStylesAndLiteralHashes() {
        let expected: [Markdown.Block] = [
            .heading(level: 2, spans: [
                .init(text: "Déjà ", style: .plain), .init(text: "vu", style: .bold),
                .init(text: " 👩🏽‍💻", style: .plain)
            ]),
            .prose([.init(text: "##tag and #", style: .plain)]),
            .codeBlock(text: "# Keep #123", language: nil)
        ]
        #expect(Markdown.parse("  ## Déjà **vu** 👩🏽‍💻 ###\n\n##tag and #\n\n```\n# Keep #123\n```") == expected)
        #expect(Markdown.serialize(expected) == "## Déjà **vu** 👩🏽‍💻\n\n##tag and #\n\n```\n# Keep #123\n```")
        #expect(Markdown.serialize([.heading(level: 1, spans: [.init(text: "Part #", style: .plain)])]) == "# Part \\#")
        #expect(Markdown.serialize([.prose([.init(text: "#", style: .plain)])]) == "\\#")
        #expect(Markdown.parse("`# Heading`") == [.prose([.init(text: "# Heading", style: .inlineCode)])])

        let padded: [Markdown.Block] = [.heading(level: 2, spans: [
            .init(text: " \t\u{00A0}Déjà ", style: .plain), .init(text: "vu", style: .bold),
            .init(text: " ", style: .plain), .init(text: " docs ", style: .plain, link: "https://example.test"),
            .init(text: " \t", style: .plain)
        ])]
        #expect(Markdown.serialize(padded) == "## \u{00A0}Déjà **vu** [ docs ](https://example.test)")
    }

    @Test func bareIssueReferencesKeepTheirProviderSpellingInRichText() {
        let reference: [Markdown.Span] = [.init(text: "#123", style: .plain)]
        let followUp: [Markdown.Span] = [.init(text: "Follow up #123", style: .plain)]
        let expected: [Markdown.Block] = [
            .prose(reference),
            .heading(level: 1, spans: followUp),
            .list(orderedStart: nil, items: [followUp]),
            .quote([.prose(followUp)])
        ]
        let source = "#123\n\n# Follow up #123\n\n- Follow up #123\n\n> Follow up #123"
        #expect(Markdown.parse(source) == expected)
        #expect(Markdown.serialize(expected)?.utf8.elementsEqual(source.utf8) == true)
    }

    @Test func flatListsKeepOrderAndInlineStyles() {
        let first: [Markdown.Span] = [.init(text: "One", style: .bold)]
        let second: [Markdown.Span] = [.init(text: "λ", style: .inlineCode)]
        let ordered: [Markdown.Block] = [.list(orderedStart: 8, items: [first, second])]
        #expect(Markdown.parse("8) **One**\n13) `λ`") == ordered)
        #expect(Markdown.serialize(ordered) == "8. **One**\n9. `λ`")
        let unordered: [Markdown.Block] = [.list(orderedStart: nil, items: [first, second])]
        #expect(Markdown.parse("+ **One**\n+ `λ`") == unordered)
        #expect(Markdown.parse("* **One**\n* `λ`") == unordered)
        #expect(Markdown.serialize(unordered) == "- **One**\n- `λ`")
    }

    @Test func adjacentBulletAndNumberedListsRemainSeparate() {
        let expected: [Markdown.Block] = [
            .list(orderedStart: nil, items: [[.init(text: "First", style: .plain)]]),
            .list(orderedStart: 1, items: [[.init(text: "Second", style: .plain)]])
        ]
        #expect(Markdown.parse("- First\n\n1. Second") == expected)
        #expect(Markdown.parse("- First\n1. Second") == expected)
        #expect(Markdown.serialize(expected) == "- First\n\n1. Second")
    }

    @Test func explicitQuoteLinesKeepParagraphsAndFormatting() {
        let expected: [Markdown.Block] = [.quote([
            .prose([.init(text: "First line\nsecond line", style: .plain)]),
            .prose([.init(text: "Second paragraph", style: .italic)]),
            .heading(level: 3, spans: [.init(text: "Details", style: .plain)]),
            .list(orderedStart: nil, items: [[.init(text: "One", style: .plain)]])
        ])]
        let source = "> First line\n> second line\n>\n> *Second paragraph*\n>\n> ### Details\n>\n> - One"
        #expect(Markdown.parse(source) == expected)
        #expect(Markdown.serialize(expected) == source)
    }

    @Test func unfinishedEditorBlocksHaveRoundTrippableSource() {
        let examples: [(Markdown.Block, String)] = [
            (.heading(level: 1, spans: []), "# "),
            (.quote([]), ">"),
            (.list(orderedStart: nil, items: [[]]), "-"),
            (.list(orderedStart: 1, items: [[]]), "1.")
        ]
        for (block, source) in examples {
            #expect(Markdown.parse(source) == [block])
            #expect(Markdown.serialize([block]) == source)
        }
    }

    @Test func inlineLinksKeepLabelStylesAndUnicodeBytes() {
        let target = "https://example.test/guide?q=coffee&lang=fr#part"
        let expected: [Markdown.Block] = [.prose([
            .init(text: "See ", style: .plain),
            .init(text: "cafe\u{0301} ", style: .plain, link: target),
            .init(text: "notes", style: .bold, link: target),
            .init(text: " and ", style: .plain, link: target),
            .init(text: "x]y", style: .inlineCode, link: target),
            .init(text: ".", style: .plain)
        ])]
        let source = "See [cafe\u{0301} **notes** and `x]y`](\(target))."
        #expect(Markdown.parse(source) == expected)
        #expect(Markdown.serialize(expected)?.utf8.elementsEqual(source.utf8) == true)
        let parentheses = "https://example.test/(section)"
        let link: [Markdown.Block] = [.prose([.init(text: "Read", style: .plain, link: parentheses)])]
        #expect(Markdown.parse("[Read](\(parentheses))") == link)
        #expect(Markdown.serialize(link) == "[Read](<\(parentheses)>)")
        #expect(Markdown.linkDestination("HTTPS://example.test/caf%C3%A9")?.host() == "example.test")
    }

    @Test func distinctUnicodeLinkDestinationsKeepTheirOwnBytes() {
        let composed = "https://example.test/café"
        let decomposed = "https://example.test/cafe\u{0301}"
        let expected: [Markdown.Block] = [.prose([
            .init(text: "Read", style: .plain, link: composed),
            .init(text: "More", style: .plain, link: decomposed)
        ])]
        let source = "[Read](\(composed))[More](\(decomposed))"
        #expect(Markdown.parse(source) == expected)
        #expect(Markdown.serialize(expected)?.utf8.elementsEqual(source.utf8) == true)
        #expect(Markdown.linkDestination(composed)?.absoluteString == "https://example.test/caf%C3%A9")
        #expect(Markdown.linkDestination(decomposed)?.absoluteString == "https://example.test/cafe%CC%81")
    }

    @Test(arguments: [
        "", "/relative", "//example.test", "https:example.test", "https:///no-host", "https://",
        "javascript:alert(1)", "data:text/html;base64,broken", "file:///tmp/test", "mailto:test@example.test",
        "https://example.test/bad%escape", "https://user:password@example.test", "https://example.test/a b",
        "https://example.test/&#x2F;", "https://example.test/\\path", "https://%2Fexample.test",
        "https://%00example.test", "https://example.test/{malformed}"
    ])
    func unsupportedLinkDestinationsStayInSource(_ destination: String) {
        #expect(Markdown.linkDestination(destination) == nil)
        #expect(Markdown.parse("[Read](\(destination))") == nil)
        #expect(Markdown.serialize([.prose([.init(text: "Read", style: .plain, link: destination)])]) == nil)
    }

    @Test(arguments: [
        "Heading\n=====", "Title\n--", "- [ ] task", "    indented code", "before\n***\nafter",
        "| A | B |\n| --- | --- |", "![image](url)", "<b>html</b>",
        ##"\#123"##, ##"## See \#123"##, "See repo#123", "#", "##",
        "- One\n  - Nested", "- One\n  continuation", "- One\n\n- Two", "Text\n2. Not an interruption",
        "> Quote\nlazy continuation", "> [!NOTE]\n> Special quote",
        #"![image](https://example.test/image)"#, #"[link](https://example.test "title")"#,
        "[part][ref]", "[a [nested](https://example.test)](https://example.test/outer)",
        "🇦[🇧🇨](https://example.test)", "[one](https://example.test)[two](https://example.test)",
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

    @Test func publishedDiscussionsRenderWrappedItemsAndKeepUnsupportedBlocksLiteral() {
        let literalBlocks = [
            "<!-- provider metadata\n\n### Still metadata\n-->",
            "[custom destination](file:///tmp/test)",
            "![image](https://example.test/image)",
            "```suggestion\n### Suggested source\n\nreplacement()\n```"
        ]
        let source = (["### Details", "- **Fix** the check.\n  Rerun `test()`.\n- Review abc1234."]
            + literalBlocks + ["Read the [guide](https://example.test/docs)."])
            .joined(separator: "\n\n").replacingOccurrences(of: "\n", with: "\r\n")
        let expected: [Markdown.Block] = [
            .heading(level: 3, spans: [.init(text: "Details", style: .plain)]),
            .list(orderedStart: nil, items: [
                [.init(text: "Fix", style: .bold), .init(text: " the check.\nRerun ", style: .plain),
                 .init(text: "test()", style: .inlineCode), .init(text: ".", style: .plain)],
                [.init(text: "Review abc1234.", style: .plain)]
            ])
        ] + literalBlocks.map { .prose([.init(text: $0, style: .plain)]) } + [
            .prose([.init(text: "Read the ", style: .plain),
                    .init(text: "guide", style: .plain, link: "https://example.test/docs"),
                    .init(text: ".", style: .plain)])
        ]
        #expect(Markdown.discussionBlocks(source) == expected)
        #expect(Markdown.parse(source) == nil)
    }

    @Test(arguments: [
        "<pre>\n\n[example](https://example.test)\n\n</pre>",
        "<PRE class=\"sample\">\n\n### Still HTML\n\n</pRE>",
        "<div>\n### [example](https://example.test)\n</div>",
        "<details open>\n### [example](https://example.test)\n</details>",
        "<kbd>\n### [example](https://example.test)\n</kbd>",
        "<kbd title=\"A > B\" data-key=enter>\n### [example](https://example.test)\n</kbd>",
        "</kbd>\n### [example](https://example.test)",
        "Text <!-- metadata\n\n[example](https://example.test)\n\n-->",
        "- <pre>\n\n  [example](https://example.test)\n\n  </pre>",
        "- ```suggestion\n  ### Example\n  ```",
        "-   First\n- ```suggestion\n  ### Example\n  ```",
        "- Explanation\n  ```suggestion\n\n  [example](https://example.test)\n  ```"
    ])
    func publishedDiscussionOpaqueBlocksKeepTheirSourceAndEndBeforeTheNextHeading(_ block: String) {
        let expected: [Markdown.Block] = [
            .prose([.init(text: block, style: .plain)]),
            .heading(level: 3, spans: [.init(text: "Next", style: .plain)])
        ]
        let source = block + "\n\n### Next"
        #expect(Markdown.discussionBlocks(source) == expected)
        #expect(Markdown.parse(source) == nil)
    }

    @Test(arguments: ["<https://example.test>", "<reader@example.test>", "<kbd>Enter</kbd> to continue."])
    func publishedDiscussionInlineMarkupDoesNotStartAnHTMLBlock(_ markup: String) {
        #expect(Markdown.discussionBlocks(markup + "\n### Next") == [
            .prose([.init(text: markup, style: .plain)]),
            .heading(level: 3, spans: [.init(text: "Next", style: .plain)])
        ])
    }

    @Test func publishedDiscussionStandaloneTagDoesNotInterruptAParagraph() {
        let paragraph = "Read the shortcut\n<kbd>"
        #expect(Markdown.discussionBlocks(paragraph + "\n### Next") == [
            .prose([.init(text: paragraph, style: .plain)]),
            .heading(level: 3, spans: [.init(text: "Next", style: .plain)])
        ])
    }

    @Test func publishedDiscussionCodeDoesNotStartAnHTMLBlock() {
        let source = "Use `<!--` and `<pre>` literally.\n\n```html\n<!--\n<pre>\n```\n\n### Next"
        let expected: [Markdown.Block] = [
            .prose([.init(text: "Use ", style: .plain), .init(text: "<!--", style: .inlineCode),
                    .init(text: " and ", style: .plain), .init(text: "<pre>", style: .inlineCode),
                    .init(text: " literally.", style: .plain)]),
            .codeBlock(text: "<!--\n<pre>", language: "html"),
            .heading(level: 3, spans: [.init(text: "Next", style: .plain)])
        ]
        #expect(Markdown.discussionBlocks(source) == expected)
    }

    @Test func publishedDiscussionThematicBreakPreservesFormattedParagraphsOnBothSides() {
        let source = "**Before**\n***\n**After**"
        #expect(Markdown.discussionBlocks(source) == [
            .prose([.init(text: "Before", style: .bold)]),
            .prose([.init(text: "***", style: .plain)]),
            .prose([.init(text: "After", style: .bold)])
        ])
        #expect(Markdown.parse(source) == nil)
    }
}
