import Foundation
import Testing
@testable import CleanCoreKit

@Suite("Battery")
struct BatteryTests {
    /// Trimmed from an M5 Pro MacBook Pro on macOS 27.2: plugged in, held at 80 %, no
    /// `Temperature` key and capacities only inside `BatteryData`.
    static var appleSiliconRegistry: [String: Any] { [
        "BatteryInstalled": true,
        "CurrentCapacity": 80,
        "MaxCapacity": 100,
        "CycleCount": 64,
        "DesignCycleCount9C": 1000,
        "ExternalConnected": true,
        "IsCharging": false,
        "FullyCharged": false,
        "AvgTimeToEmpty": 65535,
        "AvgTimeToFull": 65535,
        "Amperage": 0,
        "Voltage": 12363,
        "AdapterDetails": ["Watts": 90, "AdapterVoltage": 20000],
        "BatteryData": [
            "AppleRawCurrentCapacity": 6964,
            "AppleRawMaxCapacity": 8820,
            "DesignCapacity": 8579,
            "FullChargeCapacity": 8820,
            "NominalChargeCapacity": 9064,
            "MaxCapacity": 100,
            "CurrentCapacity": 80,
        ] as [String: Any],
    ] }

    static var appleSiliconPowerSource: [String: Any] { [
        "Is Present": true,
        "Is Charging": false,
        "Is Charged": false,
        "Power Source State": "AC Power",
        "Current Capacity": 80,
        "Max Capacity": 100,
        "Time to Empty": 0,
        "Time to Full Charge": 0,
        "DesignCycleCount": 300,
        "LPM Active": false,
        "Type": "InternalBattery",
    ] }

    @Test func appleSiliconPluggedInHeldAt80() throws {
        let b = try #require(BatteryStatus.parse(registry: Self.appleSiliconRegistry,
                                                 powerSource: Self.appleSiliconPowerSource,
                                                 sensorTemperature: 27.4))
        #expect(b.chargePercent == 80)
        #expect(b.state == .pluggedNotCharging)
        #expect(b.statusLine == "Plugged in · not charging")
        #expect(b.cycleCount == 64)
        #expect(b.designCycleCount == 1000)
        // 8820 / 8579 is above design; System Settings shows 100 %.
        #expect(b.healthPercent == 100)
        #expect(b.fullChargeCapacityMAh == 8820)
        #expect(b.designCapacityMAh == 8579)
        #expect(b.temperatureCelsius == 27.4)
        #expect(b.condition == .normal)
        #expect(b.conditionTitle == "Normal")
        #expect(b.adapterWatts == 90)
        #expect(b.minutesToEmpty == nil)
        #expect(b.minutesToFull == nil)
    }

    @Test func onBatteryWithEstimate() throws {
        var ps = Self.appleSiliconPowerSource
        ps["Power Source State"] = "Battery Power"
        ps["Time to Empty"] = 340
        ps["Current Capacity"] = 57
        var reg = Self.appleSiliconRegistry
        reg["ExternalConnected"] = false
        let b = try #require(BatteryStatus.parse(registry: reg, powerSource: ps))
        #expect(b.state == .battery)
        #expect(b.isOnBattery)
        #expect(b.chargePercent == 57)
        #expect(b.minutesToEmpty == 340)
        #expect(b.statusLine == "On battery · 5:40 left")
        #expect(b.adapterWatts == nil)
    }

    @Test func calculatingEstimateIsNil() throws {
        var ps = Self.appleSiliconPowerSource
        ps["Power Source State"] = "Battery Power"
        ps["Time to Empty"] = -1
        let b = try #require(BatteryStatus.parse(registry: Self.appleSiliconRegistry, powerSource: ps))
        #expect(b.minutesToEmpty == nil)
        #expect(b.statusLine == "On battery")
    }

    @Test func charging() throws {
        var ps = Self.appleSiliconPowerSource
        ps["Is Charging"] = true
        ps["Time to Full Charge"] = 45
        let b = try #require(BatteryStatus.parse(registry: Self.appleSiliconRegistry, powerSource: ps))
        #expect(b.state == .charging)
        #expect(b.statusLine == "Charging · 0:45 to full")
    }

    @Test func fullyCharged() throws {
        var ps = Self.appleSiliconPowerSource
        ps["Is Charged"] = true
        ps["Current Capacity"] = 100
        let b = try #require(BatteryStatus.parse(registry: Self.appleSiliconRegistry, powerSource: ps))
        #expect(b.state == .charged)
        #expect(b.statusLine == "Fully charged")
    }

    @Test func wornBatteryHealth() throws {
        var reg = Self.appleSiliconRegistry
        var data = reg["BatteryData"] as! [String: Any]
        data["AppleRawMaxCapacity"] = 7300
        reg["BatteryData"] = data
        let b = try #require(BatteryStatus.parse(registry: reg, powerSource: Self.appleSiliconPowerSource))
        // 7300 / 8579 = 85.09 %
        #expect(b.healthPercent == 85)
    }

    @Test func intelStyleRegistry() throws {
        // Older Macs: MaxCapacity in mAh, top-level DesignCapacity, Temperature in 1/100 °C.
        let reg: [String: Any] = [
            "BatteryInstalled": true,
            "CurrentCapacity": 4100,
            "MaxCapacity": 5000,
            "DesignCapacity": 6000,
            "CycleCount": 812,
            "Temperature": 3051,
            "ExternalConnected": false,
            "IsCharging": false,
            "AvgTimeToEmpty": 200,
        ]
        let b = try #require(BatteryStatus.parse(registry: reg, powerSource: nil))
        #expect(b.chargePercent == 82)
        #expect(b.state == .battery)
        #expect(b.minutesToEmpty == 200)
        #expect(b.healthPercent == 83)
        #expect(b.temperatureCelsius == 30.51)
        #expect(b.cycleCount == 812)
    }

    @Test func serviceRecommended() throws {
        var ps = Self.appleSiliconPowerSource
        ps["BatteryHealthCondition"] = "Service Recommended"
        let b = try #require(BatteryStatus.parse(registry: Self.appleSiliconRegistry, powerSource: ps))
        #expect(b.condition == .serviceRecommended("Service Recommended"))
        #expect(b.conditionTitle == "Service Recommended")
    }

    @Test func implausibleSensorFallsBackToRegistry() throws {
        var reg = Self.appleSiliconRegistry
        reg["Temperature"] = 2950
        let b = try #require(BatteryStatus.parse(registry: reg, powerSource: Self.appleSiliconPowerSource, sensorTemperature: -273))
        #expect(b.temperatureCelsius == 29.5)
    }

    @Test func desktopHasNoBattery() {
        #expect(BatteryStatus.parse(registry: nil, powerSource: nil) == nil)
        #expect(BatteryStatus.parse(registry: ["BatteryInstalled": false], powerSource: ["Is Present": false]) == nil)
    }

    @Test func clockFormat() {
        #expect(BatteryStatus.clock(5) == "0:05")
        #expect(BatteryStatus.clock(340) == "5:40")
    }

    @Test func looseDecoding() {
        #expect(Loose.int(NSNumber(value: 42)) == 42)
        #expect(Loose.int(UInt64.max) == -1)  // signed amperage stored as UInt64
        #expect(Loose.int(Double.nan) == nil)
        #expect(Loose.int("12") == 12)
        #expect(Loose.bool(1) == true)
        #expect(Loose.bool(NSNumber(value: false)) == false)
    }
}

@Suite("Network")
struct NetworkTests {
    @Test func ratesSumPhysicalInterfacesOnly() {
        let old: [String: NetworkCounters] = [
            "en0": .init(received: 1_000, sent: 500),
            "en7": .init(received: 0, sent: 0),
            "lo0": .init(received: 0, sent: 0),
            "utun4": .init(received: 0, sent: 0),
            "awdl0": .init(received: 0, sent: 0),
        ]
        let new: [String: NetworkCounters] = [
            "en0": .init(received: 3_000, sent: 1_500),
            "en7": .init(received: 1_000, sent: 0),
            "lo0": .init(received: 9_999_999, sent: 9_999_999),
            "utun4": .init(received: 2_000, sent: 1_000),
            "awdl0": .init(received: 5_000, sent: 5_000),
        ]
        let r = NetworkRates.between(old, new, seconds: 2)
        #expect(r.down == 1_500)  // (2000 + 1000) / 2
        #expect(r.up == 500)
    }

    @Test func newOrResetInterfaceDoesNotSpike() {
        let old: [String: NetworkCounters] = ["en0": .init(received: 10_000, sent: 10_000)]
        let new: [String: NetworkCounters] = [
            "en0": .init(received: 500, sent: 10_100),          // counters reset
            "en5": .init(received: 1_000_000, sent: 1_000_000), // just plugged in
        ]
        let r = NetworkRates.between(old, new, seconds: 1)
        #expect(r.down == 0)
        #expect(r.up == 100)
    }

    @Test func zeroIntervalIsZero() {
        let c: [String: NetworkCounters] = ["en0": .init(received: 1, sent: 1)]
        #expect(NetworkRates.between(c, c, seconds: 0) == .zero)
    }

    @Test func filter() {
        #expect(NetworkInterfaceFilter.countsTowardTotal("en0"))
        #expect(NetworkInterfaceFilter.countsTowardTotal("pdp_ip0"))
        for name in ["lo0", "utun0", "awdl0", "llw0", "bridge0", "ap1", "anpi0", "gif0", "stf0", "ipsec0", "nan0"] {
            #expect(!NetworkInterfaceFilter.countsTowardTotal(name), "\(name)")
        }
    }

    @Test func totals() {
        let c: [String: NetworkCounters] = [
            "en0": .init(received: 10, sent: 1), "en1": .init(received: 5, sent: 2), "lo0": .init(received: 100, sent: 100),
        ]
        let t = NetworkSnapshot.totals(c)
        #expect(t.received == 15)
        #expect(t.sent == 3)
    }

    @Test func interfaceKindAndCaption() {
        #expect(NetworkInterfaceInfo.kind(forSystemConfigurationType: "IEEE80211") == .wifi)
        #expect(NetworkInterfaceInfo.kind(forSystemConfigurationType: "Ethernet") == .ethernet)
        #expect(NetworkInterfaceInfo.kind(forSystemConfigurationType: nil) == .other)
        #expect(NetworkInterfaceInfo(name: "en0", kind: .wifi, displayName: "Wi-Fi").caption == "Wi-Fi · en0")
    }
}

@Suite("Bluetooth")
struct BluetoothTests {
    /// Shape of `system_profiler SPBluetoothDataType -json` on macOS 27, addresses removed.
    static let json = """
    {
      "SPBluetoothDataType" : [
        {
          "controller_properties" : { "controller_chipset" : "Apple N1", "controller_state" : "attrib_on" },
          "device_connected" : [
            { "Keychron K4" : { "device_minorType" : "Keyboard", "device_vendorID" : "0x05AC" } },
            { "MX Master 4" : { "device_batteryLevelMain" : "100%", "device_minorType" : "Mouse" } },
            { "Alex’s AirPods Pro" : { "device_batteryLevelLeft" : "80%", "device_batteryLevelRight" : "75%",
                                        "device_batteryLevelCase" : "40%", "device_minorType" : "Headphones" } }
          ],
          "device_not_connected" : [
            { "Alex’s Apple\\u00a0Watch" : { "device_rssi" : "-38" } },
            { "iPhone (Alex)" : { "device_rssi" : "-38" } },
            { "MAJOR IV" : { "device_minorType" : "Headphones" } }
          ]
        }
      ]
    }
    """

    @Test func parsesConnectedFirst() {
        let devices = BluetoothProfileParser.parse(Data(Self.json.utf8))
        #expect(devices.map(\.name) == ["Keychron K4", "MX Master 4", "Alex’s AirPods Pro", "Alex’s Apple Watch", "iPhone (Alex)", "MAJOR IV"])
        #expect(devices.prefix(3).allSatisfy { $0.isConnected })
        #expect(!devices[3].isConnected)
        #expect(devices.map(\.kind) == [.keyboard, .mouse, .headphones, .watch, .phone, .headphones])
    }

    @Test func batteryLevels() {
        let devices = BluetoothProfileParser.parse(Data(Self.json.utf8))
        #expect(devices[0].batterySummary == nil)
        #expect(devices[1].batteryMain == 100)
        #expect(devices[1].batterySummary == "100%")
        let pods = devices[2]
        #expect(pods.batterySummary == "L 80% · R 75% · Case 40%")
        #expect(pods.lowestBattery == 75)
    }

    @Test func garbageGivesEmptyList() {
        #expect(BluetoothProfileParser.parse(Data("not json".utf8)).isEmpty)
        #expect(BluetoothProfileParser.parse(Data("{}".utf8)).isEmpty)
        #expect(BluetoothProfileParser.percent("120%") == nil)
        #expect(BluetoothProfileParser.percent(" 7 %") == 7)
    }
}
