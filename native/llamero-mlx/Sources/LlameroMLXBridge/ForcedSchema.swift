// Forced structured output: before each token is picked, every token that would
// break the JSON Schema is ruled out. See native/schema-constraint.

import Foundation
import MLX
import MLXLMCommon
import SchemaConstraint

/// One schema against one model's vocabulary, with the token masks worked out
/// so far. A session keeps the last one, so repeated calls reuse its masks.
final class SchemaMasks {
    let schema: String
    let vocabulary: TokenVocabulary
    let grammar: SchemaGrammar
    private var masks: [SchemaGrammar.State: MLXArray] = [:]
    private static let maxMasks = 512

    init(schema: String, vocabulary: TokenVocabulary) throws {
        self.schema = schema
        self.vocabulary = vocabulary
        self.grammar = try SchemaGrammar(schema: schema)
    }

    /// Nil when the value is still open and no token of this vocabulary fits.
    func mask(_ state: SchemaGrammar.State, stopTokens: Set<Int>, width: Int) -> MLXArray? {
        if let known = masks[state] { return known }
        var allowed = [Bool](repeating: false, count: width)
        let tokens = vocabulary.allowedTokens(grammar, state)
        for token in tokens where token < width { allowed[token] = true }
        // The model may stop exactly when the value is whole.
        let isComplete = grammar.isComplete(state)
        for token in stopTokens where token < width { allowed[token] = isComplete }
        guard allowed.contains(true) else { return nil }
        if masks.count >= Self.maxMasks { masks.removeAll() }
        let mask = MLXArray(allowed)
        masks[state] = mask
        return mask
    }
}

/// A class, because `process` is non-mutating and has to catch up on the token
/// sampled before it.
final class SchemaLogitProcessor: LogitProcessor {
    private let masks: SchemaMasks
    private let stopTokens: Set<Int>
    private var state: SchemaGrammar.State
    private var sampled: MLXArray?
    private(set) var isStuck = false

    init(masks: SchemaMasks, stopTokens: Set<Int>) {
        self.masks = masks
        self.stopTokens = stopTokens
        self.state = masks.grammar.start
    }

    func prompt(_ prompt: MLXArray) {}

    func process(logits: MLXArray) -> MLXArray {
        if let token = sampled?.item(Int.self) {
            // The iterator runs one step past the stop token; that step is unused.
            if stopTokens.contains(token) { return logits }
            state = masks.grammar.advance(state, bytes: masks.vocabulary.bytesByID[token] ?? [])
        }
        guard let mask = masks.mask(state, stopTokens: stopTokens, width: logits.dim(-1)) else {
            isStuck = true
            return logits
        }
        return MLX.where(mask, logits, MLXArray(-Float.infinity).asType(logits.dtype))
    }

    func didSample(token: MLXArray) { sampled = token }
}

/// The ids generation stops on, the same set MLXLMCommon's loop checks.
func stopTokenIDs(_ context: ModelContext) -> Set<Int> {
    var ids = context.configuration.eosTokenIds
    if let eos = context.tokenizer.eosTokenId { ids.insert(eos) }
    for token in context.configuration.extraEOSTokens {
        if let id = context.tokenizer.convertTokenToId(token) { ids.insert(id) }
    }
    return ids
}

/// Generates with the schema forced. Text comes from the tokens' own bytes, so
/// nothing in the JSON is mistaken for a tool call or trimmed by a detokenizer.
func generateForced(
    input: LMInput, parameters: GenerateParameters, context: ModelContext, masks: SchemaMasks,
    onText: (String) -> Void
) async throws -> GenerateCompletionInfo? {
    let stopTokens = stopTokenIDs(context)
    guard !stopTokens.isEmpty else { throw BridgeError(message: "forced structured output needs a model with a stop token") }
    let processor = SchemaLogitProcessor(masks: masks, stopTokens: stopTokens)
    let iterator = try TokenIterator(
        input: input, model: context.model,
        processor: processor,
        sampler: parameters.sampler(), prefillStepSize: parameters.prefillStepSize, maxTokens: parameters.maxTokens)
    let (stream, _) = generateTokenTask(
        promptTokenCount: input.text.tokens.size, modelConfiguration: context.configuration,
        tokenizer: context.tokenizer, iterator: iterator)

    var completion: GenerateCompletionInfo?
    var unsent: [UInt8] = []
    for await generation in stream {
        if processor.isStuck { throw BridgeError(message: "no token of this model fits the schema here") }
        switch generation {
        case .token(let token):
            unsent += masks.vocabulary.bytesByID[token] ?? []
            // A token can end inside a character; hold it until the rest arrives.
            if let text = String(bytes: unsent, encoding: .utf8) {
                onText(text)
                unsent = []
            }
        case .info(let info):
            completion = info
        }
    }
    if !unsent.isEmpty { onText(String(decoding: unsent, as: UTF8.self)) }
    return completion
}
