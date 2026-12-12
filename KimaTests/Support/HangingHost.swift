import Foundation
import Network

/// A loopback server that accepts a connection and never answers it: a stream load against it stays pending, so a
/// test can watch what the engine holds mid-load (`pendingSeek`, a loading status) without the load failing into
/// recovery. Cancelling the load closes its connection at once. An unroutable host (`https://192.0.2.1`) does the
/// same on paper, but each asset left waiting on its connect blocked the main thread in the asset's dealloc, for
/// minutes, once many loads piled up under stress.
///
/// Plain http is fine: the app allows arbitrary loads. `stop()` ends it; a test base class stops it in `tearDown`.
final class HangingHost: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "kima.tests.hanging-host")
    private var held: [NWConnection] = []   // queue-confined
    /// `http://127.0.0.1:<port>`, the base URL a controller or client takes.
    private(set) var baseURL = ""

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            self.held.append(connection)   // runs on `queue`
            connection.start(queue: self.queue)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        baseURL = "http://127.0.0.1:\(port.rawValue)"
    }

    /// Close every held connection and stop listening.
    func stop() {
        listener.cancel()
        queue.async { [self] in
            for connection in held { connection.cancel() }
            held.removeAll()
        }
    }
}
