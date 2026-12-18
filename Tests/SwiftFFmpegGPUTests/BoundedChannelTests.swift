import Testing

@testable import SwiftFFmpegGPU

struct BoundedChannelTests {
    @Test(.timeLimit(.minutes(1)))
    func `a sender blocked on a full channel returns once the channel finishes`() async throws {
        let channel = BoundedChannel<Int>(capacity: 1)
        await channel.send(1)
        let blocked = Task { await channel.send(2) }
        try await Task.sleep(for: .milliseconds(50))
        channel.finish()
        await blocked.value
        #expect(try await channel.receive() == 1)
        #expect(try await channel.receive() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `sending after finish drops the element instead of spinning`() async throws {
        let channel = BoundedChannel<Int>(capacity: 1)
        channel.finish()
        await channel.send(1)
        channel.sendWithoutWaiting(2)
        #expect(try await channel.receive() == nil)
    }

    @Test func `elements arrive in order with backpressure`() async throws {
        let channel = BoundedChannel<Int>(capacity: 2)
        let producer = Task {
            for value in 0..<100 { await channel.send(value) }
            channel.finish()
        }
        var received: [Int] = []
        while let value = try await channel.receive() { received.append(value) }
        await producer.value
        #expect(received == Array(0..<100))
    }
}
