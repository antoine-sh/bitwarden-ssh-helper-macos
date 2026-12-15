#if !os(macOS)
import Foundation

FileHandle.standardError.write(Data("BitwardenSSHHelper runs on macOS only\n".utf8))
exit(1)
#else
import SwiftUI

// Top-level code runs on the main thread.
MainActor.assumeIsolated {
    BitwardenSSHHelperApp.main()
}
#endif
