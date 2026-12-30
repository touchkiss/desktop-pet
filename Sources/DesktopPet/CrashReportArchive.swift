import Foundation

/// A child waits on a pipe so it can collect the report after the GUI process dies.
/// No login item, signal handler or polling while the app is running.
enum CrashReportArchive {
    static let argument = "--watch-desktop-pet-crashes"

    static func startWatcher() -> Process? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let child = Process()
        child.executableURL = executable
        child.arguments = [argument]
        child.standardInput = Pipe()
        do {
            try child.run()
            return child
        } catch {
            NSLog("DesktopPet crash watcher failed: %@", error.localizedDescription)
            return nil
        }
    }

    static func watch() {
        let reports = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports")
        let archive = AppPaths.supportRoot.appendingPathComponent("CrashReports")
        collect(from: reports, into: archive)
        _ = FileHandle.standardInput.readDataToEndOfFile()
        // ReportCrash writes asynchronously and may move the file to Retired.
        for delay in [5.0, 15.0, 40.0] {
            Thread.sleep(forTimeInterval: delay)
            collect(from: reports, into: archive)
        }
    }

    static func collect(from reports: URL, into archive: URL) {
        let fm = FileManager.default
        for folder in [reports, reports.appendingPathComponent("Retired")] {
            do {
                let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                       options: .skipsHiddenFiles)
                for file in files where file.lastPathComponent.hasPrefix("DesktopPet-") && file.pathExtension == "ips" {
                    let target = archive.appendingPathComponent(file.lastPathComponent)
                    guard !fm.fileExists(atPath: target.path) else { continue }
                    do {
                        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                        let data = try Data(contentsOf: file)
                        // A modern IPS has a metadata line followed by the crash JSON.
                        guard let split = data.firstIndex(of: 10),
                              let header = try JSONSerialization.jsonObject(with: data[..<split]) as? [String: Any],
                              header["app_name"] as? String == "DesktopPet",
                              let report = try JSONSerialization.jsonObject(with: data.dropFirst(split + 1)) as? [String: Any],
                              report["procName"] as? String == "DesktopPet" else { continue }
                        try fm.createDirectory(at: archive, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
                        try data.write(to: target, options: .atomic)
                        NSLog("DesktopPet archived %@", file.lastPathComponent)
                    } catch {
                        NSLog("DesktopPet crash archive failed: %@", error.localizedDescription)
                    }
                }
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch {
                NSLog("DesktopPet crash scan failed: %@", error.localizedDescription)
            }
        }
    }
}
