import Foundation

/// Which of the stored data a check reads back. All of it would take hours,
/// and on a paid server real money, for a large repository.
public enum CheckData: Hashable, Sendable {
    /// Randomly chosen packs, up to this size in restic's notation. A
    /// repository smaller than that is read in full.
    case sample(size: String)
    /// Every pack whose id starts with this byte: 1/256 of the repository,
    /// and the same packs each time.
    case packs(firstByte: UInt8)

    /// The value for `--read-data-subset`.
    var subset: String {
        switch self {
        case .sample(let size): return size
        case .packs(let firstByte): return "\(Int(firstByte) + 1)/256"
        }
    }

    /// The first bytes of the packs restic reports as damaged, for reading
    /// exactly those again. A pack that could not be downloaded is not one.
    public static func damagedPacks(in message: String) -> Set<UInt8> {
        Set(message.matches(of: #/pack ([0-9a-f]{2})[0-9a-f]{62} contains \d+ errors/#).compactMap {
            UInt8($0.output.1, radix: 16)
        })
    }
}

extension Destination {
    /// What a routine check reads back: minutes on a drive, and little
    /// enough over the network not to matter on the server's bill.
    public var checkSample: CheckData {
        if case .local = self { return .sample(size: "5G") }
        return .sample(size: "1G")
    }
}
