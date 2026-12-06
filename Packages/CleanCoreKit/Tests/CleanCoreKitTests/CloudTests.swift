import Foundation
import Testing
@testable import CleanCoreKit

@Suite("Cloud folders")
struct CloudTests {
    @Test func parsesCloudStorageFolderNames() {
        let google = CloudProvider.parse(folderName: "GoogleDrive-name@gmail.com")
        #expect(google.kind == .googleDrive && google.name == "Google Drive" && google.account == "name@gmail.com")
        let oneDrive = CloudProvider.parse(folderName: "OneDrive-Personal")
        #expect(oneDrive.kind == .oneDrive && oneDrive.account == "Personal")
        let dropbox = CloudProvider.parse(folderName: "Dropbox")
        #expect(dropbox.kind == .dropbox && dropbox.account == nil)
        let box = CloudProvider.parse(folderName: "Box-Box")
        #expect(box.kind == .box && box.account == nil)
        // An account with a dash keeps everything after the first one.
        #expect(CloudProvider.parse(folderName: "OneDrive-Acme-Corp").account == "Acme-Corp")
        let other = CloudProvider.parse(folderName: "ProtonDrive-me@proton.me")
        #expect(other.kind == .other && other.name == "Proton Drive" && other.account == "me@proton.me")
    }

    private var provider: CloudProvider {
        CloudProvider(id: "/cloud", kind: .iCloudDrive, name: "iCloud Drive", account: nil, roots: [URL(fileURLWithPath: "/cloud")])
    }

    private func file(_ name: String, _ size: Int64) -> CloudLocalFile {
        CloudLocalFile(url: URL(fileURLWithPath: "/cloud/\(name)"), providerID: "/cloud", providerName: "iCloud Drive", sizeBytes: size)
    }

    @Test func countsDownloadedByAllocatedAndCloudOnlyByLogicalSize() {
        var usage = CloudFolderUsage(provider: provider)
        usage.addFile(logicalSize: 1_000, allocatedSize: 4_096, cloudOnly: false)
        usage.addFile(logicalSize: 5_000_000, allocatedSize: 0, cloudOnly: true)
        #expect(usage.localBytes == 4_096 && usage.localFiles == 1)
        #expect(usage.cloudOnlyBytes == 5_000_000 && usage.cloudOnlyFiles == 1)
        #expect(usage.totalBytes == 5_004_096 && !usage.isEmpty)
    }

    @Test func largestFilesKeepsTheBiggestOverTheMinimum() {
        var largest = LargestFiles(limit: 3, minimumBytes: 100)
        for i in 1...50 { largest.add(file("f\(i)", Int64(i) * 10)) }
        #expect(largest.sorted.map(\.sizeBytes) == [500, 490, 480])
        var none = LargestFiles(limit: 3, minimumBytes: 1_000)
        none.add(file("small", 999))
        #expect(none.sorted.isEmpty)
    }

    @Test func removedDownloadMovesBytesToCloudOnly() {
        var usage = CloudFolderUsage(provider: provider)
        usage.addFile(logicalSize: 300, allocatedSize: 300, cloudOnly: false)
        usage.addFile(logicalSize: 200, allocatedSize: 200, cloudOnly: false)
        let big = file("big", 300)
        var scan = CloudScan(folders: [usage], largeLocal: [big, file("other", 200)], optimizeStorage: nil)
        scan.markRemoved(big)
        #expect(scan.largeLocal.map(\.name) == ["other"])
        #expect(scan.folders[0].localBytes == 200 && scan.folders[0].cloudOnlyBytes == 300)
        #expect(scan.folders[0].localFiles == 1 && scan.folders[0].cloudOnlyFiles == 1)
        #expect(scan.folders[0].totalBytes == 500)
    }

    @Test func cloudRemovalsShowAsCloudOnlyInHistory() {
        let record = OperationRecord(date: Date(), module: .cloud, mode: .delete, dryRun: false, succeededCount: 1, failedCount: 0,
                                     skippedCount: 0, bytesEstimated: 10, bytesMeasured: nil, paths: ["/cloud/big"], failures: [])
        #expect(OperationHistory.destination(record) == "Cloud only")
    }
}
