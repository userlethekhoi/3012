import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

final class PortForwardOnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
