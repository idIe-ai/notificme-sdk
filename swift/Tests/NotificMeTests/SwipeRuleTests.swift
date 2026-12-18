import XCTest
@testable import NotificMe

/// O arrasto por tipo (docs/27, D9): a regra que escolhe a ação do arrasto.
final class SwipeRuleTests: XCTestCase {
    private func n(
        title: String = "Pedido 123 enviado",
        summary: String? = "Chega amanhã",
        type: String = "pedido",
        severity: Severity = .info,
        qs: String? = nil,
        content: NotificationContent? = nil
    ) -> InboxNotification {
        InboxNotification(
            id: "n1", workspaceId: "w1", source: "loja", type: type, severity: severity, title: title, summary: summary,
            questionSetId: qs, content: content
        )
    }

    private func card(_ blocks: Block...) -> NotificationContent { NotificationContent(card: Card(blocks: blocks)) }

    func testSimplesQueCabeMarcaComoLida() {
        XCTAssertEqual(SwipeRule.intent(.plain, overflows: false, hasMore: false), .read)
    }

    func testSimplesJaLidaVoltaANaoLida() {
        XCTAssertEqual(SwipeRule.intent(.plain, overflows: false, hasMore: false, read: true), .unread)
    }

    func testSimplesCortadaAbre() {
        XCTAssertEqual(SwipeRule.intent(.plain, overflows: true, hasMore: false), .open)
        XCTAssertEqual(SwipeRule.intent(.plain, overflows: true, hasMore: false, read: true), .open)
    }

    func testSimplesComConteudoPorTrasAbre() {
        XCTAssertEqual(SwipeRule.intent(.plain, overflows: false, hasMore: true), .open)
    }

    func testDecisaoSempreAbreNuncaResponde() {
        for overflows in [false, true] {
            for more in [false, true] {
                for read in [false, true] {
                    XCTAssertEqual(SwipeRule.intent(.decision, overflows: overflows, hasMore: more, read: read), .open)
                }
            }
        }
    }

    func testCienteDaACienciaMesmoComTextoCortado() {
        XCTAssertEqual(SwipeRule.intent(.ack, overflows: false, hasMore: false), .ack)
        XCTAssertEqual(SwipeRule.intent(.ack, overflows: true, hasMore: true), .ack)
    }

    func testCienteComVerificacaoAbreOFluxoNormal() {
        XCTAssertEqual(SwipeRule.intent(.ack, overflows: false, hasMore: false, verify: true), .open)
    }

    func testTipoDaNotificacao() {
        XCTAssertEqual(SwipeRule.kindOf(n(), waitsForAck: false), .plain)
        XCTAssertEqual(SwipeRule.kindOf(n(qs: "qs1"), waitsForAck: false), .decision)
        // Uma decisão crítica continua decisão: abre para decidir.
        XCTAssertEqual(SwipeRule.kindOf(n(severity: .critical, qs: "qs1"), waitsForAck: true), .decision)
        XCTAssertEqual(SwipeRule.kindOf(n(severity: .critical), waitsForAck: true), .ack)
        // Ciente já dado: volta a ser simples.
        XCTAssertEqual(SwipeRule.kindOf(n(severity: .critical), waitsForAck: false), .plain)
    }

    func testConteudoPorTras() {
        XCTAssertFalse(SwipeRule.hasMore(n()))
        // Um card só com o texto que a linha já mostra não é conteúdo a mais.
        XCTAssertFalse(SwipeRule.hasMore(n(content: card(.text(.init(text: "Chega  amanhã"))))))
        // A mensagem inteira no card, maior que o resumo.
        XCTAssertTrue(SwipeRule.hasMore(n(type: "message", content: card(.text(.init(text: "Chega amanhã, e depois mais coisas"))))))
        // Blocos além do texto, ações e HTML.
        XCTAssertTrue(SwipeRule.hasMore(n(content: card(.image(.init(src: "https://x/y.png"))))))
        XCTAssertTrue(SwipeRule.hasMore(n(content: card(.buttons(.init(buttons: [CardButton(label: "OK", action: "ok")]))))))
        XCTAssertTrue(SwipeRule.hasMore(n(content: NotificationContent(rich: RichContent(htmlRef: "content:c1")))))
        // Resumo "Título: texto" e o mesmo texto no card (como manda o home lab): nada a mais.
        XCTAssertFalse(SwipeRule.hasMore(n(
            title: "Boleto 50153 vencido", summary: "Boleto 50153 vencido: R$ 361,00 venceu há 1 dias.",
            content: card(.text(.init(text: "R$ 361,00 venceu há 1 dias.")))
        )))
        // Texto do card que não está no resumo continua sendo conteúdo a mais.
        XCTAssertTrue(SwipeRule.hasMore(n(content: card(.text(.init(text: "Outra coisa"))))))
        // Só um resumo curto, sem card: nada por trás.
        XCTAssertFalse(SwipeRule.hasMore(n(content: NotificationContent(summary: "Chega amanhã"))))
    }
}
