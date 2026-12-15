import Foundation

enum RelativeTimeFormatter {
    static var abbreviated: RelativeDateTimeFormatter {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }
}

