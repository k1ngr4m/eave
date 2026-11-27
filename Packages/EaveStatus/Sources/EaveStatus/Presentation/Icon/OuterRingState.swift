enum RingGapStyle: Equatable, Hashable, Sendable {
    case closed
    case indicator
    case value
}

enum RingAccessoryState: Equatable, Hashable, Sendable {
    case symbol(IconSymbolState)
    case text(IconTextState)
}

/// Which side of a left/right ring a segment is drawn on. `nil` on the
/// single ring.
enum RingSegmentPosition: Hashable, Sendable {
    case left
    case right
}

/// How the ring's arcs are laid out.
enum RingLayout: Equatable, Hashable, Sendable {
    /// One arc from progress 0 to 1, with a top gap: the battery ring.
    case standard
    /// Two arcs that each fill their own side from the bottom up to the top
    /// gap: the AirPods ring, one arc per earbud.
    case leftRight
}

struct RingSegmentState: Equatable, Hashable, Sendable {
    let progress: Double
    let color: IconColorRole
    /// Set only in the `.leftRight` layout.
    let position: RingSegmentPosition?

    init(progress: Double, color: IconColorRole, position: RingSegmentPosition? = nil) {
        self.progress = Self.normalizedProgress(progress)
        self.color = color
        self.position = position
    }

    static func normalizedProgress(_ progress: Double) -> Double {
        guard progress.isFinite else { return 0 }
        return min(1, max(0, progress))
    }
}

struct RingEffectState: Equatable, Hashable, Sendable {
    let pulsesAccessory: Bool
    let tintsAccessory: Bool
}

/// How the ring's progress relates to its top gap (#205).
enum GapProgressMode: Equatable, Hashable, Sendable {
    /// The arc runs clockwise from the gap and the gap absorbs whatever
    /// progress has not been drawn yet: the historical behaviour.
    case absorbed
    /// The gap carries no progress. The visible arc spans the whole 0–100%
    /// scale, split into a left (0–50%) and a right (50–100%) half, so the
    /// percentage is never hidden behind the gap.
    case split
}

struct OuterRingState: Equatable, Hashable, Sendable {
    let segments: [RingSegmentState]
    let gap: RingGapStyle
    let accessory: RingAccessoryState?
    let effect: RingEffectState?
    let strokeScale: Double
    let gapProgressMode: GapProgressMode
    let layout: RingLayout
    /// True when a left/right ring mirrors one reading into both arcs because
    /// only one earbud's level is known.
    let isPartial: Bool

    init(
        segments: [RingSegmentState],
        gap: RingGapStyle,
        accessory: RingAccessoryState? = nil,
        effect: RingEffectState? = nil,
        strokeScale: Double = 1.25,
        gapProgressMode: GapProgressMode = .absorbed,
        layout: RingLayout = .standard,
        isPartial: Bool = false
    ) {
        self.segments = segments
        self.gap = gap
        self.accessory = accessory
        self.effect = effect
        self.strokeScale = Self.normalizedStrokeScale(strokeScale)
        self.gapProgressMode = gapProgressMode
        self.layout = layout
        self.isPartial = isPartial
    }

    static func normalizedStrokeScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1.25 }
        return min(2.5, max(0.5, scale))
    }
}
