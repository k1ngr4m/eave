import AppKit
import Combine
import CoreGraphics
import XCTest
@testable import EaveStatus

/// Coverage for the AirPods battery ring ported onto Eave's own icon layer.
/// The mapper, geometry and colour cases follow upstream's AirPods ring tests;
/// the scene, demand and wiring cases are Eave's own.
@MainActor
final class AirPodsRingPortTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let red = IconColorRole.custom(IconRGBA(red: 1, green: 0, blue: 0, alpha: 1))
    private let green = IconColorRole.custom(IconRGBA(red: 0, green: 1, blue: 0, alpha: 1))

    // MARK: - Helpers

    private func snapshot(
        main: Int?, left: Int?, right: Int?,
        caseLevel: Int? = nil, observedAt: Date? = nil
    ) -> AirPodsBatteryIconSnapshot {
        AirPodsBatteryIconSnapshot(
            deviceAddress: "AABBCCDDEEFF", model: .airPodsPro, main: main, left: left, right: right,
            caseLevel: caseLevel, observedAt: observedAt ?? now
        )
    }

    private func state(
        main: Int?, left: Int?, right: Int?, behavior: AirPodsRingBehavior = .single
    ) throws -> OuterRingState {
        try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: main, left: left, right: right), behavior: behavior, now: now
        ))
    }

    private var environment: StatusIconRenderEnvironment {
        StatusIconRenderEnvironment(size: 120, scale: 4, foreground: CGColor(gray: 1, alpha: 1),
                                    criticalColor: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    }

    private func pixels(_ ring: OuterRingState) throws -> PixelBuffer {
        let image = try XCTUnwrap(StatusIconRenderer.render(
            scene: IconSceneState(outerRing: ring), environment: environment
        ))
        return try PixelBuffer(image: image)
    }

    private func airPods(
        _ id: String = "AA:BB:CC:DD:EE:FF", name: String = "Ada’s AirPods Pro", connected: Bool = true,
        model: AirPodsModel? = .airPodsPro
    ) -> BluetoothDevice {
        BluetoothDevice(id: id, name: name, kind: .audio, isConnected: connected, airPodsModel: model)
    }

    private var level: BluetoothBatteryLevel {
        BluetoothBatteryLevel(deviceAddress: "AABBCCDDEEFF", main: nil, left: 40, right: 60, caseLevel: 90)
    }

    private func scene(
        _ configuration: IconPresentationConfiguration,
        airPods: AirPodsBatteryIconSnapshot? = nil,
        hardware: HardwareMetricsSnapshot = .empty
    ) -> IconSceneState {
        IconPresentationMapper.scene(
            inputs: IconPresentationInputs(snapshot: .placeholder, audioIcon: nil,
                                           hardwareMetrics: hardware, now: now, airPodsBattery: airPods),
            configuration: configuration
        )
    }

    private func airPodsConfiguration() -> IconPresentationConfiguration {
        var configuration = IconPresentationConfiguration.standard
        configuration.outerRingContent = .airPodsBattery
        return configuration
    }

    // MARK: - Mapper

    func testSingleUsesMainThenBothEarMeanThenAvailableSingleEarAndAcceptsZero() throws {
        XCTAssertEqual(try state(main: 42, left: 80, right: 60).segments.map(\.progress), [0.42])
        XCTAssertEqual(try state(main: nil, left: 80, right: 60).segments.map(\.progress), [0.7])
        XCTAssertEqual(try state(main: nil, left: 80, right: 61).segments.map(\.progress), [0.705])
        XCTAssertEqual(try state(main: nil, left: 0, right: nil).segments.map(\.progress), [0])
        XCTAssertEqual(try state(main: 0, left: 80, right: 60).segments.map(\.progress), [0])
    }

    func testCaseOnlyIsUnavailableAndDualSingleEarMirrorsIntoFixedArcs() throws {
        XCTAssertNil(AirPodsRingMapper.resolve(snapshot: snapshot(main: nil, left: nil, right: nil, caseLevel: 88),
                                               behavior: .single, now: now))
        XCTAssertNil(AirPodsRingMapper.resolve(snapshot: snapshot(main: nil, left: nil, right: nil, caseLevel: 88),
                                               behavior: .dual, now: now))

        let leftOnly = try state(main: nil, left: 35, right: nil, behavior: .dual)
        XCTAssertEqual(leftOnly.layout, .leftRight)
        XCTAssertEqual(leftOnly.segments.map(\.position), [.left, .right])
        XCTAssertEqual(leftOnly.segments.map(\.progress), [0.35, 0.35])
        XCTAssertEqual(leftOnly.segments.map(\.color), [.bluetooth, .primary])
        XCTAssertEqual(leftOnly.gap, .closed)
        XCTAssertTrue(leftOnly.isPartial)
        XCTAssertNil(leftOnly.effect)

        let rightOnly = try state(main: nil, left: nil, right: 42, behavior: .dual)
        XCTAssertEqual(rightOnly.segments.map(\.progress), [0.42, 0.42])
        XCTAssertTrue(rightOnly.isPartial)

        // The known ear takes precedence over a conflicting overall value.
        XCTAssertEqual(try state(main: 80, left: 35, right: nil, behavior: .dual).segments.map(\.progress),
                       [0.35, 0.35])
        XCTAssertEqual(try state(main: 80, left: nil, right: 42, behavior: .dual).segments.map(\.progress),
                       [0.42, 0.42])

        let mainOnly = try state(main: 31, left: nil, right: nil, behavior: .dual)
        XCTAssertEqual(mainOnly.layout, .standard)
        XCTAssertEqual(mainOnly.segments.map(\.progress), [0.31])
        XCTAssertFalse(mainOnly.isPartial)
        XCTAssertNil(AirPodsRingMapper.resolve(snapshot: snapshot(main: nil, left: -1, right: 101),
                                               behavior: .dual, now: now))
        XCTAssertEqual(try state(main: 47, left: -1, right: 101, behavior: .dual).segments.map(\.progress), [0.47],
                       "Invalid ear levels are unavailable, so the main-only fallback remains")
        for boundary in [0, 100] {
            let mirrored = try state(main: nil, left: boundary, right: nil, behavior: .dual)
            XCTAssertEqual(mirrored.segments.map(\.progress), [Double(boundary) / 100, Double(boundary) / 100])
            XCTAssertTrue(mirrored.isPartial)
        }
        XCTAssertEqual(try state(main: 80, left: 35, right: nil).segments.map(\.progress), [0.8],
                       "Single mode keeps the overall value first")
    }

    func testDualKeepsLeftAndRightInFixedPositionsWithIndependentColors() throws {
        let ring = try state(main: nil, left: 24, right: 76, behavior: .dual)
        XCTAssertEqual(ring.layout, .leftRight)
        XCTAssertEqual(ring.segments.map(\.position), [.left, .right])
        XCTAssertEqual(ring.segments.map(\.progress), [0.24, 0.76])
        XCTAssertNotEqual(ring.segments[0].color, ring.segments[1].color)
        XCTAssertEqual(ring.gap, .closed)
        XCTAssertNil(ring.effect, "AirPods rings stay static and take no Mac charging effect")
    }

    func testArcColoursFollowTheOptions() throws {
        XCTAssertEqual(try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: 80, left: nil, right: nil), behavior: .single, now: now, singleColor: red
        )).segments.map(\.color), [red])
        XCTAssertEqual(try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 40, right: 60), behavior: .dual, now: now,
            leftColor: red, rightColor: green
        )).segments.map(\.color), [red, green])
        // One ear known: both arcs mirror the value and keep their own colours.
        XCTAssertEqual(try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 40, right: nil), behavior: .dual, now: now,
            leftColor: red, rightColor: green
        )).segments.map(\.color), [red, green])
    }

    func testTopAirPodsSymbolAppearsOnlyOnActualDualLayout() throws {
        let bothEars = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: 70, left: 72, right: 68), behavior: .dual, now: now, showsTopSymbol: true
        ))
        XCTAssertEqual(bothEars.layout, .leftRight)
        XCTAssertNotNil(bothEars.accessory)

        let oneEar = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 72, right: nil), behavior: .dual, now: now, showsTopSymbol: true
        ))
        XCTAssertTrue(oneEar.isPartial)
        XCTAssertNotNil(oneEar.accessory)

        let mainOnly = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: 70, left: nil, right: nil), behavior: .dual, now: now, showsTopSymbol: true
        ))
        XCTAssertEqual(mainOnly.layout, .standard)
        XCTAssertNil(mainOnly.accessory)

        let single = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: 70, left: 72, right: 68), behavior: .single, now: now, showsTopSymbol: true
        ))
        XCTAssertNil(single.accessory)

        let switchedOff = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 72, right: 68), behavior: .dual, now: now, showsTopSymbol: false
        ))
        XCTAssertNil(switchedOff.accessory)
        if case let .symbol(symbol)? = bothEars.accessory, case let .symbol(name, _, fallback) = symbol.source {
            XCTAssertEqual(name, "airpods")
            XCTAssertEqual(fallback, "headphones")
        } else {
            XCTFail("Expected the AirPods glyph in the top gap")
        }
    }

    func testAReadingPastItsWindowIsDroppedUnlessTheRingIsHeld() {
        let stale = snapshot(main: 50, left: 50, right: 50,
                             observedAt: now.addingTimeInterval(-AirPodsBatteryIconSnapshot.freshnessInterval - 1))
        XCTAssertNil(AirPodsRingMapper.resolve(snapshot: stale, behavior: .dual, now: now))
        XCTAssertNotNil(AirPodsRingMapper.resolve(snapshot: stale, behavior: .dual, now: now, isHeld: true))
        // A reading dated in the future is not fresh either.
        XCTAssertNil(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: 50, left: nil, right: nil, observedAt: now.addingTimeInterval(5)),
            behavior: .single, now: now
        ))
        XCTAssertNil(AirPodsRingMapper.resolve(snapshot: nil, behavior: .single, now: now, isHeld: true))
    }

    // MARK: - Geometry

    func testLeftRightGeometryLeavesAVisibleGapAndFitsRingBounds() {
        let left = StatusIconGeometry.airPodsArc(position: .left, progress: 1, gapWidth: 10)
        let right = StatusIconGeometry.airPodsArc(position: .right, progress: 1, gapWidth: 10)
        XCTAssertFalse(left.isEmpty)
        XCTAssertFalse(right.isEmpty)
        XCTAssertGreaterThan(left.boundingBox.width, 0)
        XCTAssertGreaterThan(right.boundingBox.width, 0)
        XCTAssertLessThanOrEqual(left.boundingBox.maxX, StatusIconGeometry.canvas.maxX)
        XCTAssertLessThanOrEqual(right.boundingBox.maxX, StatusIconGeometry.canvas.maxX)
        XCTAssertNotEqual(left.boundingBox, right.boundingBox)
        XCTAssertTrue(StatusIconGeometry.airPodsArc(position: .left, progress: 0).isEmpty)
    }

    func testAirPodsTopGapMatchesBatteryValueArcLengthWhenAccessoryIsShown() {
        let legacy = StatusIconGeometry.airPodsArc(position: .left, progress: 1)
        let withAccessory = StatusIconGeometry.airPodsArc(
            position: .left, progress: 1, topGapWidth: StatusIconGeometry.batteryValueTopGapWidth
        )
        let rightWithAccessory = StatusIconGeometry.airPodsArc(
            position: .right, progress: 1, topGapWidth: StatusIconGeometry.batteryValueTopGapWidth
        )
        XCTAssertEqual(inferredAirPodsGapAngle(left: withAccessory, right: rightWithAccessory),
                       StatusIconGeometry.batteryValueTopGapWidth / 51.5, accuracy: 0.0001)
        XCTAssertEqual(inferredAirPodsGapAngle(left: legacy) * 2,
                       StatusIconGeometry.airPodsGapWidth / 51.5, accuracy: 0.0001)
        XCTAssertGreaterThan(inferredAirPodsGapAngle(left: withAccessory), inferredAirPodsGapAngle(left: legacy))
        // Changing the top gap moves the top end only: the lower anchor stays.
        XCTAssertEqual(firstPoint(in: withAccessory).x, firstPoint(in: legacy).x, accuracy: 1e-6)
        XCTAssertEqual(firstPoint(in: withAccessory).y, firstPoint(in: legacy).y, accuracy: 1e-6)
        XCTAssertTrue(StatusIconGeometry.airPodsArc(position: .left, progress: 0, topGapWidth: 64).isEmpty)
        XCTAssertFalse(StatusIconGeometry.airPodsArc(position: .left, progress: 1, topGapWidth: 64).isEmpty)
    }

    func testGeometryClampsUnsafeGapWidthAndRejectsNonfiniteProgress() {
        for position in [RingSegmentPosition.left, .right] {
            let tinyGap = StatusIconGeometry.airPodsArc(position: position, progress: 1, gapWidth: -100)
            let hugeGap = StatusIconGeometry.airPodsArc(position: position, progress: 1, gapWidth: 1_000)
            let nonfiniteGap = StatusIconGeometry.airPodsArc(position: position, progress: 1, gapWidth: .infinity)
            XCTAssertFalse(tinyGap.isEmpty)
            XCTAssertFalse(hugeGap.isEmpty)
            XCTAssertFalse(nonfiniteGap.isEmpty)
            XCTAssertLessThanOrEqual(tinyGap.boundingBox.maxX, StatusIconGeometry.canvas.maxX)
            XCTAssertLessThanOrEqual(hugeGap.boundingBox.maxY, StatusIconGeometry.canvas.maxY)
            XCTAssertTrue(StatusIconGeometry.airPodsArc(position: position, progress: .infinity).isEmpty)
        }
    }

    // MARK: - Rendering

    func testBothArcsRenderInTheirOwnColours() throws {
        let blue = IconColorRole.custom(IconRGBA(red: 0, green: 0, blue: 1, alpha: 1))
        let ring = OuterRingState(
            segments: [RingSegmentState(progress: 1, color: red, position: .left),
                       RingSegmentState(progress: 1, color: blue, position: .right)],
            gap: .closed, layout: .leftRight
        )
        let buffer = try pixels(ring)

        XCTAssertTrue(buffer.containsColor(red: 1, green: 0, blue: 0, tolerance: 0.24, minimumAlpha: 0.9))
        XCTAssertTrue(buffer.containsColor(red: 0, green: 0, blue: 1, tolerance: 0.24, minimumAlpha: 0.9))
    }

    func testSingleEarMirroredRingRendersTheSameForEitherEar() throws {
        let leftOnly = try state(main: nil, left: 35, right: nil, behavior: .dual)
        let rightOnly = try state(main: nil, left: nil, right: 35, behavior: .dual)
        XCTAssertEqual(try pixels(leftOnly).bytes, try pixels(rightOnly).bytes)
    }

    func testTopSymbolIsDrawnInTheGapAndKeepsItsClearance() throws {
        let withSymbol = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 70, right: 70), behavior: .dual, now: now,
            showsTopSymbol: true, topSymbolScale: 1.8
        ))
        let without = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 70, right: 70), behavior: .dual, now: now, showsTopSymbol: false
        ))
        let symbolPixels = try pixels(withSymbol)
        let plainPixels = try pixels(without)
        XCTAssertNotEqual(symbolPixels.bytes, plainPixels.bytes)

        // Drawn alone, the glyph sits in the ring's top gap: centred, above the
        // ring's centre, and clear of both arcs, which the widened gap holds
        // 32 units out from the centre.
        let glyph = try XCTUnwrap(StatusIconRenderer.render(
            scene: IconSceneState(outerRing: withSymbol), environment: environment, regions: [.ringAccessory]
        ))
        let glyphPixels = try PixelBuffer(image: glyph)
        let unit = Double(glyphPixels.width) / StatusIconGeometry.canvas.width
        var widest = 0.0
        var lowest = -Double.greatestFiniteMagnitude
        for y in 0..<glyphPixels.height {
            for x in 0..<glyphPixels.width where glyphPixels.rgba(x: x, y: y).alpha > 32 {
                let dx = (Double(x) + 0.5) / unit - StatusIconGeometry.artworkCenterX
                let dy = (Double(y) + 0.5) / unit - StatusIconGeometry.batteryCenterY
                widest = max(widest, abs(dx))
                lowest = max(lowest, dy)
            }
        }
        XCTAssertGreaterThan(widest, 0, "The glyph has ink")
        XCTAssertLessThan(widest, StatusIconGeometry.batteryValueTopGapWidth / 2 - 6)
        XCTAssertLessThan(lowest, 0)
    }

    func testDualLayoutKeepsMaximumStrokeInsideCanvas() throws {
        let ring = OuterRingState(
            segments: [RingSegmentState(progress: 1, color: .primary, position: .left),
                       RingSegmentState(progress: 1, color: .bluetooth, position: .right)],
            gap: .closed, strokeScale: 2.5, layout: .leftRight
        )
        XCTAssertEqual(try pixels(ring).maximumAlphaOnEdges, 0)
        XCTAssertGreaterThan(StatusIconGeometry.airPodsGapWidth, 12)
    }

    func testClassicSingleRingSceneKeepsItsDefaultLayout() {
        let scene = IconPresentationMapper.scene(
            inputs: IconPresentationInputs(snapshot: .placeholder, audioIcon: nil), configuration: .standard
        )
        XCTAssertEqual(scene.outerRing?.layout, .standard)
    }

    /// The Dock reuses its last raster while the key is unchanged, so every
    /// ring field that moves a pixel has to be part of the key.
    func testDockCacheKeyFollowsEveryRingField() throws {
        let ring = try XCTUnwrap(AirPodsRingMapper.resolve(
            snapshot: snapshot(main: nil, left: 40, right: 60), behavior: .dual, now: now,
            showsTopSymbol: true, topSymbolScale: 1.8
        ))
        func key(_ ring: OuterRingState) -> DockIconRenderKey {
            DockIconRenderKey(scene: IconSceneState(outerRing: ring), backgroundStyle: .dark, pixelLength: 128)
        }
        XCTAssertEqual(key(ring), key(ring))

        let otherLeftProgress = OuterRingState(
            segments: [RingSegmentState(progress: 0.41, color: ring.segments[0].color, position: .left), ring.segments[1]],
            gap: ring.gap, accessory: ring.accessory, layout: .leftRight
        )
        XCTAssertNotEqual(key(ring), key(otherLeftProgress))
        let recoloured = OuterRingState(
            segments: [RingSegmentState(progress: 0.4, color: red, position: .left), ring.segments[1]],
            gap: ring.gap, accessory: ring.accessory, layout: .leftRight
        )
        XCTAssertNotEqual(key(ring), key(recoloured))
        let partial = OuterRingState(segments: ring.segments, gap: ring.gap, accessory: ring.accessory,
                                     layout: .leftRight, isPartial: true)
        XCTAssertNotEqual(key(ring), key(partial))
        let withoutGlyph = OuterRingState(segments: ring.segments, gap: ring.gap, layout: .leftRight)
        XCTAssertNotEqual(key(ring), key(withoutGlyph))

        // The single ring's split-gap mode moves the arc too.
        let battery = IconPresentationMapper.scene(
            inputs: IconPresentationInputs(snapshot: .placeholder, audioIcon: nil), configuration: .standard
        ).outerRing
        let split = OuterRingState(segments: battery?.segments ?? [], gap: battery?.gap ?? .closed,
                                   accessory: battery?.accessory, strokeScale: battery?.strokeScale ?? 1,
                                   gapProgressMode: .split)
        XCTAssertNotEqual(key(battery ?? split), key(split))
    }

    // MARK: - Which AirPods

    func testSelectionTakesThePickedOrOnlyConnectedAirPods() {
        let picked = airPods("11:22:33:44:55:66", name: "Studio")
        XCTAssertEqual(
            AirPodsBatteryIconSnapshot.selection(
                devices: [airPods()], levels: [:], selectedAddress: nil, observedAt: now
            ), .unavailable, "A connected pair without a reading yet is not a selection"
        )
        XCTAssertEqual(
            AirPodsBatteryIconSnapshot.selection(
                devices: [airPods()], levels: ["AABBCCDDEEFF": level], selectedAddress: nil, observedAt: now
            ), .selected(snapshot(main: nil, left: 40, right: 60, caseLevel: 90))
        )
        XCTAssertEqual(
            AirPodsBatteryIconSnapshot.selection(
                devices: [airPods(), picked], levels: ["AABBCCDDEEFF": level], selectedAddress: nil, observedAt: now
            ), .needsSelection
        )
        // The stored address may be written with separators.
        XCTAssertEqual(
            AirPodsBatteryIconSnapshot.selection(
                devices: [airPods(), picked], levels: ["AABBCCDDEEFF": level],
                selectedAddress: "aa:bb:cc:dd:ee:ff", observedAt: now
            ), .selected(snapshot(main: nil, left: 40, right: 60, caseLevel: 90))
        )
        XCTAssertEqual(
            AirPodsBatteryIconSnapshot.selection(
                devices: [airPods(), picked], levels: ["AABBCCDDEEFF": level],
                selectedAddress: "00:11:22:33:44:55", observedAt: now
            ), .unavailable, "A picked pair that is away is not waited on"
        )
        // Not connected, not a known AirPods model, or a pair with no reading.
        XCTAssertEqual(AirPodsBatteryIconSnapshot.selection(
            devices: [airPods(connected: false)], levels: ["AABBCCDDEEFF": level],
            selectedAddress: nil, observedAt: now
        ), .unavailable)
        XCTAssertEqual(AirPodsBatteryIconSnapshot.selection(
            devices: [airPods(model: nil)], levels: ["AABBCCDDEEFF": level],
            selectedAddress: nil, observedAt: now
        ), .unavailable)
        XCTAssertEqual(AirPodsBatteryIconSnapshot.selection(
            devices: [airPods("BB:CC:DD:EE:FF:00")], levels: ["AABBCCDDEEFF": level],
            selectedAddress: nil, observedAt: now
        ), .unavailable)
        XCTAssertTrue(AirPodsBatteryIconSnapshot.hasConnectedSelection(devices: [airPods()], selectedAddress: nil))
        XCTAssertFalse(AirPodsBatteryIconSnapshot.hasConnectedSelection(devices: [airPods(), picked], selectedAddress: nil))
        XCTAssertTrue(AirPodsBatteryIconSnapshot.hasConnectedSelection(
            devices: [airPods(), picked], selectedAddress: picked.id
        ))
    }

    // MARK: - Scene

    func testSceneShowsTheAirPodsRingWhileAReadingExists() throws {
        let scene = scene(airPodsConfiguration(), airPods: snapshot(main: nil, left: 40, right: 60))
        let ring = try XCTUnwrap(scene.outerRing)
        XCTAssertEqual(ring.layout, .leftRight)
        XCTAssertEqual(ring.segments.map(\.progress), [0.4, 0.6])
        XCTAssertNotNil(ring.accessory, "Two arcs carry the AirPods glyph by default")
        XCTAssertNotNil(scene.footer, "The bottom indicator is untouched")
    }

    func testSceneFallsBackToTheMacBatteryWithoutAReading() {
        let status = StatusSnapshot(
            battery: BatteryStatus(rawPercentage: 70, isPresent: true, isCharging: false,
                                   isLowPowerMode: false, isConnectedToPower: false),
            wifi: .placeholder, volume: .placeholder
        )
        let configuration = airPodsConfiguration()
        let scene = IconPresentationMapper.scene(
            inputs: IconPresentationInputs(snapshot: status, audioIcon: nil, now: now), configuration: configuration
        )
        XCTAssertEqual(scene.outerRing?.layout, .standard)
        XCTAssertEqual(scene.outerRing?.segments.first?.progress, 0.7)
        // The same without the AirPods ring selected.
        XCTAssertEqual(IconPresentationMapper.scene(
            inputs: IconPresentationInputs(snapshot: status, audioIcon: nil, now: now, airPodsBattery: snapshot(main: nil, left: 40, right: 60)),
            configuration: .standard
        ).outerRing?.segments.first?.progress, 0.7, "An AirPods reading never replaces another ring")
    }

    func testSceneFallsBackToTheHardwareRingWhenChosen() {
        var configuration = airPodsConfiguration()
        configuration.airPodsRing.fallback = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .cpuUsage)
        var hardware = HardwareMetricsSnapshot()
        hardware.samples = [.cpuUsage: HardwareMetricSample(
            value: 45, unit: .percent, sampledAt: now, source: .mach, availability: .measured
        )]
        let reading = snapshot(main: nil, left: 40, right: 60)

        XCTAssertEqual(scene(configuration, airPods: reading, hardware: hardware).outerRing?.layout, .leftRight,
                       "AirPods on screen win over the fallback")
        let fallenBack = scene(configuration, hardware: hardware)
        XCTAssertEqual(fallenBack.outerRing?.layout, .standard)
        XCTAssertEqual(fallenBack.outerRing?.segments.first?.progress ?? -1, 0.45, accuracy: 1e-4)
    }

    func testArcOptionsAndSymbolScaleReachTheRing() {
        var configuration = airPodsConfiguration()
        configuration.airPodsRing.usesDualLayout = false
        configuration.airPodsRing.singleColor = red
        XCTAssertEqual(scene(configuration, airPods: snapshot(main: 80, left: nil, right: nil))
            .outerRing?.segments.map(\.color), [red])

        configuration.airPodsRing.usesDualLayout = true
        configuration.airPodsRing.leftColor = red
        configuration.airPodsRing.rightColor = green
        let ring = scene(configuration, airPods: snapshot(main: nil, left: 40, right: 60)).outerRing
        XCTAssertEqual(ring?.segments.map(\.color), [red, green])
        if case let .symbol(symbol)? = ring?.accessory {
            XCTAssertEqual(symbol.scale, configuration.battery.textScale)
        } else {
            XCTFail("Expected the glyph")
        }
    }

    // MARK: - Sampling demand

    func testAHardwareStandInIsSampledOnlyWhileItIsShown() {
        var configuration = airPodsConfiguration()
        configuration.airPodsRing.fallback = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .cpuUsage)

        XCTAssertTrue(configuration.demandedHardwareMetricIDs(airPodsAvailable: true).isEmpty)
        XCTAssertEqual(configuration.demandedHardwareMetricIDs(airPodsAvailable: false), [.cpuUsage])
    }

    func testSettingsReachTheIconConfiguration() {
        let suite = "AirPodsRingPortTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)

        // Defaults keep the historical look.
        XCTAssertEqual(store.airPodsLeftArcColor, .systemBlue)
        XCTAssertEqual(store.airPodsRightArcColor, .primary)
        XCTAssertEqual(store.airPodsSingleArcColor, .primary)

        store.airPodsLeftArcColor = .custom(.init(hue: 0.5, saturation: 0.8, brightness: 0.9))
        store.outerRingContent = .airPodsBattery
        store.airPodsRingUsesDualRing = false
        store.airPodsRingFallback = .hardwareMonitor
        let configuration = store.currentIconPresentationConfiguration

        XCTAssertEqual(configuration.outerRingContent, .airPodsBattery)
        XCTAssertFalse(configuration.airPodsRing.usesDualLayout)
        XCTAssertEqual(configuration.airPodsRing.fallback, .hardwareMonitor)
        XCTAssertEqual(configuration.airPodsRing.leftColor, .custom(IconRGBA.hsb(hue: 0.5, saturation: 0.8, brightness: 0.9)))
        XCTAssertEqual(configuration.airPodsRing.rightColor, .primary)
        XCTAssertEqual(BluetoothIconColorSelection.systemBlue.iconColorRole, .bluetooth)
    }

    func testReadingChangesRepaintTheRingWhileAirPodsAreSelected() {
        let preferences = CurrentValueSubject<IconPresentationSettings, Never>(
            IconPresentationSettings(configuration: .standard, menuBarSize: 24, testsChargingEffect: false)
        )
        let readings = CurrentValueSubject<AirPodsBatteryIconSnapshot?, Never>(nil)
        let model = IconPresentationViewModel(
            snapshot: .placeholder, settings: preferences.value,
            snapshots: Just(StatusSnapshot.placeholder).eraseToAnyPublisher(),
            preferences: preferences.eraseToAnyPublisher(),
            airPodsBatteries: readings.eraseToAnyPublisher(),
            resolveInputs: { IconPresentationInputs(snapshot: $0, audioIcon: nil) }
        )
        var rings: [OuterRingState?] = []
        let subscription = model.$output.sink { rings.append($0.scene.outerRing) }
        defer {
            subscription.cancel()
            model.stop()
        }
        model.start()
        readings.send(snapshot(main: nil, left: 40, right: 60))
        XCTAssertEqual(model.output.scene.outerRing?.layout, .standard, "A battery icon ignores AirPods readings")

        preferences.send(IconPresentationSettings(configuration: airPodsConfiguration(), menuBarSize: 24, testsChargingEffect: false))
        XCTAssertEqual(model.output.scene.outerRing?.layout, .leftRight, "The reading already in hand is used at once")
        readings.send(snapshot(main: 80, left: nil, right: nil))
        XCTAssertEqual(model.output.scene.outerRing?.layout, .standard, "Only an overall reading draws one arc")
        readings.send(nil)
        XCTAssertEqual(model.output.scene.outerRing?.segments.first?.progress, 1,
                       "Without a reading the Mac battery ring is back (full for a battery-less placeholder)")

        // A hardware stand-in is demanded only while it is what the icon shows.
        var configuration = airPodsConfiguration()
        configuration.airPodsRing.fallback = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .cpuUsage)
        preferences.send(IconPresentationSettings(configuration: configuration, menuBarSize: 24, testsChargingEffect: false))
        XCTAssertEqual(model.hardwareMetricDemand, [.cpuUsage])
        readings.send(snapshot(main: nil, left: 40, right: 60))
        XCTAssertTrue(model.hardwareMetricDemand.isEmpty)
    }

    // MARK: - Background read

    func testTheRingReadsLevelsInTheBackgroundOnlyWhileItNeedsThem() async {
        let suite = "AirPodsRingPortTests.wiring.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.showsBluetoothBatteryLevels = false
        let bluetooth = BluetoothDeviceController(
            worker: RingPairedReader(devices: [airPods()]), stateMonitor: RingStateMonitor(),
            batteryReader: RingBatteryReader(levels: ["AABBCCDDEEFF": level]),
            safetyNetInterval: .seconds(30), connectionEvents: RingConnectionEvents()
        )
        let wiring = AirPodsRingDemandWiring(settings: settings, bluetooth: bluetooth)
        var readings: [AirPodsBatteryIconSnapshot?] = []
        let subscription = wiring.airPodsBattery.sink { readings.append($0) }
        var latestReading: AirPodsBatteryIconSnapshot? { readings.last.flatMap { $0 } }
        defer {
            subscription.cancel()
            wiring.stop()
        }

        wiring.start()
        await settle { !readings.isEmpty }
        XCTAssertFalse(wiring.isMonitorClaimed, "A battery ring needs nothing from Bluetooth")
        XCTAssertFalse(bluetooth.isActive)

        // Selected: the monitor is claimed so the device list is read, but a
        // level is only read on the user's opt-in.
        settings.outerRingContent = .airPodsBattery
        await settle { wiring.isMonitorClaimed && bluetooth.devices.count == 1 }
        XCTAssertTrue(wiring.isMonitorClaimed)
        XCTAssertFalse(wiring.isLevelsClaimed, "The background read is the user's opt-in")
        XCTAssertFalse(bluetooth.isBatteryLevelsRequested)

        settings.showsBluetoothBatteryLevels = true
        await settle { wiring.isLevelsClaimed && latestReading != nil }
        XCTAssertTrue(wiring.isLevelsClaimed)
        XCTAssertTrue(bluetooth.isBatteryLevelsRequested)
        XCTAssertEqual(latestReading?.left, 40)
        XCTAssertEqual(latestReading?.right, 60)
        XCTAssertEqual(latestReading?.caseLevel, 90)
        XCTAssertEqual(latestReading?.observedAt, bluetooth.batteryLevelsUpdatedAt)

        // Another ring lets go of both claims.
        settings.outerRingContent = .systemBattery
        await settle { !wiring.isMonitorClaimed }
        XCTAssertFalse(wiring.isLevelsClaimed)
        XCTAssertFalse(bluetooth.isBatteryLevelsRequested)
        XCTAssertFalse(bluetooth.isActive, "Nobody else holds the controller in this test")
    }

    func testStopReleasesWhatTheRingClaimed() async {
        let suite = "AirPodsRingPortTests.stop.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.outerRingContent = .airPodsBattery
        let bluetooth = BluetoothDeviceController(
            worker: RingPairedReader(devices: [airPods()]), stateMonitor: RingStateMonitor(),
            batteryReader: RingBatteryReader(levels: ["AABBCCDDEEFF": level]),
            safetyNetInterval: .seconds(30), connectionEvents: RingConnectionEvents()
        )
        let wiring = AirPodsRingDemandWiring(settings: settings, bluetooth: bluetooth)
        let subscription = wiring.airPodsBattery.sink { _ in }
        wiring.start()
        await settle { wiring.isLevelsClaimed }
        XCTAssertTrue(wiring.isLevelsClaimed)

        subscription.cancel()
        wiring.stop()
        XCTAssertFalse(wiring.isMonitorClaimed)
        XCTAssertFalse(bluetooth.isBatteryLevelsRequested)
        XCTAssertFalse(bluetooth.isActive)
    }

    private func settle(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<2_000 {
            if predicate() { return }
            await Task.yield()
        }
        XCTAssertTrue(predicate(), "The wiring did not settle")
    }

    // MARK: - Geometry helpers

    private func inferredAirPodsGapAngle(left: CGPath, right: CGPath) -> CGFloat {
        inferredAirPodsGapAngle(left: left) + inferredRightGapAngle(right: right)
    }

    private func inferredAirPodsGapAngle(left: CGPath) -> CGFloat {
        let endpoint = lastArcEndpoint(in: left)
        let angle = positiveAngle(atan2(endpoint.y - StatusIconGeometry.batteryCenterY,
                                        endpoint.x - StatusIconGeometry.artworkCenterX))
        return (3 * .pi / 2) - angle
    }

    private func inferredRightGapAngle(right: CGPath) -> CGFloat {
        let endpoint = lastArcEndpoint(in: right)
        let angle = positiveAngle(atan2(endpoint.y - StatusIconGeometry.batteryCenterY,
                                        endpoint.x - StatusIconGeometry.artworkCenterX))
        return angle - (3 * .pi / 2)
    }

    private func positiveAngle(_ angle: CGFloat) -> CGFloat {
        angle >= 0 ? angle : angle + 2 * .pi
    }

    private func firstPoint(in path: CGPath) -> CGPoint {
        var point = CGPoint.zero
        path.applyWithBlock { element in
            guard element.pointee.type == .moveToPoint else { return }
            point = element.pointee.points[0]
        }
        return point
    }

    private func lastArcEndpoint(in path: CGPath) -> CGPoint {
        var point = CGPoint.zero
        path.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: point = element.pointee.points[0]
            case .addQuadCurveToPoint: point = element.pointee.points[1]
            case .addCurveToPoint: point = element.pointee.points[2]
            case .closeSubpath: break
            @unknown default: break
            }
        }
        return point
    }
}

// The fakes in SystemStatusStoreTests and SharedBluetoothStatusTests are
// file-private, so this suite keeps its own.
private final class RingPairedReader: BluetoothPairedDeviceReading {
    private let devices: [BluetoothDevice]
    init(devices: [BluetoothDevice]) { self.devices = devices }
    func read(completion: @escaping @Sendable (BluetoothWorkerResult) -> Void) {
        let devices = self.devices
        Task { @MainActor in completion(.success(devices)) }
    }
}

@MainActor
private final class RingStateMonitor: BluetoothStateMonitoring {
    var onStateChange: ((BluetoothAuthorizationStatus, BluetoothManagerState) -> Void)?
    let authorization = BluetoothAuthorizationStatus.allowed
    func start() { onStateChange?(.allowed, .poweredOn) }
    func stop() {}
}

private final class RingBatteryReader: BluetoothBatteryReading {
    private let levels: [String: BluetoothBatteryLevel]
    init(levels: [String: BluetoothBatteryLevel]) { self.levels = levels }
    func read(completion: @escaping @Sendable ([String: BluetoothBatteryLevel]?) -> Void) {
        let levels = self.levels
        Task { @MainActor in completion(levels) }
    }
}

private final class RingConnectionEvents: BluetoothConnectionEventMonitoring {
    func start(handler: @escaping @Sendable () -> Void) -> Bool { true }
    func stop() {}
}
