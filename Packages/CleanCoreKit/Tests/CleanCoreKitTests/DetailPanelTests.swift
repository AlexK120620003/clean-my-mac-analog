import Foundation
import Testing
@testable import CleanCoreKit

@Suite("Menu bar detail readings")
struct DetailPanelTests {
    // MARK: top power

    @Test func topPowerUsesTheSecondSample() {
        let output = """
        Processes: 612 total, 3 running, 609 sleeping, 3121 threads
        Load Avg: 3.20, 2.90, 2.70

        PID    POWER COMMAND
        812    0.0   Claude
        455    0.0   Safari

        Processes: 612 total, 3 running, 609 sleeping, 3121 threads
        Load Avg: 3.20, 2.90, 2.70

        PID    POWER COMMAND
        812    42.1  Claude
        455    18.4  Safari
        1290   9.2   Wispr Flow
        77     0.0   launchd
        """
        let rows = TopPowerParser.parse(output)
        #expect(rows.map(\.command) == ["Claude", "Safari", "Wispr Flow"])
        #expect(rows.first?.pid == 812)
        #expect(rows.first?.power == 42.1)
    }

    @Test func topPowerWithoutHeaderIsEmpty() {
        #expect(TopPowerParser.parse("top: failed").isEmpty)
    }

    // MARK: networkQuality

    @Test func speedTestParsesCombinedResponsiveness() throws {
        let json = #"{"dl_throughput": 412000000, "ul_throughput": 38000000, "responsiveness": 1850, "interface_name": "en0"}"#
        let result = try #require(SpeedTestResult.parse(Data(json.utf8)))
        #expect(result.downloadMbps == 412)
        #expect(result.uploadMbps == 38)
        #expect(result.rpm == 1850)
        #expect(result.responsiveness == .high)
    }

    @Test func speedTestAveragesSplitResponsiveness() throws {
        let json = #"{"dl_throughput": 100000000, "ul_throughput": 20000000, "dl_responsiveness": 600, "ul_responsiveness": 400}"#
        let result = try #require(SpeedTestResult.parse(Data(json.utf8)))
        #expect(result.rpm == 500)
        #expect(result.responsiveness == .medium)
    }

    @Test func speedTestRejectsEmptyOutput() {
        #expect(SpeedTestResult.parse(Data("{}".utf8)) == nil)
        #expect(SpeedTestResult.parse(Data("not json".utf8)) == nil)
    }

    // MARK: diskutil

    @Test func driveInfoSummary() {
        let info = DriveInfo.parse(["FilesystemName": "APFS", "Internal": true, "SolidState": true, "SMARTStatus": "Verified"])
        #expect(info.summary == "APFS, internal SSD")
        #expect(info.smart == .verified)
        #expect(DriveInfo.parse(["SMARTStatus": "Not Supported"]).smart == .notSupported)
        #expect(DriveInfo.parse([:]).summary == "")
    }

    @Test func visibleVolumes() {
        #expect(!MountedVolume.isUserVisible(path: "/", isRoot: true, isInternal: true, isEjectable: false, isRemovable: false))
        #expect(!MountedVolume.isUserVisible(path: "/System/Volumes/Data", isRoot: false, isInternal: true, isEjectable: false, isRemovable: false))
        #expect(MountedVolume.isUserVisible(path: "/Volumes/Samsung T7", isRoot: false, isInternal: false, isEjectable: true, isRemovable: false))
        #expect(MountedVolume.isUserVisible(path: "/Volumes/Installer", isRoot: false, isInternal: true, isEjectable: true, isRemovable: false))
    }

    // MARK: USB

    @Test func usbSkipsBusesHubsAndStorage() {
        let json = """
        {"SPUSBHostDataType": [
          {"_name": "USB31Bus", "_items": [
            {"_name": "CalDigit TS4", "manufacturer": "CalDigit", "_items": [
              {"_name": "USB2.0 Hub", "_items": [{"_name": "iPhone", "manufacturer": "Apple Inc."}]},
              {"_name": "Portable SSD T7", "Media": [{"_name": "T7"}]}
            ]}
          ]}
        ]}
        """
        let devices = USBProfileParser.parse(Data(json.utf8))
        #expect(devices.map(\.name) == ["CalDigit TS4", "iPhone"])
        #expect(devices.first?.manufacturer == "CalDigit")
    }

    // MARK: Wi-Fi

    @Test func wifiSignal() {
        #expect(WiFiDetails(rssi: -50).signalTitle == "Excellent")
        #expect(WiFiDetails(rssi: -70).signalTitle == "Fair")
        #expect(WiFiDetails(rssi: -90).signalTitle == "Weak")
        #expect(WiFiDetails.Security.open.isWeak)
        #expect(!WiFiDetails.Security.wpa3Personal.isWeak)
    }

    // MARK: Disk breakdown

    private func folder(_ name: String, _ size: Int64, _ children: [WalkedNode] = []) -> WalkedNode {
        WalkedNode(name: name, kind: .directory, size: size, itemCount: 1, modified: nil, children: children)
    }

    private func homeTree() -> DiskTree {
        let root = folder("alex", 6_000, [
            folder("Documents", 1_000),
            folder("Downloads", 2_000),
            folder("Library", 3_000, [folder("Developer", 3_000)]),
        ])
        return DiskTree(root: root, rootPath: "/Users/alex")
    }

    @Test func breakdownAddsUpToTheVolume() {
        let volume = VolumeUsage(name: "Macintosh HD", totalBytes: 100_000, availableBytes: 60_000, purgeableBytes: 10_000)
        let b = DiskBreakdown.make(volume: volume, trees: [homeTree()], home: "/Users/alex")
        #expect(b.slices.map(\.name) == ["Developer", "Downloads", "Documents", "System and other", "Purgeable", "Free"])
        #expect(b.slices.reduce(0) { $0 + $1.bytes } == 100_000)
        #expect(b.availableBytes == 70_000)
        #expect(b.measuredAt != nil)
    }

    @Test func breakdownWithoutScanShowsUsed() {
        let volume = VolumeUsage(name: "Macintosh HD", totalBytes: 100, availableBytes: 40, purgeableBytes: 0)
        let b = DiskBreakdown.make(volume: volume, trees: [], home: "/Users/alex")
        #expect(b.slices.map(\.name) == ["Used", "Free"])
        #expect(b.measuredAt == nil)
    }

    @Test func staleScanIsScaledDown() {
        let volume = VolumeUsage(name: "Macintosh HD", totalBytes: 10_000, availableBytes: 7_000, purgeableBytes: 0)
        let b = DiskBreakdown.make(volume: volume, trees: [homeTree()], home: "/Users/alex")
        let measured = b.slices.filter { $0.role == .category }.reduce(0) { $0 + $1.bytes }
        #expect(measured <= 3_000)
        #expect(b.slices.reduce(0) { $0 + $1.bytes } <= 10_000)
    }
}
