import Foundation

// Core ML and Vision can retain buffers after releasing their models.
// Closing the app's input pipe ends this local session and frees them.
@main enum RankHelper {
    static func main() {
        guard CommandLine.arguments.count == 2 else { exit(1) }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        var model: RerankScorer?
        do {
            while true {
                try autoreleasepool {
                    switch try RankWire.receive(RankWire.Request.self, from: .standardInput) {
                    case let .rank(batch):
                        guard batch.valid else { throw RankWire.Problem.invalid }
                        if model == nil { model = RerankScorer.load(folder, thresholds: [0, 0, 0, 0]) }
                        if model == nil { exit(RankWire.unloadable) }
                        guard let scores = model?.logits(batch.query, batch.candidates),
                              scores.count == batch.candidates.count else { throw RankWire.Problem.invalid }
                        try RankWire.send(scores, to: .standardOutput)
                    case let .read(options):
                        guard options.valid else { throw RankWire.Problem.invalid }
                        let bytes = try RankWire.read(from: .standardInput, limit: Recognition.maxBytes)
                        try RankWire.send(Recognition.decode(bytes, options), to: .standardOutput)
                    }
                }
            }
        } catch RankWire.Problem.closed {
            return
        } catch {
            // Never print malformed input, model paths, pixels or source text.
            exit(1)
        }
    }
}
