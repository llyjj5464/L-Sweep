// Copyright (C) 2026 Thunder
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

private struct ZstdInputBuffer {
    var source: UnsafeRawPointer?
    var size: Int
    var position: Int
}

private struct ZstdOutputBuffer {
    var destination: UnsafeMutableRawPointer?
    var size: Int
    var position: Int
}

enum Zstandard {
    /// dlopen 一次后永久缓存；每次解压都 dlopen/dlclose 的开销比解压本身还大。
    private static let library: UnsafeMutableRawPointer? = openLibrary()

    static func decompress(_ data: Data) -> Data? {
        guard let library else { return nil }

        typealias Create = @convention(c) () -> UnsafeMutableRawPointer?
        typealias Initialize = @convention(c) (UnsafeMutableRawPointer?) -> Int
        typealias Decompress = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int
        typealias IsError = @convention(c) (Int) -> UInt32
        typealias Free = @convention(c) (UnsafeMutableRawPointer?) -> Int

        guard let createSymbol = dlsym(library, "ZSTD_createDStream"),
              let initializeSymbol = dlsym(library, "ZSTD_initDStream"),
              let decompressSymbol = dlsym(library, "ZSTD_decompressStream"),
              let isErrorSymbol = dlsym(library, "ZSTD_isError"),
              let freeSymbol = dlsym(library, "ZSTD_freeDStream") else { return nil }
        let create = unsafeBitCast(createSymbol, to: Create.self)
        let initialize = unsafeBitCast(initializeSymbol, to: Initialize.self)
        let decompress = unsafeBitCast(decompressSymbol, to: Decompress.self)
        let isError = unsafeBitCast(isErrorSymbol, to: IsError.self)
        let free = unsafeBitCast(freeSymbol, to: Free.self)
        guard let context = create() else { return nil }
        defer { _ = free(context) }
        guard isError(initialize(context)) == 0 else { return nil }

        let chunkSize = 64 * 1024
        let outputPointer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 1)
        defer { outputPointer.deallocate() }

        return data.withUnsafeBytes { bytes in
            var input = ZstdInputBuffer(source: bytes.baseAddress, size: bytes.count, position: 0)
            var output = ZstdOutputBuffer(destination: outputPointer, size: chunkSize, position: 0)
            var result = Data()
            while input.position < input.size {
                let previousPosition = input.position
                output.position = 0
                let remaining = withUnsafeMutablePointer(to: &output) { outputBuffer in
                    withUnsafeMutablePointer(to: &input) { inputBuffer in
                        decompress(context, UnsafeMutableRawPointer(outputBuffer), UnsafeMutableRawPointer(inputBuffer))
                    }
                }
                guard isError(remaining) == 0 else { return nil }
                result.append(outputPointer.assumingMemoryBound(to: UInt8.self), count: output.position)
                if output.position == 0 && input.position == previousPosition { return nil }
            }
            return result
        }
    }

    private static func openLibrary() -> UnsafeMutableRawPointer? {
        for name in ["libzstd.dylib", "libzstd.1.dylib", "/usr/lib/libzstd.dylib", "/opt/homebrew/lib/libzstd.dylib", "/usr/local/lib/libzstd.dylib"] {
            if let handle = dlopen(name, RTLD_LAZY | RTLD_LOCAL) { return handle }
        }
        return nil
    }
}
