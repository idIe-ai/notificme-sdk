import XCTest
@testable import NotificMe

/// Mirrors `apps/web/src/pages/insights/richText.test.tsx` and the Kotlin
/// client: every parser must agree.
final class InlineMarkdownTests: XCTestCase {
    private func text(_ s: String) -> InlineSpan { .text(s) }
    private func item(_ number: String?, _ spans: InlineSpan...) -> MdBlock.Item { MdBlock.Item(number: number, spans: spans) }

    private func isLink(_ s: InlineSpan) -> Bool {
        if case .link = s { return true }
        return false
    }

    private func isText(_ s: InlineSpan) -> Bool {
        if case .text = s { return true }
        return false
    }

    func testBoldItalicAndCode() {
        XCTAssertEqual(
            InlineMarkdown.parse("a **b** *c* _d_ `e`"),
            [.text("a "), .text("b", bold: true), .text(" "), .text("c", italic: true), .text(" "), .text("d", italic: true), .text(" "), .code("e")]
        )
    }

    func testLabeledLinkShowsHostWhenLabelHidesIt() {
        XCTAssertEqual(
            InlineMarkdown.parse("[Estudo](https://claude.ai/artifact/X)"),
            [.link(text: "Estudo", url: "https://claude.ai/artifact/X", host: "claude.ai", showHost: true)]
        )
        let same = InlineMarkdown.parse("[claude.ai](https://claude.ai/)")
        XCTAssertEqual(same.count, 1)
        guard case .link(_, _, _, let showHost, _, _)? = same.first else { return XCTFail("expected a link") }
        XCTAssertFalse(showHost)
    }

    func testBareUrlWithoutTrailingPunctuation() {
        let links = InlineMarkdown.parse("Veja https://claude.ai/artifact/XyaB. E (https://exemplo.com/a_(b)).").filter(isLink)
        XCTAssertEqual(links.map(\.text), ["https://claude.ai/artifact/XyaB", "https://exemplo.com/a_(b)"])
        XCTAssertEqual(InlineMarkdown.plain("Veja https://claude.ai/artifact/XyaB."), "Veja https://claude.ai/artifact/XyaB.")
    }

    func testOnlyHttpAndHttps() {
        XCTAssertEqual(InlineMarkdown.parse("[clique](javascript:alert(1))"), [.text("clique")])
        XCTAssertTrue(InlineMarkdown.parse("ftp://x.com e data:text/html,oi").allSatisfy(isText))
        XCTAssertNil(InlineMarkdown.safeUrl("javascript:alert(1)"))
        XCTAssertEqual(InlineMarkdown.safeUrl("https://x.com/a"), "https://x.com/a")
    }

    func testStrayMarksStayText() {
        XCTAssertEqual(InlineMarkdown.plain("2 * 3 * 4 e snake_case_nome e **sem fim"), "2 * 3 * 4 e snake_case_nome e **sem fim")
        XCTAssertEqual(InlineMarkdown.plain("\\*literal\\* e \\[x\\](y)"), "*literal* e [x](y)")
        XCTAssertTrue(InlineMarkdown.parse("\\*literal\\*").allSatisfy(isText))
    }

    func testSummaryOnlyLinksBareUrls() {
        let spans = InlineMarkdown.parse("**não** _é_ `md`: https://b.com", markdown: false)
        XCTAssertEqual(Array(spans.prefix(1)), [.text("**não** _é_ `md`: ")])
        XCTAssertEqual(spans.count, 2)
        XCTAssertTrue(isLink(spans[1]))
    }

    func testPlainTextForPushAndPreviews() {
        XCTAssertEqual(
            InlineMarkdown.plain("Leia o **estudo** em [docs/18](https://x.com/18) e `make run`."),
            "Leia o estudo em docs/18 e make run."
        )
        XCTAssertEqual(InlineMarkdown.plain("linha 1\nlinha 2"), "linha 1\nlinha 2")
    }

    // MARK: - Blocks: lists and quotes
    // The same cases run in TypeScript (packages/ui), Go (server/internal/protocol) and Kotlin.

    func testBulletListOfThreeWithBoldAndLink() {
        let src = "- **um** item\n- veja [docs](https://x.com/d)\n- três"
        XCTAssertEqual(
            InlineMarkdown.blocks(src),
            [
                .list(ordered: false, items: [
                    item(nil, .text("um", bold: true), text(" item")),
                    item(nil, text("veja "), .link(text: "docs", url: "https://x.com/d", host: "x.com", showHost: true)),
                    item(nil, text("três")),
                ]),
            ]
        )
        XCTAssertEqual(InlineMarkdown.plain(src), "• um item\n• veja docs\n• três")
    }

    func testNumberedListKeepsNumbersAsWritten() {
        let src = "3. três\n10) dez"
        XCTAssertEqual(InlineMarkdown.blocks(src), [.list(ordered: true, items: [item("3", text("três")), item("10", text("dez"))])])
        XCTAssertEqual(InlineMarkdown.plain(src), "3. três\n10. dez")
    }

    func testQuoteOfTwoLines() {
        let src = "> primeira *linha*\n>segunda"
        XCTAssertEqual(InlineMarkdown.blocks(src), [.quote([[text("primeira "), .text("linha", italic: true)], [text("segunda")]])])
        XCTAssertEqual(InlineMarkdown.plain(src), "primeira linha\nsegunda")
    }

    func testBulletRightAfterNumberedStartsAnotherList() {
        let src = "1. a\n- b"
        XCTAssertEqual(
            InlineMarkdown.blocks(src),
            [.list(ordered: true, items: [item("1", text("a"))]), .list(ordered: false, items: [item(nil, text("b"))])]
        )
        XCTAssertEqual(InlineMarkdown.plain(src), "1. a\n• b")
    }

    func testEmptyLineBetweenBulletGroupsMakesTwoLists() {
        let src = "- a\n\n- b"
        XCTAssertEqual(
            InlineMarkdown.blocks(src),
            [.list(ordered: false, items: [item(nil, text("a"))]), .text([]), .list(ordered: false, items: [item(nil, text("b"))])]
        )
        XCTAssertEqual(InlineMarkdown.plain(src), "• a\n\n• b")
    }

    func testLeadingSpacesMakeText() {
        XCTAssertEqual(InlineMarkdown.blocks("  - x"), [.text([text("  - x")])])
        XCTAssertEqual(InlineMarkdown.plain("  - x"), "  - x")
        XCTAssertEqual(InlineMarkdown.blocks(" > x\n 1. y"), [.text([text(" > x\n 1. y")])])
    }

    func testEscapedMarkersAreText() {
        XCTAssertEqual(InlineMarkdown.blocks("\\- x"), [.text([text("- x")])])
        XCTAssertEqual(InlineMarkdown.plain("\\- x"), "- x")
        XCTAssertEqual(InlineMarkdown.blocks("\\> x"), [.text([text("> x")])])
        XCTAssertEqual(InlineMarkdown.plain("\\> x"), "> x")
        XCTAssertEqual(InlineMarkdown.blocks("\\1. x"), [.text([text("1. x")])])
        XCTAssertEqual(InlineMarkdown.plain("\\1. x"), "1. x")
    }

    func testMarkerWithoutSpaceIsText() {
        XCTAssertEqual(InlineMarkdown.blocks("-x"), [.text([text("-x")])])
        XCTAssertEqual(InlineMarkdown.plain("-x"), "-x")
        XCTAssertEqual(InlineMarkdown.blocks("1.x\n1234. x\n-"), [.text([text("1.x\n1234. x\n-")])])
        XCTAssertEqual(InlineMarkdown.plain("1.x\n1234. x\n-"), "1.x\n1234. x\n-")
    }

    func testParagraphsAroundListsKeepTheirLines() {
        let src = "Antes:\nlinha 2\n- a\n- b\n\nDepois"
        XCTAssertEqual(
            InlineMarkdown.blocks(src),
            [
                .text([text("Antes:\nlinha 2")]),
                .list(ordered: false, items: [item(nil, text("a")), item(nil, text("b"))]),
                .text([text("\nDepois")]),
            ]
        )
        XCTAssertEqual(InlineMarkdown.plain(src), "Antes:\nlinha 2\n• a\n• b\n\nDepois")
        // Without blocks the text is a single paragraph, as before.
        XCTAssertEqual(InlineMarkdown.blocks("a **b**\nc"), [.text(InlineMarkdown.parse("a **b**\nc"))])
    }

    func testSummaryHasNoBlocks() {
        XCTAssertEqual(InlineMarkdown.blocks("- a\n> b", markdown: false), [.text([text("- a\n> b")])])
    }
}
