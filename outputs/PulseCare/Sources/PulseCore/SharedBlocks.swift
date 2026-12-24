import Foundation
import Darwin

/// APFS copies made in Finder or with `cp -c` share their data, so deleting one frees almost nothing.
/// Adapted from PureMac's FileSize.swift (MIT, © 2026 PureMac Contributors). See THIRD_PARTY_NOTICES.md.
enum SharedBlocks {
    /// Identifies the data a file shares with other copies, or nil when it has its own.
    static func identifier(_ path: String) -> String? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS)
        var reply = [UInt32](repeating: 0, count: 5)
        let size = reply.count * MemoryLayout<UInt32>.size
        let status = reply.withUnsafeMutableBytes {
            getattrlist(path, &request, $0.baseAddress, size, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
        }
        guard status == 0, reply[0] == UInt32(size) else { return nil }
        let cloneID = UInt64(reply[1]) | UInt64(reply[2]) << 32
        let flags = UInt64(reply[3]) | UInt64(reply[4]) << 32
        guard cloneID != 0, flags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(cloneID)"
    }
}
