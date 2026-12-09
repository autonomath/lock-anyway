import AppKit
import CoreGraphics

public protocol ComputerUseCoverReading {
    func isCovering() -> Bool
}

/// Codex Computer Use can work on a locked Mac: it unlocks the session behind a full-screen cover drawn by its
/// CUALockScreenGuardian helper, and while that cover is up it unlocks again within two seconds of any lock.
public final class CodexLockScreenCoverReader: ComputerUseCoverReading {
    static let guardianName = "CUALockScreenGuardian"
    static let guardianBundleID = "com.openai.sky.CUAService.guardian"

    public init() {}

    public func isCovering() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return windows.contains { window in
            if window[kCGWindowOwnerName as String] as? String == Self.guardianName {
                return true
            }
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else {
                return false
            }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == Self.guardianBundleID
        }
    }
}
