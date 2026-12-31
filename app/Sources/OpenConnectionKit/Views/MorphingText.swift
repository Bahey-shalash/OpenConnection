import SwiftUI

/// A word that changes into another by its letters: the ones both words share slide to their new places, the others leave and arrive between
/// them. For words that name a state and change after a click ("Allow" to "Allowed"). One line only; numbers have `.numericText()`. A button
/// or capsule around it grows along when it has `.motion(.word, value:)` with the same value.
struct MorphingText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let text: String
    @State private var morph: TextMorph?
    /// How often the word changed. The letters move from one number to the next.
    @State private var turn = 0

    init(_ text: String) { self.text = text }

    var body: some View {
        // The text itself is always there: it gives the size, and it is what a screen reader reads.
        Text(verbatim: text).lineLimit(1).opacity(morph == nil ? 1 : 0)
            .overlay(alignment: .leading) {
                // Always there, so that a change of `turn` is seen moving: a view that has just arrived starts at its end.
                MorphingLetters(morph: morph, turn: Double(turn), start: Double(turn - 1)).allowsHitTesting(false).accessibilityHidden(true)
            }
            .motion(.word, value: text)
            .onChange(of: text) { old, new in change(old, new) }
    }

    private func change(_ old: String, _ new: String) {
        guard !reduceMotion else { return }
        let mine = turn + 1
        Motion.still { morph = TextMorph(from: old, to: new) }
        Motion.run(.word) {
            turn = mine
        } then: {
            if mine == turn { morph = nil }
        }
    }
}

/// The same for a sentence that may be too long for one line in some language: then it wraps, and simply changes.
struct StateWord: View {
    private let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            MorphingText(text)
            Text(verbatim: text).contentTransition(.opacity).fixedSize(horizontal: false, vertical: true)
        }
        .motion(.word, value: text)
    }
}

/// Draws the letters between two words. The kept ones slide; the space between two of them opens or closes, and the letters that arrive or
/// leave there grow and shrink with it. The progress from `start` to the next turn may swing a little past 1 with the spring, and the kept
/// letters swing with it.
struct MorphingLetters: View, @preconcurrency Animatable {
    let morph: TextMorph?
    var turn: Double
    let start: Double
    var animatableData: Double {
        get { turn }
        set { turn = newValue }
    }
    /// A word that changes again while it still moves starts where its last change began.
    private var progress: Double { max(0, turn - start) }
    /// Room for letters that are longer than the new word, and for the drop of those that leave.
    nonisolated private static let margin: CGFloat = 260

    var body: some View { if let morph { letters(morph, at: progress) } }

    private func letters(_ morph: TextMorph, at progress: Double) -> some View {
        Canvas { context, size in
            let old = Self.edges(morph.old, in: context)
            let new = Self.edges(morph.new, in: context)
            let shown = min(max(progress, 0), 1)
            func now(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
            func draw(_ letter: Character, x: CGFloat, y: CGFloat = 0, scale: CGFloat = 1, opacity: Double) {
                guard opacity > 0, scale > 0.05, !letter.isWhitespace else { return }
                var layer = context
                layer.opacity = opacity
                layer.translateBy(x: Self.margin + x, y: size.height / 2 + y)
                layer.scaleBy(x: scale, y: scale)
                layer.draw(Text(String(letter)), at: .zero, anchor: .leading)
            }
            /// Where a letter of the space between two kept ones stands now, and how large it is. `mine` are the edges of its own word.
            func inGap(_ i: Int, _ mine: [CGFloat], position: KeyPath<TextMorph.Kept, Int>) -> (x: CGFloat, scale: CGFloat) {
                let before = morph.kept.last { $0[keyPath: position] < i }
                let after = morph.kept.first { $0[keyPath: position] > i }
                let start = before.map { mine[$0[keyPath: position] + 1] } ?? 0
                let startNow = before.map { now(old[$0.from + 1], new[$0.to + 1]) } ?? 0
                guard let after else { return (startNow + mine[i] - start, 1) }
                let width = mine[after[keyPath: position]] - start
                let widthNow = now(old[after.from], new[after.to]) - startNow
                let scale = width > 0 ? min(max(widthNow / width, 0), 1) : 0
                return (startNow + (mine[i] - start) * scale, scale)
            }
            for i in morph.leaving {
                let place = inGap(i, old, position: \.from)
                draw(morph.old[i], x: place.x, y: 7 * shown, scale: place.scale, opacity: 1 - shown * 2)
            }
            for k in morph.kept { draw(morph.new[k.to], x: now(old[k.from], new[k.to]), opacity: 1) }
            for i in morph.arriving {
                let place = inGap(i, new, position: \.to)
                draw(morph.new[i], x: place.x, y: -5 * (1 - progress), scale: place.scale, opacity: shown * 1.6 - 0.6)
            }
        }
        .padding(.horizontal, -Self.margin).padding(.vertical, -8)
    }

    /// Where each letter of a word starts, and where the last one ends, measured in the font around it.
    nonisolated private static func edges(_ word: [Character], in context: GraphicsContext) -> [CGFloat] {
        let room = CGSize(width: 10_000, height: 1_000)
        func width(_ s: some StringProtocol) -> CGFloat { context.resolve(Text(String(s))).measure(in: room).width }
        return [0] + word.indices.map { i in width(String(word[...i])) }
    }
}
