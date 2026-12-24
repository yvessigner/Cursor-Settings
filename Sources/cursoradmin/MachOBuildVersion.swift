import Foundation

/// Reads minos and sdk from the LC_BUILD_VERSION load command of a Mach-O binary.
enum MachOBuildVersion {
    struct Versions {
        var minos: String
        var sdk: String
    }

    static func read(_ url: URL?) -> Versions? {
        guard let url, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let bytes = [UInt8](data)
        guard bytes.count >= 32 else { return nil }

        func u32(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let b = bytes[offset..<offset + 4].map(UInt32.init)
            if bigEndian {
                return (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]
            }
            return (b[3] << 24) | (b[2] << 16) | (b[1] << 8) | b[0]
        }

        // Find the slice: thin Mach-O, or the first 64-bit/32-bit slice of a fat file.
        var slice = 0
        guard let magicBE = u32(0, bigEndian: true) else { return nil }
        if magicBE == 0xcafebabe || magicBE == 0xcafebabf {
            let is64 = magicBE == 0xcafebabf
            guard let count = u32(4, bigEndian: true), count > 0 else { return nil }
            let entrySize = is64 ? 32 : 20
            guard 8 + entrySize <= bytes.count else { return nil }
            if is64 {
                guard let hi = u32(8 + 8, bigEndian: true), let lo = u32(8 + 12, bigEndian: true) else { return nil }
                slice = Int(hi) << 32 | Int(lo)
            } else {
                guard let offset = u32(8 + 8, bigEndian: true) else { return nil }
                slice = Int(offset)
            }
        }

        guard let magic = u32(slice, bigEndian: false) else { return nil }
        let is64: Bool
        let swap: Bool
        switch magic {
        case 0xfeedfacf: is64 = true; swap = false
        case 0xcffaedfe: is64 = true; swap = true
        case 0xfeedface: is64 = false; swap = false
        case 0xcefaedfe: is64 = false; swap = true
        default: return nil
        }
        guard let ncmds = u32(slice + 16, bigEndian: swap) else { return nil }
        var offset = slice + (is64 ? 32 : 28)
        for _ in 0..<ncmds {
            guard let cmd = u32(offset, bigEndian: swap), let size = u32(offset + 4, bigEndian: swap), size >= 8 else {
                return nil
            }
            if cmd == 0x32 { // LC_BUILD_VERSION
                guard let minos = u32(offset + 12, bigEndian: swap), let sdk = u32(offset + 16, bigEndian: swap) else {
                    return nil
                }
                return Versions(minos: format(minos), sdk: format(sdk))
            }
            offset += Int(size)
        }
        return nil
    }

    /// xxxx.yy.zz packed as X in the high 16 bits, Y and Z in the next bytes.
    private static func format(_ value: UInt32) -> String {
        let major = value >> 16
        let minor = (value >> 8) & 0xff
        let patch = value & 0xff
        return patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
    }
}
