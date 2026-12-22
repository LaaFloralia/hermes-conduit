import SwiftUI

/// The springs Liquid Glass controls share, and what each becomes under Reduce Motion. The kit's
/// tab bar and the apps read their press, bar and week motion from here; change a value here,
/// never at a call site.
///
/// Simulated values (2026-12-22, Colab CPU `springs.json`, SHA-256
/// `9af31c2a709fa25bc4ce29fd80388595ae3102498605c2b4cc06d67e9da38106`): a synthetic, normalised
/// underdamped step from rest, sampled at 60, 90 and 120 Hz. The owner adopted them on 2026-12-22
/// from simulator recordings; nothing here is frame-measured on a device. The criterion is settling: the first
/// frame after which the step stays within ±2 % of its target. Damping 0.85 keeps the overshoot
/// near 0.63 %, so a control lands without a visible bounce; the responses step from a press
/// (0.22 s, settled by 150 ms) to a bar (0.34 s, 233 ms) to the week (0.44 s, 300 ms).
/// `response` is the undamped period, not a duration: these springs first cross 90 % at about
/// 112, 172 and 223 ms. The slower set 0.29 / 0.46 / 0.59 s, whose first 90 % crossing matches
/// these settling times, was a comparison under the other criterion and is not used. The kit
/// tests recompute the figures from SwiftUI's own `Spring`.
///
/// Reduce Motion never moves or scales anything. A change that only swaps or recolours content in
/// place may cross-fade for 150 ms; anything that would travel, grow or shrink happens at once.
public enum LAAInteractionMotion {
    public enum Role: String, CaseIterable, Sendable {
        /// A press and its release, and a control's own glyph change (Send ↔ Stop).
        case button
        /// Bars: a selection lens landing, a bar opening into its card or arriving, a floating bar
        /// coming and going, the composer's rows and trays.
        case bar
        /// The calendar's week: a day's highlight travelling, a week paging in, a swipe settling.
        case week
    }

    public struct Spring: Equatable, Sendable {
        /// Seconds; SwiftUI's `response` (the undamped period).
        public let response: Double
        /// Fraction of critical damping.
        public let dampingFraction: Double

        public init(response: Double, dampingFraction: Double) {
            self.response = response
            self.dampingFraction = dampingFraction
        }
    }

    /// What a change becomes when Reduce Motion is on.
    public enum Reduced: Sendable {
        /// The new state appears at once.
        case instant
        /// A 150 ms ease-in-out fade. Only for changes that stay in place: no offset, frame,
        /// scale or matched-geometry travel may ride on it.
        case crossFade
    }

    public static let button = Spring(response: 0.22, dampingFraction: 0.85)
    public static let bar = Spring(response: 0.34, dampingFraction: 0.85)
    public static let week = Spring(response: 0.44, dampingFraction: 0.85)

    /// The Reduce Motion cross-fade, in seconds.
    public static let reducedCrossFadeDuration: Double = 0.15

    public static func spring(_ role: Role) -> Spring {
        switch role {
        case .button: button
        case .bar: bar
        case .week: week
        }
    }

    /// The animation for `role`: its spring, or under Reduce Motion `nil` (`.instant`) or the
    /// 150 ms cross-fade (`.crossFade`).
    public static func animation(_ role: Role, reduceMotion: Bool, reduced: Reduced = .instant) -> Animation? {
        guard !reduceMotion else {
            switch reduced {
            case .instant: return nil
            case .crossFade: return .easeInOut(duration: reducedCrossFadeDuration)
            }
        }
        let spring = spring(role)
        return .spring(response: spring.response, dampingFraction: spring.dampingFraction)
    }

    /// An insertion or removal: `motion` normally, a fade alone under Reduce Motion.
    public static func transition(_ motion: AnyTransition, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : motion
    }
}
