import Foundation

/// Decode only accounting fields. Cached input and reasoning output are
/// already included in the provider's input and output totals.
struct RolloutTokens: Decodable {
    struct Counts: Decodable {
        let input_tokens: Int?
        let output_tokens: Int?
        let cached_input_tokens: Int?
        let cache_write_input_tokens: Int?

        var usage: LocalTokenUsage {
            let input = min(1_000_000_000, max(0, input_tokens ?? 0))
            let read = min(input, max(0, cached_input_tokens ?? 0))
            let write = min(input - read, max(0, cache_write_input_tokens ?? 0))
            return LocalTokenUsage(input: input - read - write,
                                   output: min(1_000_000_000, max(0, output_tokens ?? 0)),
                                   cacheWrite: write, cacheRead: read)
        }
    }

    struct Totals: Decodable {
        let total_token_usage: Counts?
        let last_token_usage: Counts?
    }

    struct Payload: Decodable {
        let type: String?
        let model: String?
        let cwd: String?
        let session_id: String?
        let response_id: String?
        let usage: Counts?
        let info: Totals?
    }

    let timestamp: String
    let type: String
    let payload: Payload
}
