import Foundation
import Testing
@testable import TotalishCore

@Test func onlyOperationNotPermittedIsPrivacy() {
    let eperm = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
    let eacces = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
    // FileManager wraps the POSIX error in a Cocoa one.
    let wrapped = { (posix: NSError) in
        NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError, userInfo: [NSUnderlyingErrorKey: posix])
    }
    #expect(PrivacyAccess.isBlockedByPrivacy(eperm))
    #expect(PrivacyAccess.isBlockedByPrivacy(wrapped(eperm)))
    #expect(PrivacyAccess.isBlockedByPrivacy(POSIXError(.EPERM)))
    #expect(!PrivacyAccess.isBlockedByPrivacy(eacces))
    #expect(!PrivacyAccess.isBlockedByPrivacy(wrapped(eacces)))
    #expect(!PrivacyAccess.isBlockedByPrivacy(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)))
}

@Test func fullDiskAccessIsUnknownWithoutATellingProbe() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tc-fda-\(UUID().uuidString)")
    let locked = root.appendingPathComponent("locked"), open = root.appendingPathComponent("open")
    for folder in [locked, open] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        try? FileManager.default.removeItem(at: root)
    }
    let missing = root.appendingPathComponent("missing")

    #expect(PrivacyAccess.hasFullDiskAccess(probes: []) == nil)
    #expect(PrivacyAccess.hasFullDiskAccess(probes: [missing]) == nil)
    // Unix permissions say nothing about Full Disk Access: the next probe decides.
    #expect(PrivacyAccess.hasFullDiskAccess(probes: [locked]) == nil)
    #expect(PrivacyAccess.hasFullDiskAccess(probes: [missing, locked, open]) == true)
}
