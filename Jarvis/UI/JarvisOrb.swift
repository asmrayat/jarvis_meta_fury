// Jarvis - JarvisOrb.swift
// Jarvis's face: a glowing ring that breathes. It animates only with scale and opacity
// (Core Animation, nearly free), and sits still when idle.

import SwiftUI

struct JarvisOrb: View {
    var phase: Assistant.Phase
    var speaking: Bool

    var body: some View {
        OrbRings(style: style)
            .id(style)          // a fresh view per style restarts the pulse cleanly
    }

    private var style: OrbStyle {
        switch phase {
        case .starting, .ready: return .idle
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return .speaking
        case .live: return speaking ? .speaking : .live
        }
    }
}

enum OrbStyle: Hashable {
    case idle, listening, thinking, speaking, live

    var color: Color {
        switch self {
        case .idle: return Theme.accentDeep
        case .listening, .thinking: return Theme.accent
        case .speaking: return Color.white
        case .live: return Theme.live
        }
    }

    var icon: String {
        switch self {
        case .idle: return "mic.fill"
        case .listening: return "waveform"
        case .thinking: return "ellipsis"
        case .speaking: return "speaker.wave.2.fill"
        case .live: return "waveform"
        }
    }

    var pulse: CGFloat {
        switch self {
        case .idle: return 1.0
        case .thinking: return 1.03
        case .listening, .live: return 1.06
        case .speaking: return 1.09
        }
    }

    var period: Double {
        switch self {
        case .speaking: return 0.5
        case .thinking: return 0.8
        default: return 1.3
        }
    }
}

private struct OrbRings: View {
    let style: OrbStyle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    var body: some View {
        ZStack {
            // Outer halo
            Circle()
                .fill(RadialGradient(colors: [style.color.opacity(0.35), .clear], center: .center, startRadius: 40, endRadius: 140))
                .scaleEffect(breathe ? style.pulse + 0.08 : 1.0)
                .opacity(style == .idle ? 0.5 : 1.0)

            // Ring
            Circle()
                .strokeBorder(
                    AngularGradient(colors: [style.color, style.color.opacity(0.25), style.color], center: .center),
                    lineWidth: 6
                )
                .frame(width: 170, height: 170)
                .scaleEffect(breathe ? style.pulse : 1.0)

            // Core
            Circle()
                .fill(RadialGradient(colors: [style.color.opacity(0.55), Theme.background], center: .center, startRadius: 2, endRadius: 80))
                .frame(width: 150, height: 150)

            Image(systemName: style.icon)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
        }
        .frame(width: 240, height: 240)
        .onAppear {
            guard style != .idle, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: style.period).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
    }
}

/// A thin ring around Jarvis that grows with your voice: proof the microphone is hearing you.
struct MicLevelRing: View {
    @ObservedObject var meter: MicMeter
    var active: Bool

    var body: some View {
        let level = active ? CGFloat(meter.level) : 0
        Circle()
            .stroke(Theme.accent.opacity(active ? 0.25 + 0.5 * Double(level) : 0), lineWidth: 3)
            .frame(width: 188, height: 188)
            .scaleEffect(1 + level * 0.2)
            .animation(.easeOut(duration: 0.1), value: meter.level)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A horizontal microphone level bar (for the settings screen's microphone test).
struct MicLevelBar: View {
    @ObservedObject var meter: MicMeter

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: max(6, proxy.size.width * CGFloat(meter.level)))
                    .animation(.easeOut(duration: 0.1), value: meter.level)
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}
