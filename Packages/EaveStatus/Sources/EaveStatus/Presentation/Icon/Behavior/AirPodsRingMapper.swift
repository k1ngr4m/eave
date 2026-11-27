import Foundation

// Adapted from upstream Status Trio (Apache-2.0) for the Eave port (2026-11-26).

/// How the AirPods ring draws: one arc, or one per earbud.
enum AirPodsRingBehavior: String, Codable, CaseIterable, Sendable {
    case single
    case dual
}

/// Pure mapping from the selected AirPods' battery reading to the ring.
///
/// Returns `nil` when there is nothing to draw, so the caller can fall back to
/// the Mac battery ring or the hardware ring.
enum AirPodsRingMapper {
    static func resolve(
        snapshot: AirPodsBatteryIconSnapshot?,
        behavior: AirPodsRingBehavior,
        now: Date = .now,
        isHeld: Bool = false,
        showsTopSymbol: Bool = false,
        topSymbolScale: Double = 1.8,
        leftColor: IconColorRole = .bluetooth,
        rightColor: IconColorRole = .primary,
        singleColor: IconColorRole = .primary
    ) -> OuterRingState? {
        guard let snapshot, isHeld || isFresh(snapshot, at: now),
              hasRenderableBattery(snapshot) else { return nil }

        // Both ears known: one arc each, in their own colours.
        if behavior == .dual, let left = valid(snapshot.left), let right = valid(snapshot.right) {
            return OuterRingState(
                segments: [
                    RingSegmentState(progress: Double(left) / 100, color: leftColor, position: .left),
                    RingSegmentState(progress: Double(right) / 100, color: rightColor, position: .right)
                ],
                gap: .closed,
                accessory: topAccessory(showsTopSymbol, scale: topSymbolScale),
                layout: .leftRight
            )
        }

        // One ear known: both arcs show it, so the ring keeps its two-arc shape.
        let validLeft = valid(snapshot.left)
        let validRight = valid(snapshot.right)
        if behavior == .dual,
           let onlyKnownEar = validLeft ?? validRight,
           (validLeft == nil) != (validRight == nil) {
            let progress = Double(onlyKnownEar) / 100
            return OuterRingState(
                segments: [
                    RingSegmentState(progress: progress, color: leftColor, position: .left),
                    RingSegmentState(progress: progress, color: rightColor, position: .right)
                ],
                gap: .closed,
                accessory: topAccessory(showsTopSymbol, scale: topSymbolScale),
                layout: .leftRight,
                isPartial: true
            )
        }

        // Only an overall level: one arc. It takes the main value first, then
        // the mean of both ears, then whichever ear is known.
        let value: Double?
        if let main = valid(snapshot.main) {
            value = Double(main)
        } else if let left = validLeft, let right = validRight {
            value = Double(left + right) / 2
        } else if let left = validLeft {
            value = Double(left)
        } else if let right = validRight {
            value = Double(right)
        } else {
            value = nil
        }
        guard let value else { return nil }
        return OuterRingState(
            segments: [RingSegmentState(progress: value / 100, color: singleColor)],
            gap: .closed
        )
    }

    static func isFresh(_ snapshot: AirPodsBatteryIconSnapshot, at now: Date) -> Bool {
        let age = now.timeIntervalSince(snapshot.observedAt)
        return age >= 0 && age <= AirPodsBatteryIconSnapshot.freshnessInterval
    }

    static func hasRenderableBattery(_ snapshot: AirPodsBatteryIconSnapshot) -> Bool {
        valid(snapshot.main) != nil || valid(snapshot.left) != nil || valid(snapshot.right) != nil
    }

    private static func valid(_ value: Int?) -> Int? {
        guard let value, (0...100).contains(value) else { return nil }
        return value
    }

    private static func topAccessory(_ isEnabled: Bool, scale: Double) -> RingAccessoryState? {
        guard isEnabled else { return nil }
        return .symbol(IconSymbolState(
            source: .symbol(name: "airpods", variableValue: nil, fallback: "headphones"),
            color: .primary,
            scale: scale
        ))
    }
}
