// Jarvis - Theme.swift
// Colours and small shared pieces of the Jarvis look: near-black, one calm cyan accent.

import SwiftUI

enum Theme {
    static let background = Color(red: 0.03, green: 0.04, blue: 0.06)
    static let card = Color(red: 0.09, green: 0.11, blue: 0.14)
    static let cardStroke = Color.white.opacity(0.06)
    static let accent = Color(red: 0.30, green: 0.78, blue: 1.00)       // Jarvis cyan
    static let accentDeep = Color(red: 0.06, green: 0.32, blue: 0.55)
    static let live = Color(red: 0.42, green: 0.90, blue: 0.75)         // teal while live
    static let text = Color.white
    static let secondary = Color.white.opacity(0.55)
    static let danger = Color(red: 1.0, green: 0.42, blue: 0.40)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.30)
}

/// A rounded card background used across the app.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}
