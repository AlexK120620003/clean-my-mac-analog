import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// Cloud screen: cloud folders on this Mac, how much of each is downloaded, and the largest
/// downloaded files. "Remove download" keeps the file in the cloud; it respects dry run.
@MainActor
@Observable
final class CloudModel {
    enum Phase: Equatable { case idle, scanning, results }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var scan: CloudScan?
    /// Files whose download is being removed right now.
    private(set) var removing: Set<CloudLocalFile.ID> = []
    /// File waiting for the confirmation dialog.
    var pendingRemove: CloudLocalFile?

    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        phase = .idle
        scan = nil
        removing = []
        pendingRemove = nil
    }

    func startScan() {
        guard phase != .scanning else { return }
        phase = .scanning
        let service = env.cloud
        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { service.scan() }.value
            guard !Task.isCancelled, let self else { return }
            self.scan = result
            self.phase = .results
        }
    }

    func removeDownload(_ file: CloudLocalFile, app: AppModel) async {
        pendingRemove = nil
        let size = ByteFormat.string(file.sizeBytes)
        if app.settings.dryRun {
            log(file, dryRun: true, failure: nil)
            app.showToast("Dry run: would remove the download of \(file.name) (\(size)). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        removing.insert(file.id)
        let service = env.cloud
        let error = await Task.detached(priority: .userInitiated) { () -> CloudRemoveError? in
            do { try service.removeDownload(file); return nil } catch let error as CloudRemoveError {
                return error
            } catch {
                return .refused(error.localizedDescription)
            }
        }.value
        removing.remove(file.id)
        if let error {
            if error == .alreadyCloudOnly { scan?.markRemoved(file) }
            log(file, dryRun: false, failure: error.description)
            app.showToast(error.description)
        } else {
            scan?.markRemoved(file)
            log(file, dryRun: false, failure: nil)
            app.showToast("Removed the download of \(file.name). \(size) freed; the file stays in \(file.providerName).")
            app.refreshSystemState()
        }
    }

    private func log(_ file: CloudLocalFile, dryRun: Bool, failure: String?) {
        let record = OperationRecord(date: Date(), module: .cloud, mode: .delete, dryRun: dryRun,
                                     succeededCount: failure == nil ? 1 : 0, failedCount: failure == nil ? 0 : 1, skippedCount: 0,
                                     bytesEstimated: failure == nil ? file.sizeBytes : 0, bytesMeasured: nil,
                                     paths: failure == nil ? [file.url.path] : [],
                                     failures: failure.map { [RemoveFailure(itemID: file.id, path: file.url.path, message: $0)] } ?? [])
        try? env.log.append(record)
    }
}
