#if !os(macOS)
import Foundation

FileHandle.standardError.write(Data("BitwardenSSHHelper runs on macOS only\n".utf8))
exit(1)
#else
// Placeholder; replaced in Task 10.
#endif
