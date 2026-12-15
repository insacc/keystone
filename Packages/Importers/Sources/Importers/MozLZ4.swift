import Compression
import Foundation

/// Firefox's (and Zen's) compressed JSON files, `*.jsonlz4`: the magic
/// "mozLz40\0", the decompressed size (UInt32, little-endian), then one raw LZ4 block.
enum MozLZ4 {
    enum Failure: Error, Equatable {
        case notMozLZ4, corrupt
    }

    static let magic = Array("mozLz40\0".utf8)

    static func decode(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, Array(bytes[0..<8]) == magic else { throw Failure.notMozLZ4 }
        let size = (0..<4).reduce(0) { $0 | Int(bytes[8 + $1]) << (8 * $1) }
        guard size > 0, size < 1 << 30 else { throw Failure.corrupt }
        let body = Array(bytes[12...])
        var output = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&output, size, body, body.count, nil, COMPRESSION_LZ4_RAW)
        guard written == size else { throw Failure.corrupt }
        return Data(output)
    }

    /// The reverse, for tests.
    static func encode(_ data: Data) -> Data {
        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: input.count + input.count / 255 + 64)
        let written = compression_encode_buffer(&output, output.count, input, input.count, nil, COMPRESSION_LZ4_RAW)
        let size = UInt32(input.count)
        let header = magic + (0..<4).map { UInt8(truncatingIfNeeded: size >> (8 * UInt32($0))) }
        return Data(header + output.prefix(written))
    }
}
