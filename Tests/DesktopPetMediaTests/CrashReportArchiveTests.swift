import XCTest
@testable import DesktopPet

final class CrashReportArchiveTests: XCTestCase {
    func testArchivesCompletedDesktopPetReportsAcrossBothDirectoriesOnlyOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reports = root.appendingPathComponent("reports")
        let retired = reports.appendingPathComponent("Retired")
        let archive = root.appendingPathComponent("archive")
        let fm = FileManager.default
        try fm.createDirectory(at: retired, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let valid = Data("""
        {"app_name":"DesktopPet"}
        {"procName":"DesktopPet","pid":1}
        """.utf8)
        let name = "DesktopPet-2026-12-29-151638.ips"
        let original = reports.appendingPathComponent(name)
        try valid.write(to: original)
        try valid.write(to: retired.appendingPathComponent("DesktopPet-previous.ips"))
        try valid.write(to: reports.appendingPathComponent("Other-1.ips"))
        try valid.write(to: reports.appendingPathComponent(".DesktopPet-temp.ips"))
        try valid.write(to: reports.appendingPathComponent("DesktopPet-report.diag"))
        try fm.createSymbolicLink(at: reports.appendingPathComponent("DesktopPet-link.ips"),
                                  withDestinationURL: original)
        let pending = retired.appendingPathComponent("DesktopPet-pending.ips")
        try valid.dropLast().write(to: pending)
        CrashReportArchive.collect(from: reports, into: archive)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: archive.path).sorted(), [name, "DesktopPet-previous.ips"])
        XCTAssertTrue(fm.fileExists(atPath: original.path))
        try valid.write(to: pending)
        try fm.moveItem(at: original, to: retired.appendingPathComponent(name))
        try (valid + Data(" ".utf8)).write(to: retired.appendingPathComponent(name))
        CrashReportArchive.collect(from: reports, into: archive)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(name)), valid)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(pending.lastPathComponent)), valid)
    }
}
