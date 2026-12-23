import AppKit
import FastFinderCore

/// Reads files for Inbox in a process of its own, which ends when there is nothing left to read. What macOS loads to
/// recognise text stays in memory for as long as the process that asked for it. It also keeps a damaged file from
/// taking the app down.
final class InboxHelper {
    struct Question: Codable { var path: String, added: Date, own: Set<String>, known: Set<String>, isAwaited: Bool }
    struct Answer: Codable { var name: String, trust: String, why: String, who: String, type: String, hadModel: Bool, own: Set<String>, sender: String? }
    static let argument = "--read-for-inbox"

    // MARK: In the helper

    static func work(_ q: Question) async -> Answer {
        let x = InboxReader.read(q.path, arrived: q.added), own = q.own.union(InboxReader.own(in: x.text))
        let rules = InboxNames.suggest(x, own: own, known: q.known), facts = InboxNames.facts(x, own: own, known: q.known)
        let sender = InboxNames.knownSender(x, own: own), known = sender.map { q.known.union([$0]) } ?? q.known
        var best = rules, hadModel = true
        if rules.trust != .sure, rules.trust != .clear, !InboxReader.isAway(q.path) {
            if InboxReader.model == .ready { if let said = try? await InboxReader.name(x, q.path, own: own, known: known) { best = said } } else { hadModel = false }
        }
        FileText.forget(q.path)
        return Answer(name: best.name, trust: best.trust.rawValue, why: best.why, who: facts.who.isEmpty ? best.who : facts.who, type: facts.type, hadModel: hadModel, own: own, sender: sender)
    }
    /// One question a line comes in, one answer a line goes out, until the app closes its end.
    static func serve() -> Never {
        // Whatever a system library prints must not end up among the answers.
        let out = FileHandle(fileDescriptor: dup(1)); dup2(2, 1)
        while let line = readLine() {
            guard let q = try? JSONDecoder().decode(Question.self, from: Data(line.utf8)) else { exit(1) }
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: q.isAwaited ? .userInitiated : .utility) {
                guard let d = try? JSONEncoder().encode(await work(q)), (try? out.write(contentsOf: d + [10])) != nil else { exit(1) }
                done.signal()
            }
            done.wait()
        }
        exit(0)
    }

    // MARK: In the app

    private let queue = DispatchQueue(label: "inbox.helper"), lock = NSLock()
    private var process: Process?, input: FileHandle?, output: FileHandle?

    /// Nil when the file couldn't be read: the helper stopped, or took far too long.
    func ask(_ q: Question) async -> Answer? {
        await withCheckedContinuation { c in queue.async { c.resume(returning: self.answer(q)) } }
    }
    private func answer(_ q: Question) -> Answer? {
        guard let line = try? JSONEncoder().encode(q), let (p, input, output) = running() else { return nil }
        let late = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: late)
        defer { late.cancel() }
        var got = Data()
        if (try? input.write(contentsOf: line + [10])) != nil {
            while got.last != 10 {
                let d = output.availableData
                if d.isEmpty { break }
                got += d
            }
        }
        if let a = try? JSONDecoder().decode(Answer.self, from: got) { return a }
        close()
        return nil
    }
    private func running() -> (Process, FileHandle, FileHandle)? {
        lock.lock(); defer { lock.unlock() }
        if let process, process.isRunning, let input, let output { return (process, input, output) }
        let p = Process(), to = Pipe(), from = Pipe()
        p.executableURL = Bundle.main.executableURL
        p.arguments = [Self.argument]
        p.standardInput = to; p.standardOutput = from; p.standardError = FileHandle.nullDevice
        // Writing to a helper that has stopped must fail, not end the app.
        _ = fcntl(to.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? p.run()) != nil else { return nil }
        process = p; input = to.fileHandleForWriting; output = from.fileHandleForReading
        return (p, to.fileHandleForWriting, from.fileHandleForReading)
    }
    /// Ends it, at once if it is in the middle of a file.
    func close() {
        lock.lock(); defer { lock.unlock() }
        process?.terminate()
        process = nil; input = nil; output = nil
    }
}
