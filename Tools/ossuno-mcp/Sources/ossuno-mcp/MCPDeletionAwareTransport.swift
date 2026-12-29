import Foundation
import MCP

/// Keep draining stdin while the SDK runs a batch. Forward the original frames
/// unchanged so the SDK still owns decoding, routing and JSON-RPC responses.
actor MCPDeletionAwareTransport: Transport {
    nonisolated let (stdio, logger) = {
        let transport = StdioTransport()
        return (transport, transport.logger)
    }()
    private let deletions: MCPImageDeletion

    init(deletions: MCPImageDeletion) {
        self.deletions = deletions
    }

    func connect() async throws { try await stdio.connect() }
    func send(_ data: Data) async throws { try await stdio.send(data) }

    func disconnect() async {
        await deletions.inputClosed()
        await stdio.disconnect()
    }

    func receive() -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    for try await frame in await stdio.receive() {
                        try Task.checkCancellation()
                        await deletions.observeFrame(frame)
                        continuation.yield(frame)
                    }
                    await deletions.inputClosed()
                    continuation.finish()
                } catch {
                    await deletions.inputClosed()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }
}
