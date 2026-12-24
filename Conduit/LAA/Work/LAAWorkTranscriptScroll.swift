#if LAA_BUILD
import CoreGraphics

/// Measured scroll viewport metrics for the Work session transcript.
struct LAAWorkTranscriptGeometry: Equatable {
    let contentHeight: CGFloat
    let containerHeight: CGFloat
    let contentOffsetY: CGFloat
    let bottomInset: CGFloat

    /// How many points of scrollable content currently lie below the visible viewport.
    var distanceFromBottom: CGFloat {
        max(0, (contentHeight + bottomInset) - (contentOffsetY + containerHeight))
    }

    var isScrollable: Bool {
        contentHeight + bottomInset > containerHeight + 1
    }
}

enum LAAWorkScrollTarget: Equatable {
    case top
    case bottom
    case decision
    case message(String)
}

/// Pure scroll-follow state machine for `LAAWorkSessionDetail`.
///
/// Streaming and child-session updates can push the bottom sentinel off-screen
/// before layout catches up, so `followsConversation` is governed by real
/// viewport geometry and explicit user drags rather than sentinel `onDisappear`.
struct LAAWorkTranscriptScrollState: Equatable {
    static let nearBottomTolerance: CGFloat = 24
    static let catchUpTolerance: CGFloat = 2

    private(set) var didInitialScroll = false
    private(set) var userDragged = false
    private(set) var parkedOnDecision = false
    private(set) var parkedOnReviewer = false
    /// The reviewer focus has already parked once; a later jump to the end or
    /// drag must not send the page back to the top on the next geometry pass.
    private var reviewerFocusApplied = false
    private(set) var followsConversation = true
    private(set) var measuredContent: CGFloat = 0
    private(set) var measuredViewport: CGFloat = 0
    private var lastAutoBottomContent: CGFloat?
    private var lastAutoBottomViewport: CGFloat?

    var showsJump: Bool {
        didInitialScroll && !followsConversation
    }

    mutating func resetForSession() {
        didInitialScroll = false
        userDragged = false
        parkedOnDecision = false
        parkedOnReviewer = false
        reviewerFocusApplied = false
        followsConversation = true
        measuredContent = 0
        measuredViewport = 0
        lastAutoBottomContent = nil
        lastAutoBottomViewport = nil
    }

    mutating func userStartedDrag() {
        userDragged = true
        parkedOnDecision = false
        parkedOnReviewer = false
        lastAutoBottomContent = nil
        lastAutoBottomViewport = nil
    }

    mutating func returnToEnd() {
        userDragged = false
        parkedOnDecision = false
        parkedOnReviewer = false
        followsConversation = true
        didInitialScroll = true
        lastAutoBottomContent = nil
        lastAutoBottomViewport = nil
    }

    mutating func parkOnReviewer() {
        parkedOnReviewer = true
        reviewerFocusApplied = true
        userDragged = false
        followsConversation = false
        lastAutoBottomContent = nil
        lastAutoBottomViewport = nil
    }

    mutating func parkOnDecision(explicit: Bool) -> Bool {
        if !explicit && (!didInitialScroll || userDragged) {
            return false
        }
        parkedOnDecision = true
        followsConversation = false
        lastAutoBottomContent = nil
        lastAutoBottomViewport = nil
        return true
    }

    mutating func clearDecisionParkIfNeeded(needsDecision: Bool) {
        if !needsDecision {
            parkedOnDecision = false
        }
    }

    mutating func newArrival(needsDecision: Bool) -> Bool {
        guard didInitialScroll, !userDragged, !parkedOnReviewer, followsConversation, !needsDecision else {
            return false
        }
        lastAutoBottomContent = nil
        lastAutoBottomViewport = nil
        return true
    }

    /// Evaluates updated scroll geometry on iOS 18+ and returns a programmatic
    /// scroll target when the transcript should move to keep up with new output.
    mutating func applyGeometry(
        _ geometry: LAAWorkTranscriptGeometry,
        openingReady: Bool,
        needsDecision: Bool,
        focusReviewer: Bool = false,
        isUserScrolling: Bool,
        isScrollIdle: Bool
    ) -> LAAWorkScrollTarget? {
        measuredContent = geometry.contentHeight
        measuredViewport = geometry.containerHeight

        guard openingReady, geometry.containerHeight > 0, geometry.contentHeight > 0 else {
            return nil
        }

        if !geometry.isScrollable {
            let needsInitial = !didInitialScroll
            didInitialScroll = true
            followsConversation = true
            userDragged = false
            lastAutoBottomContent = nil
            lastAutoBottomViewport = nil
            if (parkedOnDecision && needsDecision) || (parkedOnReviewer && focusReviewer) {
                return nil
            }
            if focusReviewer && !reviewerFocusApplied {
                parkedOnReviewer = true
                reviewerFocusApplied = true
            }
            return needsInitial ? .top : nil
        }

        if userDragged {
            if isScrollIdle && geometry.distanceFromBottom <= Self.nearBottomTolerance {
                userDragged = false
                followsConversation = true
            } else if geometry.distanceFromBottom > Self.nearBottomTolerance {
                followsConversation = false
            }
            return nil
        }

        if parkedOnReviewer && focusReviewer {
            followsConversation = geometry.distanceFromBottom <= Self.nearBottomTolerance
            return nil
        }

        if parkedOnDecision && needsDecision {
            followsConversation = geometry.distanceFromBottom <= Self.nearBottomTolerance
            return nil
        }

        didInitialScroll = true
        if focusReviewer && !reviewerFocusApplied {
            parkedOnReviewer = true
            reviewerFocusApplied = true
            followsConversation = false
            lastAutoBottomContent = nil
            lastAutoBottomViewport = nil
            return .top
        }
        if needsDecision {
            parkedOnDecision = true
            followsConversation = false
            lastAutoBottomContent = nil
            lastAutoBottomViewport = nil
            return .decision
        }

        followsConversation = true
        if geometry.distanceFromBottom <= Self.catchUpTolerance {
            lastAutoBottomContent = nil
            lastAutoBottomViewport = nil
            return nil
        }
        guard !isUserScrolling else { return nil }

        let roundedContent = geometry.contentHeight.rounded()
        let roundedViewport = geometry.containerHeight.rounded()
        if lastAutoBottomContent == roundedContent && lastAutoBottomViewport == roundedViewport {
            return nil
        }
        lastAutoBottomContent = roundedContent
        lastAutoBottomViewport = roundedViewport
        return .bottom
    }

    /// Fallback placement for iOS 17 where offset geometry is unavailable.
    mutating func applyLegacyGeometry(
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        openingReady: Bool,
        needsDecision: Bool,
        focusReviewer: Bool = false
    ) -> LAAWorkScrollTarget? {
        measuredContent = contentHeight
        measuredViewport = viewportHeight
        guard openingReady, viewportHeight > 0, contentHeight > 0 else { return nil }
        guard !userDragged else { return nil }
        guard !(parkedOnReviewer && focusReviewer) else { return nil }
        guard !(parkedOnDecision && needsDecision) else { return nil }
        if contentHeight > viewportHeight + 1 {
            didInitialScroll = true
            if focusReviewer && !reviewerFocusApplied {
                parkedOnReviewer = true
                reviewerFocusApplied = true
                followsConversation = false
                return .top
            }
            if needsDecision {
                parkedOnDecision = true
                followsConversation = false
                return .decision
            }
            followsConversation = true
            return .bottom
        }
        let needsInitial = !didInitialScroll
        didInitialScroll = true
        if focusReviewer && !reviewerFocusApplied {
            parkedOnReviewer = true
            reviewerFocusApplied = true
        }
        // A short reviewer page has nothing to scroll; the parked flag alone
        // keeps new arrivals from sending it to the bottom.
        followsConversation = true
        return needsInitial ? .top : nil
    }

    /// Fallback for iOS 17 sentinel visibility changes.
    /// Growing streaming content pushing the sentinel offscreen must not cancel following.
    mutating func legacySentinelChanged(visible: Bool) {
        if visible {
            followsConversation = true
            userDragged = false
        } else if userDragged {
            followsConversation = false
        }
    }
}
#endif
