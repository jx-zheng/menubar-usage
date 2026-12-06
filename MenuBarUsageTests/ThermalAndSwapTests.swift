import Foundation
import XCTest
@testable import MenuBarUsage

final class DieTemperatureTests: XCTestCase {
    private func reading(_ name: String, _ celsius: Double) -> SensorReading {
        SensorReading(name: name, celsius: celsius)
    }

    func testAveragesOnlyThePMUDieSensors() {
        let average = DieTemperature.average([
            reading("PMU tdie1", 50),
            reading("PMU tdie2", 52),
            reading("PMU tdie3", 54),
            reading("PMU tcal", 45),
            reading("PMU2 tcal", 45),
            reading("PMU tdev1", 31),
            reading("gas gauge battery", 29),
            reading("NAND CH0 temp", 33),
        ])
        XCTAssertEqual(average ?? .nan, 52, accuracy: 0.0001)
    }

    func testIncludesTheSecondPowerManagerDieSensors() {
        let average = DieTemperature.average([
            reading("PMU tdie1", 50),
            reading("PMU tdie2", 52),
            reading("PMU2 tdie1", 56),
            reading("PMU2 tdie2", 58),
            reading("PMU2 tcal", 45),
            reading("PMU2 tdev1", 30),
            reading("PMU2 TR1l", 33),
        ])
        XCTAssertEqual(average ?? .nan, 54, accuracy: 0.0001)
    }

    func testDieSensorNames() {
        XCTAssertTrue(DieTemperature.isDieSensor("PMU tdie1"))
        XCTAssertTrue(DieTemperature.isDieSensor("PMU tdie10"))
        XCTAssertTrue(DieTemperature.isDieSensor("PMU2 tdie1"))
        XCTAssertFalse(DieTemperature.isDieSensor("PMU tcal"))
        XCTAssertFalse(DieTemperature.isDieSensor("PMU2 tcal"))
        XCTAssertFalse(DieTemperature.isDieSensor("PMU tdev1"))
        XCTAssertFalse(DieTemperature.isDieSensor("PMUX tdie1"))
        XCTAssertFalse(DieTemperature.isDieSensor("tdie1"))
        XCTAssertFalse(DieTemperature.isDieSensor("NAND tdie1"))
        XCTAssertFalse(DieTemperature.isDieSensor("PMU"))
    }

    func testZeroIsNoDataForEitherPowerManager() {
        let average = DieTemperature.average([
            reading("PMU tdie1", 0),
            reading("PMU2 tdie1", 0),
            reading("PMU2 tdie2", 48),
        ])
        XCTAssertEqual(average ?? .nan, 48, accuracy: 0.0001)
        XCTAssertNil(DieTemperature.average([reading("PMU tdie1", 0), reading("PMU2 tdie1", 0)]))
    }

    func testDropsNonFiniteAndOutOfRangeValues() {
        let average = DieTemperature.average([
            reading("PMU tdie1", 60),
            reading("PMU tdie2", .nan),
            reading("PMU tdie3", .infinity),
            reading("PMU tdie4", -.infinity),
            reading("PMU tdie5", -12),
            reading("PMU tdie6", 0),
            reading("PMU tdie7", 150.5),
            reading("PMU tdie8", 40),
        ])
        XCTAssertEqual(average ?? .nan, 50, accuracy: 0.0001)
    }

    func testTheUpperBoundIsInclusive() {
        XCTAssertEqual(DieTemperature.average([reading("PMU tdie1", 150)]), 150)
        XCTAssertTrue(DieTemperature.isPlausible(0.1))
        XCTAssertFalse(DieTemperature.isPlausible(0))
        XCTAssertFalse(DieTemperature.isPlausible(150.01))
    }

    func testNoUsableSensorGivesNoAverage() {
        XCTAssertNil(DieTemperature.average([]))
        XCTAssertNil(DieTemperature.average([reading("PMU tcal", 45), reading("PMU2 tcal", 45)]))
        XCTAssertNil(DieTemperature.average([reading("PMU tdie1", .nan), reading("PMU tdie2", 400)]))
    }

    func testCaptionRoundsToWholeDegrees() {
        XCTAssertEqual(DieTemperature.caption(52), "Temp 52 °C")
        XCTAssertEqual(DieTemperature.caption(51.6), "Temp 52 °C")
        XCTAssertEqual(DieTemperature.caption(51.4), "Temp 51 °C")
        XCTAssertEqual(DieTemperature.caption(99.5), "Temp 100 °C")
    }

    func testCaptionIsHiddenWithoutAUsableReading() {
        XCTAssertNil(DieTemperature.caption(nil))
        XCTAssertNil(DieTemperature.caption(.nan))
        XCTAssertNil(DieTemperature.caption(-5))
        XCTAssertNil(DieTemperature.caption(900))
    }
}

final class SwapUsageTests: XCTestCase {
    private let gigabyte: UInt64 = 1_073_741_824

    func testCaptionNamesUsedAndTotalInTheMemoryRowUnits() {
        let swap = SwapUsage(usedBytes: gigabyte + gigabyte / 4, totalBytes: 3 * gigabyte)
        XCTAssertEqual(
            swap.caption,
            "Swap \(ByteText.string(gigabyte + gigabyte / 4)) used of \(ByteText.string(3 * gigabyte))"
        )
        XCTAssertTrue(swap.caption?.hasPrefix("Swap ") == true)
        XCTAssertTrue(swap.caption?.hasSuffix(" GB") == true)
    }

    func testSmallUseIsShownInMegabytes() {
        let swap = SwapUsage(usedBytes: 256 * 1_048_576, totalBytes: gigabyte)
        XCTAssertEqual(swap.caption, "Swap 256 MB used of 1 GB")
    }

    func testNoSwapFileHidesTheCaption() {
        XCTAssertNil(SwapUsage(usedBytes: 0, totalBytes: 0).caption)
    }

    func testUsedIsNeverShownAboveTotal() {
        let swap = SwapUsage(usedBytes: 5 * gigabyte, totalBytes: 2 * gigabyte)
        XCTAssertEqual(swap.caption, "Swap 2 GB used of 2 GB")
    }

    func testSystemSwapReadIsConsistent() {
        guard let swap = SwapSampler.read() else { return XCTFail("vm.swapusage is unavailable") }
        XCTAssertLessThanOrEqual(swap.usedBytes, swap.totalBytes)
    }
}

final class SensorScheduleTests: XCTestCase {
    func testOpenPanelReadsEverySample() {
        XCTAssertTrue(UsageSchedule.sensorsDue(panelVisible: true, secondsSinceLastRead: 0))
        XCTAssertTrue(UsageSchedule.sensorsDue(panelVisible: true, secondsSinceLastRead: 3))
    }

    func testClosedPanelReadsAboutEveryThirtySeconds() {
        XCTAssertTrue(UsageSchedule.sensorsDue(panelVisible: false, secondsSinceLastRead: nil))
        XCTAssertFalse(UsageSchedule.sensorsDue(panelVisible: false, secondsSinceLastRead: 5))
        XCTAssertFalse(UsageSchedule.sensorsDue(panelVisible: false, secondsSinceLastRead: 29.9))
        XCTAssertTrue(UsageSchedule.sensorsDue(panelVisible: false, secondsSinceLastRead: 30))
    }
}

final class DieTemperatureReaderTests: XCTestCase {
    func testLiveReadIsAbsentOrPlausible() {
        let reader = DieTemperatureReader()
        guard let celsius = reader.read() else { return }
        XCTAssertTrue(DieTemperature.isPlausible(celsius))
        // The cached client answers again without rediscovering.
        XCTAssertNotNil(reader.read())
    }
}

@MainActor
final class SensorPanelContentTests: XCTestCase {
    func testReadingsReachTheOpenPanel() {
        let model = AppModel()
        model.panelDidOpen()
        XCTAssertNil(model.content.cpuTemperature)
        XCTAssertNil(model.content.swap)

        model.noteTemperatureReading(52.4)
        model.noteSwapReading(SwapUsage(usedBytes: 1, totalBytes: 2))
        XCTAssertEqual(model.content.cpuTemperature, 52)
        XCTAssertEqual(model.content.swap, SwapUsage(usedBytes: 1, totalBytes: 2))

        // A missing reading hides both lines again.
        model.noteTemperatureReading(nil)
        model.noteSwapReading(nil)
        XCTAssertNil(model.content.cpuTemperature)
        XCTAssertNil(model.content.swap)
    }

    func testImplausibleTemperatureIsNotPublished() {
        let model = AppModel()
        model.panelDidOpen()
        model.noteTemperatureReading(.nan)
        XCTAssertNil(model.content.cpuTemperature)
        model.noteTemperatureReading(400)
        XCTAssertNil(model.content.cpuTemperature)
    }

    func testClosedPanelKeepsTheNewValueUntilItOpens() {
        let model = AppModel()
        // The first value seeds the panel. After that, hidden ticks stay private.
        model.noteCpuReading(1)
        model.noteCpuReading(2)
        model.noteTemperatureReading(50)
        XCTAssertNil(model.content.cpuTemperature)
        model.panelDidOpen()
        XCTAssertEqual(model.content.cpuTemperature, 50)
    }

    func testPanelContentWithoutSensorsMatchesTheDefault() {
        let content = PanelContent()
        XCTAssertNil(content.cpuTemperature)
        XCTAssertNil(content.swap)
        XCTAssertNil(DieTemperature.caption(content.cpuTemperature))
        XCTAssertNil(content.swap?.caption)
    }
}

final class ChartScaleTests: XCTestCase {
    func testTemperatureMapsTwentyToOneHundredOntoTheFullAxis() {
        XCTAssertEqual(ChartScale.temperatureLevel(20), 0)
        XCTAssertEqual(ChartScale.temperatureLevel(100), 100)
        XCTAssertEqual(ChartScale.temperatureLevel(60), 50)
        XCTAssertEqual(ChartScale.temperatureLevel(44) ?? .nan, 30, accuracy: 0.0001)
    }

    func testTemperatureIsClampedToTheRange() {
        XCTAssertEqual(ChartScale.temperatureLevel(5), 0)
        XCTAssertEqual(ChartScale.temperatureLevel(-40), 0)
        XCTAssertEqual(ChartScale.temperatureLevel(130), 100)
    }

    func testMissingTemperatureHasNoLevel() {
        XCTAssertNil(ChartScale.temperatureLevel(nil))
        XCTAssertNil(ChartScale.temperatureLevel(.nan))
        XCTAssertNil(ChartScale.temperatureLevel(.infinity))
    }

    func testIdleTemperatureSitsAboveALowCpuLine() {
        // 44–58 °C against 5–10 % CPU keeps at least 20 points of the axis between the lines.
        for celsius in stride(from: 44.0, through: 58.0, by: 1) {
            let level = ChartScale.temperatureLevel(celsius) ?? 0
            XCTAssertGreaterThanOrEqual(level - 10, 20, "at \(celsius) °C")
        }
    }

    func testLevelToY() {
        XCTAssertEqual(ChartScale.y(level: 0, height: 26), 26)
        XCTAssertEqual(ChartScale.y(level: 100, height: 26), 0)
        XCTAssertEqual(ChartScale.y(level: 50, height: 26), 13)
        XCTAssertEqual(ChartScale.y(level: -20, height: 26), 26)
        XCTAssertEqual(ChartScale.y(level: 140, height: 26), 0)
    }

    func testSampleX() {
        XCTAssertEqual(ChartScale.x(index: 0, count: 30, width: 290), 0)
        XCTAssertEqual(ChartScale.x(index: 29, count: 30, width: 290), 290)
        XCTAssertEqual(ChartScale.x(index: 0, count: 1, width: 290), 0)
    }

    func testSwapFraction() {
        XCTAssertEqual(ChartScale.swapFraction(SwapUsage(usedBytes: 1, totalBytes: 4)), 0.25)
        XCTAssertEqual(ChartScale.swapFraction(SwapUsage(usedBytes: 9, totalBytes: 4)), 1)
        XCTAssertEqual(ChartScale.swapFraction(SwapUsage(usedBytes: 0, totalBytes: 4)), 0)
        XCTAssertNil(ChartScale.swapFraction(SwapUsage(usedBytes: 0, totalBytes: 0)))
        XCTAssertNil(ChartScale.swapFraction(nil))
    }

    func testSwapBandTopUsesTheEightPointBand() {
        XCTAssertEqual(ChartScale.swapBandHeight, 8)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: 0, height: 26), 26)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: 1, height: 26), 18)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: 0.5, height: 26), 22)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: 3, height: 26), 18)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: -1, height: 26), 26)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: .nan, height: 26), 26)
        XCTAssertEqual(ChartScale.swapBandTop(fraction: 1, height: 6), 0)
    }

    func testRunsSkipGapsAndSinglePoints() {
        XCTAssertEqual(ChartScale.runs([1, 2, nil, 3, 4, 5, nil, 6]), [0..<2, 3..<6])
        XCTAssertEqual(ChartScale.runs([1, 2, 3]), [0..<3])
        XCTAssertEqual(ChartScale.runs([nil, 1, nil, 2]), [])
        XCTAssertEqual(ChartScale.runs([]), [])
        XCTAssertEqual(ChartScale.runs([nil, nil]), [])
        XCTAssertEqual(ChartScale.runs([1, .nan, 2, 3]), [2..<4])
    }
}

@MainActor
final class SensorHistoryTests: XCTestCase {
    func testTemperatureHistoryHasOneEntryPerCpuSample() {
        let model = AppModel()
        model.panelDidOpen()
        model.noteCpuReading(5)
        model.noteTemperatureReading(47.6)
        model.noteCpuReading(6)
        model.noteTemperatureReading(nil)
        model.noteCpuReading(7)
        model.noteCpuReading(nil)
        XCTAssertEqual(model.content.cpuHistory, [5, 6, 7])
        XCTAssertEqual(model.content.cpuTemperatureHistory, [nil, 48, nil])
    }

    func testSwapHistoryHasOneEntryPerMemorySample() {
        let model = AppModel()
        model.panelDidOpen()
        model.noteMemoryReading(SystemSampler.Memory(usedBytes: 50, totalBytes: 100))
        model.noteSwapReading(SwapUsage(usedBytes: 1, totalBytes: 4))
        model.noteMemoryReading(SystemSampler.Memory(usedBytes: 60, totalBytes: 100))
        model.noteSwapReading(SwapUsage(usedBytes: 0, totalBytes: 0))
        model.noteMemoryReading(SystemSampler.Memory(usedBytes: 70, totalBytes: 100))
        model.noteMemoryReading(nil)
        XCTAssertEqual(model.content.memoryHistory, [50, 60, 70])
        XCTAssertEqual(model.content.swapHistory, [nil, 0.25, nil])
    }

    func testHistoriesKeepTheSharedWindow() {
        let model = AppModel()
        model.panelDidOpen()
        model.noteTemperatureReading(50)
        model.noteSwapReading(SwapUsage(usedBytes: 2, totalBytes: 4))
        for value in 0..<40 {
            model.noteCpuReading(Double(value))
            model.noteMemoryReading(SystemSampler.Memory(usedBytes: UInt64(value), totalBytes: 100))
        }
        XCTAssertEqual(model.content.cpuTemperatureHistory.count, model.content.cpuHistory.count)
        XCTAssertEqual(model.content.swapHistory.count, model.content.memoryHistory.count)
        XCTAssertEqual(model.content.cpuTemperatureHistory.count, 30)
        XCTAssertEqual(Set(model.content.swapHistory.compactMap { $0 }), [0.5])
    }
}
