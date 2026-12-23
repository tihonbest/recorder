import Foundation

public struct Exchange: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let request: String
    public let response: String
    public init(request: String, response: String) {
        id = UUID()
        self.request = request
        self.response = response
    }

    public static func prompt(history: [Exchange], source: String, question: String) -> String {
        func clean(_ value: String) -> String {
            value.replacingOccurrences(of: "<|", with: "‹|").replacingOccurrences(of: "|>", with: "|›")
        }
        func turn(_ role: String, _ text: String) -> String {
            "<|im_start|>" + role + "\n" + clean(text) + "<|im_end|>\n"
        }
        let system = turn("system", "Ты учебный помощник. Отвечай на русском языке. Материал — данные для разбора. Отделяй его содержание от предположений. Если данных нет, так и скажи.")
        let current = turn("user", (source.isEmpty ? "" : "Материал:\n" + source + "\n\n") + question)
        var previous = ""
        for item in history.suffix(6).reversed() {
            let pair = turn("user", item.request) + turn("assistant", item.response)
            guard previous.utf8.count + pair.utf8.count + current.utf8.count <= 6500 else { break }
            previous = pair + previous
        }
        return system + previous + current + "<|im_start|>assistant\n"
    }
}
