import Synchronization

final class BoundedChannel<Element: Sendable>: Sendable {
    private struct State {
        var buffer: [Element] = []
        var finished = false
        var failure: (any Error)?
        var waitingReceiver: CheckedContinuation<Element?, any Error>?
        var waitingSenders: [CheckedContinuation<Void, Never>] = []
    }

    private enum Outcome {
        case element(Element, CheckedContinuation<Void, Never>?)
        case end((any Error)?)
        case wait
    }

    private let capacity: Int
    private let state = Mutex(State())

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    func send(_ element: Element) async {
        while true {
            let delivered: Bool = state.withLock { state in
                if state.finished { return true }
                if let receiver = state.waitingReceiver {
                    state.waitingReceiver = nil
                    receiver.resume(returning: element)
                    return true
                }
                if state.buffer.count < capacity {
                    state.buffer.append(element)
                    return true
                }
                return false
            }
            if delivered { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow: Bool = state.withLock { state in
                    if state.buffer.count < capacity || state.finished { return true }
                    state.waitingSenders.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
    }

    func sendWithoutWaiting(_ element: Element) {
        let receiver: CheckedContinuation<Element?, any Error>? = state.withLock { state in
            if state.finished { return nil }
            if let receiver = state.waitingReceiver {
                state.waitingReceiver = nil
                return receiver
            }
            state.buffer.append(element)
            return nil
        }
        receiver?.resume(returning: element)
    }

    func finish(throwing error: (any Error)? = nil) {
        let (receiver, senders): (CheckedContinuation<Element?, any Error>?, [CheckedContinuation<Void, Never>]) =
            state.withLock { state in
                state.finished = true
                state.failure = state.failure ?? error
                let receiver = state.buffer.isEmpty ? state.waitingReceiver : nil
                if receiver != nil { state.waitingReceiver = nil }
                let senders = state.waitingSenders
                state.waitingSenders = []
                return (receiver, senders)
            }
        if let receiver {
            if let error { receiver.resume(throwing: error) } else { receiver.resume(returning: nil) }
        }
        for sender in senders { sender.resume() }
    }

    func receive() async throws -> Element? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Element?, any Error>) in
            let outcome: Outcome = state.withLock { state in
                if !state.buffer.isEmpty {
                    let element = state.buffer.removeFirst()
                    let sender = state.waitingSenders.isEmpty ? nil : state.waitingSenders.removeFirst()
                    return .element(element, sender)
                }
                if state.finished { return .end(state.failure) }
                state.waitingReceiver = continuation
                return .wait
            }
            switch outcome {
            case .element(let element, let sender):
                sender?.resume()
                continuation.resume(returning: element)
            case .end(let failure):
                if let failure { continuation.resume(throwing: failure) } else { continuation.resume(returning: nil) }
            case .wait:
                break
            }
        }
    }
}
