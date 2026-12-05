import Foundation

struct BinaryArchitectures {
    struct Architecture {
        let cpu: UInt32
        var is64Bit: Bool { cpu & 0x01000000 != 0 }
        var name: String {
            switch cpu {
            case 7: return "Intel 32-bit"
            case 0x01000007: return "Intel 64-bit"
            case 12: return "ARM 32-bit"
            case 0x0100000c: return "ARM 64-bit"
            case 18: return "PowerPC 32-bit"
            case 0x01000012: return "PowerPC 64-bit"
            default: return "CPU type \(cpu)"
            }
        }
    }

    static func read(_ data: Data) -> [Architecture] {
        let bytes = Array(data)
        func word(_ offset: Int, little: Bool = false) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let values = Array(bytes[offset..<offset + 4])
            return (little ? Array(values.reversed()) : values).reduce(0) { ($0 << 8) | UInt32($1) }
        }
        guard let magic = word(0) else { return [] }
        switch magic {
        case 0xfeedface, 0xfeedfacf, 0xcefaedfe, 0xcffaedfe:
            guard let cpu = word(4, little: magic == 0xcefaedfe || magic == 0xcffaedfe),
                  bytes.count >= (magic == 0xfeedfacf || magic == 0xcffaedfe ? 32 : 28) else { return [] }
            return [Architecture(cpu: cpu)]
        case 0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca:
            let little = magic == 0xbebafeca || magic == 0xbfbafeca
            let stride = magic == 0xcafebabf || magic == 0xbfbafeca ? 32 : 20
            guard let count = word(4, little: little), count > 0, count <= 64,
                  8 + Int(count) * stride <= bytes.count else { return [] }
            return (0..<Int(count)).compactMap { word(8 + $0 * stride, little: little).map { Architecture(cpu: $0) } }
        default: return []
        }
    }
}
