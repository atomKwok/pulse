import Foundation
import libzstd

/// A compressed session is immutable between file changes. Decode it one
/// chunk at a time without writing a plaintext copy of the transcript.
enum CompressedSession {
    enum Failure: Error { case invalidStream }

    static func read(_ file: FileHandle, consume: (Data) -> Void) throws {
        guard let stream = ZSTD_createDStream() else { throw Failure.invalidStream }
        defer { ZSTD_freeDStream(stream) }
        guard ZSTD_isError(ZSTD_initDStream(stream)) == 0 else { throw Failure.invalidStream }
        var remaining = 1
        var bytes = [UInt8](repeating: 0, count: ZSTD_DStreamOutSize())
        while let chunk = try file.read(upToCount: ZSTD_DStreamInSize()), !chunk.isEmpty {
            try chunk.withUnsafeBytes { raw in
                var input = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: 0)
                while input.pos < input.size {
                    try Task.checkCancellation()
                    let previous = input.pos
                    let written = try bytes.withUnsafeMutableBytes { destination in
                        var output = ZSTD_outBuffer(dst: destination.baseAddress, size: destination.count, pos: 0)
                        remaining = ZSTD_decompressStream(stream, &output, &input)
                        guard ZSTD_isError(remaining) == 0, output.pos > 0 || input.pos > previous else {
                            throw Failure.invalidStream
                        }
                        return output.pos
                    }
                    if written > 0 { autoreleasepool { consume(Data(bytes.prefix(written))) } }
                }
            }
        }
        // EOF with an unfinished frame must not contribute partial counters.
        guard remaining == 0 else { throw Failure.invalidStream }
    }
}
