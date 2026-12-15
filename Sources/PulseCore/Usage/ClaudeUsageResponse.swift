import Foundation

struct ClaudeUsageResponse: Decodable, Sendable {
    let fiveHour: ClaudeQuotaData?
    let sevenDay: ClaudeQuotaData?
    let opus: ClaudeQuotaData?
    let sonnet: ClaudeQuotaData?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case opus = "seven_day_opus"
        case sonnet = "seven_day_sonnet"
    }
}

struct ClaudeQuotaData: Decodable, Sendable {
    let utilization: Double?
    let resetsAt: String?

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }
}
