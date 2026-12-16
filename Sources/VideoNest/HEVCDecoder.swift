// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import VideoToolbox

/// One session per continuous run in decode order. The caller presents images in PTS order.
final class HEVCDecoder {
    private let session: VTDecompressionSession
    private let format: CMVideoFormatDescription
    private let parameterSets: [Data]
    private let pixelFormat: OSType
    private static let unsupported = SystemRemux.UnsupportedTrack.hevc

    init(configuration: Data, width: Int, height: Int) throws {
        try Task.checkCancellation()
        guard (1...8192).contains(width), (1...8192).contains(height), width * height <= 8192 * 4320,
              (23...65536).contains(configuration.count) else { throw Self.unsupported }
        let header = Array(configuration)
        let profile = header[1] & 31
        let depth = header[17] & 7
        guard header[0] == 1, header[1] & 0xC0 == 0, profile == 1 || profile == 2,
              header[16] & 3 == 1, depth == 0 || (profile == 2 && depth == 2),
              header[18] & 7 == depth, header[21] & 3 == 3 else { throw Self.unsupported }
        parameterSets = try Self.parseParameterSets(header)
        guard let description = try? CMVideoFormatDescription(hevcParameterSets: parameterSets),
              description.presentationDimensions(usePixelAspectRatio: false) == CGSize(width: width, height: height),
              (1...8192).contains(description.dimensions.width),
              (1...8192).contains(description.dimensions.height),
              Int(description.dimensions.width) * Int(description.dimensions.height) <= 8192 * 4320
        else { throw Self.unsupported }
        format = description
        let full = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool == true
        if depth == 2 {
            pixelFormat = full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        } else {
            pixelFormat = full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let attributes = [kCVPixelBufferPixelFormatTypeKey: pixelFormat, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        var decoder: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
            decoderSpecification: spec, imageBufferAttributes: attributes, outputCallback: nil,
            decompressionSessionOut: &decoder) == noErr, let decoder else { throw Self.unsupported }
        session = decoder
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    // Both asynchronous and temporal processing are disabled. The callback completes
    // before DecodeFrame returns, so this single-writer value is read only after it finishes.
    private final class Output: @unchecked Sendable {
        var image: CVPixelBuffer?
    }

    func decode(_ data: Data, pts: Int64) throws -> CVPixelBuffer {
        try Task.checkCancellation()
        guard pts >= 0, validPicture(data) else { throw Self.unsupported }
        let time = CMTime(value: pts, timescale: 1_000_000_000)
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        let output = Output()
        let result = try? CMReadOnlyDataBlockBuffer(data).withUnsafeBlockBuffer { buffer in
            let sample = try CMSampleBuffer(dataBuffer: buffer, formatDescription: format, numSamples: 1,
                                            sampleTimings: [timing], sampleSizes: [data.count])
            return VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, image, timestamp, _ in
                if status == noErr && timestamp == time { output.image = image }
            }
        }
        guard result == noErr, let image = output.image, CVPixelBufferGetPixelFormatType(image) == pixelFormat,
              CVPixelBufferGetWidth(image) == format.dimensions.width,
              CVPixelBufferGetHeight(image) == format.dimensions.height else { throw Self.unsupported }
        return image
    }

    private static func parseParameterSets(_ bytes: [UInt8]) throws -> [Data] {
        var cursor = 23
        func word() throws -> Int {
            guard cursor + 2 <= bytes.count else { throw unsupported }
            defer { cursor += 2 }
            return Int(bytes[cursor]) * 256 + Int(bytes[cursor + 1])
        }
        var sets = [Data]()
        var types = Set<UInt8>()
        for _ in 0..<bytes[22] {
            guard cursor < bytes.count else { throw unsupported }
            let type = bytes[cursor] & 63
            cursor += 1
            let count = try word()
            guard [32, 33, 34, 39, 40].contains(type), types.insert(type).inserted,
                  (1...64).contains(count) else { throw unsupported }
            for _ in 0..<count {
                let length = try word()
                guard length >= 3, length <= bytes.count - cursor,
                      bytes[cursor] == type << 1, (1...7).contains(bytes[cursor + 1]) else { throw unsupported }
                if type <= 34 { sets.append(Data(bytes[cursor..<(cursor + length)])) }
                cursor += length
            }
        }
        guard cursor == bytes.count, types.isSuperset(of: [32, 33, 34]) else { throw unsupported }
        return sets
    }

    /// Validate the length-prefixed access unit before passing its original bytes to VideoToolbox.
    /// Accept repeated headers, but never let a sample silently change the decoder configuration.
    private func validPicture(_ data: Data) -> Bool {
        guard data.count <= 16 * 1024 * 1024 else { return false }
        var cursor = data.startIndex
        var picture = false
        var units = 0
        while cursor < data.endIndex {
            guard data.endIndex - cursor >= 7, units < 1024 else { return false }
            units += 1
            let length = (0..<4).reduce(0) { ($0 << 8) | Int(data[cursor + $1]) }
            cursor += 4
            guard length >= 3, length <= data.endIndex - cursor, data[cursor] & 0x81 == 0,
                  (1...7).contains(data[cursor + 1]) else { return false }
            switch data[cursor] >> 1 {
            case 0...9, 16...21:
                // The first slice starts a picture. Additional slices must belong to it.
                let firstSlice = data[cursor + 2] & 0x80 != 0
                guard firstSlice != picture else { return false }
                picture = true
            case 32...34:
                guard parameterSets.contains(data[cursor..<(cursor + length)]) else { return false }
            case 35...40: break
            default: return false
            }
            cursor += length
        }
        return picture
    }
}
