import Darwin
import Foundation

// MARK: - Pure helpers

/// One named reading from the HID temperature sensors.
struct SensorReading: Equatable, Sendable {
    var name: String
    var celsius: Double
}

/// Picks the CPU die sensors out of the HID sensor list and averages them.
enum DieTemperature {
    /// Apple silicon names its die sensors "PMU tdie1", "PMU tdie2" and so on, and Macs with a
    /// second power manager add "PMU2 tdie1" and up. The calibration sensors ("PMU tcal") sit at a
    /// fixed value and every other sensor (battery, NAND, charger, device) is not the die, so only
    /// the tdie names count.
    static let sensorPrefix = "tdie"

    /// Readings outside this range are sensor glitches or placeholders, not temperatures.
    static let validRange: ClosedRange<Double> = 0...150

    /// "PMU tdie3" and "PMU2 tdie3" qualify. "PMU tcal", "PMU tdev1" and "PMUX tdie1" do not.
    static func isDieSensor(_ name: String) -> Bool {
        let parts = name.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].hasPrefix("PMU"), parts[1].hasPrefix(sensorPrefix) else { return false }
        return parts[0].dropFirst(3).allSatisfy(\.isNumber)
    }

    static func isPlausible(_ celsius: Double) -> Bool {
        // Zero is the "no data" value a sensor reports before its first sample.
        celsius.isFinite && celsius > validRange.lowerBound && celsius <= validRange.upperBound
    }

    /// Mean of the plausible die sensors, or nil when none qualify.
    static func average(_ readings: [SensorReading]) -> Double? {
        let values = readings
            .filter { isDieSensor($0.name) && isPlausible($0.celsius) }
            .map(\.celsius)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// The second caption under "All cores", for example "Temp 52 °C". Nil hides the line, which
    /// leaves the CPU row exactly as it is without a temperature.
    static func caption(_ celsius: Double?) -> String? {
        guard let celsius, isPlausible(celsius) else { return nil }
        return "Temp \(Int(celsius.rounded())) °C"
    }
}

/// Swap in use, from `vm.swapusage`.
struct SwapUsage: Equatable, Sendable {
    var usedBytes: UInt64
    var totalBytes: UInt64

    /// The second caption under the memory figures, for example "Swap 1.25 GB used of 3 GB".
    /// Nil when macOS has no swap file yet, so there is nothing to report.
    var caption: String? {
        guard totalBytes > 0 else { return nil }
        let used = min(usedBytes, totalBytes)
        return "Swap \(ByteText.string(used)) used of \(ByteText.string(totalBytes))"
    }
}

extension UsageSchedule {
    /// Temperature and swap are read on every sample while the panel is open and about every 30 s
    /// while it is closed, which keeps a recent value ready for the next open.
    static let closedSensorInterval: TimeInterval = 30

    static func sensorsDue(panelVisible: Bool, secondsSinceLastRead: TimeInterval?) -> Bool {
        if panelVisible { return true }
        guard let secondsSinceLastRead else { return true }
        return secondsSinceLastRead >= closedSensorInterval
    }
}

// MARK: - System readers

enum SwapSampler {
    static func read() -> SwapUsage? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return SwapUsage(usedBytes: usage.xsu_used, totalBytes: usage.xsu_total)
    }
}

/// Reads the CPU die temperature through the private IOHIDEventSystemClient interface. The symbols
/// are looked up at run time, so a system without them simply reports no temperature. The client
/// and the list of die sensors are created once and kept, and the reads touch only those sensors.
/// Not thread safe. The model keeps one read in flight at a time.
final class DieTemperatureReader: @unchecked Sendable {
    private typealias Raw = UnsafeMutableRawPointer
    private typealias CreateClient = @convention(c) (CFAllocator?) -> Raw?
    private typealias SetMatching = @convention(c) (Raw, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (Raw) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (Raw, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (Raw, Int64, Int32, Int64) -> Raw?
    private typealias FloatValue = @convention(c) (Raw, Int32) -> Double

    private struct Symbols {
        var createClient: CreateClient
        var setMatching: SetMatching
        var copyServices: CopyServices
        var copyProperty: CopyProperty
        var copyEvent: CopyEvent
        var floatValue: FloatValue
    }

    private static let usagePage = 0xff00
    private static let usage = 5
    private static let temperatureEventType: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16
    /// Services are looked up again at most this often when none of them return a value, which
    /// covers the sensor list changing after sleep.
    private static let rediscoverInterval: TimeInterval = 60

    private let symbols: Symbols?
    private var client: Raw?
    private var servicesList: CFArray?
    private var dieServices: [(service: Raw, name: String)] = []
    private var lastDiscovery: Date?

    init() {
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let handle, let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        if let createClient = load("IOHIDEventSystemClientCreate", as: CreateClient.self),
           let setMatching = load("IOHIDEventSystemClientSetMatching", as: SetMatching.self),
           let copyServices = load("IOHIDEventSystemClientCopyServices", as: CopyServices.self),
           let copyProperty = load("IOHIDServiceClientCopyProperty", as: CopyProperty.self),
           let copyEvent = load("IOHIDServiceClientCopyEvent", as: CopyEvent.self),
           let floatValue = load("IOHIDEventGetFloatValue", as: FloatValue.self) {
            symbols = Symbols(
                createClient: createClient,
                setMatching: setMatching,
                copyServices: copyServices,
                copyProperty: copyProperty,
                copyEvent: copyEvent,
                floatValue: floatValue
            )
        } else {
            symbols = nil
        }
    }

    deinit {
        releaseClient()
    }

    /// Average CPU die temperature in °C, or nil when the interface or its sensors are missing.
    func read(now: Date = Date()) -> Double? {
        guard let symbols else { return nil }
        if dieServices.isEmpty {
            // Nothing found yet. Look again only after the interval, never on every poll.
            if let lastDiscovery, now.timeIntervalSince(lastDiscovery) < Self.rediscoverInterval { return nil }
            discover(symbols, now: now)
        }
        guard !dieServices.isEmpty else { return nil }

        var readings: [SensorReading] = []
        for (service, name) in dieServices {
            guard let event = symbols.copyEvent(service, Self.temperatureEventType, 0, 0) else { continue }
            let value = symbols.floatValue(event, Self.temperatureField)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            readings.append(SensorReading(name: name, celsius: value))
        }
        if let average = DieTemperature.average(readings) { return average }
        // Every sensor failed. Drop the cached list so the next read after the interval rebuilds it.
        resetServices()
        return nil
    }

    private func discover(_ symbols: Symbols, now: Date) {
        lastDiscovery = now
        resetServices()
        if client == nil {
            client = symbols.createClient(kCFAllocatorDefault)
        }
        guard let client else { return }
        let matching: [String: Int] = ["PrimaryUsagePage": Self.usagePage, "PrimaryUsage": Self.usage]
        _ = symbols.setMatching(client, matching as CFDictionary)
        guard let list = symbols.copyServices(client)?.takeRetainedValue() else { return }
        servicesList = list
        let count = CFArrayGetCount(list)
        for index in 0..<count {
            guard let value = CFArrayGetValueAtIndex(list, index) else { continue }
            let service = UnsafeMutableRawPointer(mutating: value)
            guard let product = symbols.copyProperty(service, "Product" as CFString)?.takeRetainedValue(),
                  let name = product as? String,
                  DieTemperature.isDieSensor(name) else { continue }
            dieServices.append((service, name))
        }
    }

    private func resetServices() {
        dieServices = []
        servicesList = nil
    }

    private func releaseClient() {
        resetServices()
        if let client {
            Unmanaged<AnyObject>.fromOpaque(client).release()
            self.client = nil
        }
    }
}
