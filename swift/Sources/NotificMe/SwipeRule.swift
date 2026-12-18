import Foundation

/// What the swipe on an inbox row does (docs/27, D9): the action follows the
/// kind of notification, not the side. Pure, so the rule is tested apart from
/// the UI and is the same on the phone and on the watch.
public enum SwipeRule {
    /// The kind of a row, as far as the swipe goes.
    public enum Kind: Sendable {
        /// A plain notification: nothing asked of the person but to read it.
        case plain
        /// A decision or a question (a question set): only opened, never answered by a swipe.
        case decision
        /// Waiting for the person's "got it" (a critical alert or a message from a person).
        case ack
    }

    /// What the swipe does.
    public enum Intent: Sendable {
        /// Read for real: the whole text was on the card, so `opened` is the truth.
        case read
        /// Already read: back to unread (only on this device's list).
        case unread
        /// Opens it: its text did not fit, there is more behind it, or it is a decision.
        case open
        /// Gives the "got it" (after the undo window).
        case ack
    }

    /// The kind of [n]. [waitsForAck]: still waiting for the person's "got it"
    /// (see [InboxNotification.asksForAck] and the app's own pending state).
    public static func kindOf(_ n: InboxNotification, waitsForAck: Bool) -> Kind {
        if n.questionSetId != nil { return .decision }
        return waitsForAck ? .ack : .plain
    }

    /// Whether [n] has something the row does not show: a card with blocks
    /// other than the text the row already shows (a table, an image,
    /// buttons…), rich HTML, or a card text the row does not show.
    public static func hasMore(_ n: InboxNotification) -> Bool {
        guard let content = n.content else { return false }
        if content.rich != nil { return true }
        guard let card = content.card else { return false }
        let shown = [norm(n.headline), norm(n.subtitle), norm(n.title ?? ""), norm(n.summary ?? "")]
        // A text block that already shows inside the title or the summary is not more content.
        return card.blocks.contains { block in
            guard case .text(let t) = block else { return true }
            let text = norm(t.text)
            return !shown.contains { !$0.isEmpty && (text.isEmpty || $0.contains(text)) }
        }
    }

    /// The action of a swipe on a row of [kind]. [overflows]: the row's text
    /// was cut (measured on screen, not counted). [hasMore]: there is content
    /// behind it ([hasMore(_:)]). [read]: already read here; pass false where
    /// the swipe never marks unread (the watch). [verify]: the "got it" asks
    /// for a check (a level), so it opens the usual flow.
    public static func intent(_ kind: Kind, overflows: Bool, hasMore: Bool, read: Bool = false, verify: Bool = false) -> Intent {
        switch kind {
        case .decision: return .open
        case .ack: return verify ? .open : .ack
        case .plain:
            if overflows || hasMore { return .open }
            return read ? .unread : .read
        }
    }

    private static func norm(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
