import Foundation
import zlib

/// Streaming gzip decompressor backed by system zlib.
enum GzipDecompressor {
    enum DecompressionError: LocalizedError {
        case openFailed(String)
        case readFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .openFailed(let name): return "Не удалось открыть архив \(name)"
            case .readFailed(let msg): return "Ошибка распаковки архива: \(msg)"
            case .writeFailed(let name): return "Не удалось записать файл \(name)"
            }
        }
    }

    static func decompress(source: URL, destination: URL) throws {
        guard let gz = gzopen(source.path, "rb") else {
            throw DecompressionError.openFailed(source.lastPathComponent)
        }
        defer { gzclose(gz) }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let output = FileHandle(forWritingAtPath: destination.path) else {
            throw DecompressionError.writeFailed(destination.lastPathComponent)
        }
        defer { try? output.close() }

        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { ptr in
                gzread(gz, ptr.baseAddress, UInt32(ptr.count))
            }
            if bytesRead > 0 {
                try output.write(contentsOf: buffer[0..<Int(bytesRead)])
            } else if bytesRead == 0 {
                var errNum: Int32 = 0
                let errPtr = gzerror(gz, &errNum)
                if errNum != Z_OK && errNum != Z_STREAM_END {
                    let message = errPtr.map { String(cString: $0) } ?? "код \(errNum)"
                    throw DecompressionError.readFailed(message)
                }
                break
            } else {
                var errNum: Int32 = 0
                let errPtr = gzerror(gz, &errNum)
                let message = errPtr.map { String(cString: $0) } ?? "код \(errNum)"
                throw DecompressionError.readFailed(message)
            }
        }
    }
}
