import Foundation

enum DeviceShortName {
    static func valid(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return (1...8).contains(bytes.count) && bytes.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }
}
