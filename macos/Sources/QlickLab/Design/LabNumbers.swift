// Qlick Lab — GPL-3.0-only.
import Foundation

extension Locale {
    /// The interface is in English, and so are its figures, dates and sizes whatever the Mac's region: 0.0°, 9,561,
    /// 1.2 GB. What's typed takes either decimal mark (`LabNumbers.typed`).
    static let lab = Locale(identifier: "en_GB")
}

enum LabNumbers {
    /// "24.3 MB", a size on disk.
    static func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file).locale(.lab)) }

    /// A number typed into a field of `decimals`, with a point or a comma for the decimals: "2,5" is 2.5. In a field of
    /// whole numbers, or beside a point, a comma sets the thousands apart: "5,500" is 5500.
    static func typed(_ text: String, decimals: Int) -> Double? {
        var text = text.filter { !$0.isWhitespace }
        let commas = text.filter { $0 == "," }.count
        let thousands = decimals == 0 && text.range(of: #"^[^\d]*\d{1,3}(,\d{3})+[^\d,]*$"#, options: .regularExpression) != nil
        text = text.contains(".") || commas > 1 || thousands ? text.replacingOccurrences(of: ",", with: "") : text.replacingOccurrences(of: ",", with: ".")
        return formatter(decimals: decimals).number(from: text)?.doubleValue
    }

    /// The formatter of a field for typing: no thousands' mark, `decimals` at most.
    static func formatter(decimals: Int) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = .lab
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = decimals
        formatter.isLenient = true
        return formatter
    }
}
