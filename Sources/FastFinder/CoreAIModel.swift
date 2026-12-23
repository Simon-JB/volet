import Foundation
import FastFinderCore
#if canImport(CoreAI)
import CoreAI

/// Runs a language model exported for the Mac by Apple's recipe with Core AI, which is part of macOS.
///
/// The file holds one function, `main`: it takes some new tokens and the positions of everything so far, scores
/// what could follow each new token, and keeps what it has read in two caches, by position. A position can be
/// written over, so a request that starts like the one before only has to read what is different.
@available(macOS 27.2, *)
final class CoreAIModel: Predictor, @unchecked Sendable {
    /// The longest text the exported models were made for.
    static let longest = 8192
    /// Tokens read at once. Every one of them is scored, so more would take more memory.
    private static let block = 256
    /// macOS keeps memory aside for every length it has seen, until the model is let go. So blocks start and end at
    /// multiples of eight and only come in these sizes. A few tokens before are read again, which changes nothing;
    /// what fills the end comes after the text, so it doesn't count for it, and is written over by what follows.
    private static let sizes = [8, 32, 256], step = 8
    private let model: AIModel, main: InferenceFunction, keys: String, values: String
    #if FF_TRACE
    private let isPlain = ProcessInfo.processInfo.environment["FF_PLAIN"] != nil
    #else
    private let isPlain = false
    #endif
    private var outputs: [Int: NDArray] = [:]
    private var states: [String: NDArray] = [:], room = 0, read: [Int32] = []

    #if FF_TRACE
    private static let began = Date()
    static func trace(_ s: String) {
        var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        print(String(format: "  %6.2fs %6d MB  ", -began.timeIntervalSinceNow, Int(i.phys_footprint / 1_048_576)) + s)
    }
    #else
    @inline(__always) static func trace(_ s: @autoclosure () -> String) {}
    #endif

    struct Unusable: Error { let why: String }

    /// The first time, macOS prepares the file for this Mac's chip, which takes a while; it keeps the result.
    init(_ file: URL) async throws {
        var options = SpecializationOptions(preferredComputeUnitKind: .gpu)
        // The text gets longer with every token: without this, macOS works out the whole network again each time.
        options.expectFrequentReshapes = true
        model = try await AIModel(contentsOf: file, options: options)
        Self.trace("model opened")
        guard let f = try model.loadFunction(named: "main") else { throw Unusable(why: "not the expected kind of model") }
        let d = f.descriptor
        guard Set(d.inputNames) == ["input_ids", "position_ids"], d.outputNames == ["logits"], let k = d.stateNames.first(where: { $0.hasPrefix("key") }),
              let v = d.stateNames.first(where: { $0.hasPrefix("value") }), d.stateNames.count == 2 else { throw Unusable(why: "not the expected kind of model") }
        main = f; keys = k; values = v
        Self.trace("function loaded")
    }

    /// Makes room for this many tokens. What was read stays, unless the room has to grow.
    func begin(_ needed: Int) throws {
        guard needed <= Self.longest else { throw Unusable(why: "too long") }
        guard needed > room else { return }
        states = [:]; read = []; room = 0
        let r = min((max(needed, 2048) + 1023) / 1024 * 1024, Self.longest)
        for n in [keys, values] {
            guard case .ndArray(let a)? = main.descriptor.stateDescriptor(of: n), a.scalarType == .float16, a.shape.count == 5, a.shape[3] < 0 else { throw Unusable(why: "states laid out another way") }
            var shape = a.shape; shape[3] = r
            var x = NDArray(descriptor: a.resolvingDynamicDimensions(shape))
            x.mutableRawView().withUnsafeMutableBytes { p, _, _ in _ = memset(p, 0, shape.reduce(1, *) * 2) }
            states[n] = x
        }
        room = r
        Self.trace("room for \(r)")
    }

    func scores(after tokens: [Int32], last count: Int) async throws -> [[Float16]] {
        guard tokens.count >= count, tokens.count <= room else { throw Unusable(why: "too long") }
        // The last ones are always read again, as scores aren't kept.
        let scored = tokens.count - count
        var at = min(zip(tokens, read).prefix { $0 == $1 }.count, scored), out: [[Float16]] = []
        read.removeLast(read.count - at)
        while at < tokens.count {
            try Task.checkCancellation()
            let start = isPlain ? at : at / Self.step * Self.step, end = min(start + Self.block, tokens.count)
            out += try await step(tokens[start..<end], scoring: max(0, end - max(at, scored)))
            Self.trace("read \(at)..<\(end)")
            read += tokens[at..<end]
            at = end
        }
        return out
    }

    /// Reads a block, and gives the scores after each of its last few tokens.
    private func step(_ block: ArraySlice<Int32>, scoring count: Int) async throws -> [[Float16]] {
        let size = Self.sizes.first { $0 >= block.count } ?? block.count, filled = isPlain || block.startIndex + size > room ? block.count : size
        let tokens = Array(block) + [Int32](repeating: block.last!, count: filled - block.count)
        let inputs = ["input_ids": try row("input_ids", tokens), "position_ids": try row("position_ids", (0..<Int32(block.startIndex + filled)).map { $0 })]
        // Taken out and put back, as each has to be lent on its own.
        guard var k = states.removeValue(forKey: keys), var v = states.removeValue(forKey: values) else { throw Unusable(why: "states missing") }
        defer { states = [keys: k, values: v] }
        var views = InferenceFunction.MutableViews()
        views.insert(&k, for: keys); views.insert(&v, for: values)
        // Into the same place each time: macOS holds on to those it makes itself, some megabytes for every token.
        var scores = try outputs.removeValue(forKey: filled) ?? place(filled)
        var into = InferenceFunction.MutableViews()
        into.insert(&scores, for: "logits")
        _ = try await main.run(inputs: inputs, states: views, outputViews: into)
        defer { if Self.sizes.contains(filled) { outputs[filled] = scores } }
        guard count > 0 else { return [] }
        return scores.view(as: Float16.self).withUnsafePointer { p, shape, strides in
            (block.count - count..<block.count).map { r in
                let from = p + r * strides[1]
                return strides[2] == 1 ? Array(UnsafeBufferPointer(start: from, count: shape[2])) : (0..<shape[2]).map { from[$0 * strides[2]] }
            }
        }
    }

    private func place(_ n: Int) throws -> NDArray {
        guard case .ndArray(let a)? = main.descriptor.outputDescriptor(of: "logits"), a.scalarType == .float16, a.shape.count == 3, a.shape[2] > 0 else { throw Unusable(why: "no scores") }
        return NDArray(descriptor: a.resolvingDynamicDimensions([1, n, a.shape[2]]))
    }
    private func row(_ name: String, _ numbers: [Int32]) throws -> NDArray {
        guard case .ndArray(let a)? = main.descriptor.inputDescriptor(of: name), a.scalarType == .int32 else { throw Unusable(why: "no input \(name)") }
        var x = NDArray(descriptor: a.resolvingDynamicDimensions([1, numbers.count]))
        x.mutableView(as: Int32.self).withUnsafeMutablePointer { p, _, strides in for (i, n) in numbers.enumerated() { p[i * strides[1]] = n } }
        return x
    }
}
#endif
