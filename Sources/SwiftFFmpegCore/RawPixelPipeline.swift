import Accelerate
import Darwin
import Dispatch
import Foundation
import System

public enum RawPixelPipeline {
    /// Converts an RGBA8888 byte stream on `inputFD` to BGRA8888 on `outputFD`.
    /// Uses zero-copy `mmap` when input is a regular file and tiled Accelerate `vImage`
    /// with `InlineArray` channel mapping, falling back to streaming `FileDescriptor` I/O for pipes.
    public static func convertRGBAToBGRA(
        inputFD: FileDescriptor = .standardInput,
        outputFD: FileDescriptor = .standardOutput,
        threads: Int? = nil
    ) throws {
        try convertPackedPixelStream(
            from: .rgba,
            to: .bgra,
            inputFD: inputFD,
            outputFD: outputFD,
            threads: threads
        )
    }

    public static func runRawVideo(job: TranscodeJob) throws {
        let inFormat = job.inputPixelFormat ?? .rgba
        let outFormat = job.outputPixelFormat ?? inFormat

        let inputFD = try openInputDescriptor(path: job.inputPath)
        defer {
            if job.inputPath != "-" && job.inputPath != "pipe:0" {
                try? inputFD.close()
            }
        }

        let outputFD = try openOutputDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer {
            if job.outputPath != "-" && job.outputPath != "pipe:1" {
                try? outputFD.close()
            }
        }

        let hasTimeBounds =
            job.startTimeSeconds != nil || job.durationSeconds != nil || job.toTimeSeconds != nil
        let needsGeometry =
            job.outputDimensions != nil
            || inFormat.bytesPerPixelIfPacked == nil
            || outFormat.bytesPerPixelIfPacked == nil
            || (inFormat != outFormat && inFormat.bytesPerPixelIfPacked != outFormat.bytesPerPixelIfPacked
                && inFormat.bytesPerPixelIfPacked == nil)

        if !needsGeometry && !hasTimeBounds && job.inputDimensions == nil && job.videoFilterGraph == nil {
            if let inBpp = inFormat.bytesPerPixelIfPacked,
                let outBpp = outFormat.bytesPerPixelIfPacked,
                inBpp == outBpp
            {
                try convertPackedPixelStream(
                    from: inFormat,
                    to: outFormat,
                    inputFD: inputFD,
                    outputFD: outputFD,
                    threads: job.threads
                )
                return
            }
        }

        guard let srcDims = job.inputDimensions else {
            throw FFmpegError.missingDimensions
        }
        let dstDims = job.outputDimensions ?? srcDims
        let fps = job.inputFrameRate ?? 25.0
        let startFrame = max(0, Int(((job.startTimeSeconds ?? 0.0) * fps).rounded()))
        var maxFrames = job.maxVideoFrames ?? Int.max
        if let dur = job.durationSeconds {
            maxFrames = min(maxFrames, max(0, Int((dur * fps).rounded())))
        } else if let to = job.toTimeSeconds {
            let effDur = max(0.0, to - (job.startTimeSeconds ?? 0.0))
            maxFrames = min(maxFrames, max(0, Int((effDur * fps).rounded())))
        }

        let srcFrameBytes = inFormat.frameByteCount(width: srcDims.width, height: srcDims.height)
        let dstFrameBytes = outFormat.frameByteCount(width: dstDims.width, height: dstDims.height)

        var srcBuffer = [UInt8](repeating: 0, count: srcFrameBytes)
        var dstBuffer = [UInt8](repeating: 0, count: dstFrameBytes)
        var frameIndex = 0
        var framesWritten = 0

        while framesWritten < maxFrames {
            let bytesRead = try readExact(from: inputFD, into: &srcBuffer)
            if bytesRead == 0 {
                break
            }
            if bytesRead < srcFrameBytes {
                throw FFmpegError.incompletePixelData
            }
            if frameIndex < startFrame {
                frameIndex += 1
                continue
            }

            try convertFrame(
                src: srcBuffer.span,
                srcFormat: inFormat,
                srcDims: srcDims,
                dst: &dstBuffer,
                dstFormat: outFormat,
                dstDims: dstDims,
                colorMatrix: job.colorSpace
            )

            try writeAll(dstBuffer.span.bytes, to: outputFD)
            frameIndex += 1
            framesWritten += 1
        }
    }

    // MARK: - Packed Stream Fast Path

    private static func convertPackedPixelStream(
        from sourceFormat: RawPixelFormat,
        to destinationFormat: RawPixelFormat,
        inputFD: FileDescriptor,
        outputFD: FileDescriptor,
        threads: Int?
    ) throws(FFmpegError) {
        guard let bytesPerPixel = sourceFormat.bytesPerPixelIfPacked,
            destinationFormat.bytesPerPixelIfPacked == bytesPerPixel
        else {
            throw .unsupportedPixelFormat("\(sourceFormat.rawValue) -> \(destinationFormat.rawValue)")
        }

        let isIdentity = sourceFormat == destinationFormat
        let permute4 = permutation4(from: sourceFormat, to: destinationFormat)
        let permute3 = permutation3(from: sourceFormat, to: destinationFormat)
        let flags: vImage_Flags =
            (threads == 1)
            ? vImage_Flags(kvImageDoNotTile)
            : vImage_Flags(kvImageNoFlags)

        if let mapped = try mapRegularInputIfPossible(inputFD) {
            defer { munmap(mapped.pointer, mapped.size) }
            guard mapped.size > 0 else { return }
            guard mapped.size % bytesPerPixel == 0 else {
                throw .incompletePixelData
            }
            if isIdentity {
                try writeAll(
                    UnsafeRawBufferPointer(start: mapped.pointer, count: mapped.size), to: outputFD)
                return
            }

            let chunkCapacity = 16 << 20  // 16 MiB aligned to 12 bytes (multiple of 3 and 4)
            let alignedChunk = (chunkCapacity / 12) * 12
            let outputBuffer = UnsafeMutableRawPointer.allocate(
                byteCount: min(mapped.size, alignedChunk), alignment: 64)
            defer { outputBuffer.deallocate() }

            var offset = 0
            while offset < mapped.size {
                let sliceBytes = min(alignedChunk, mapped.size - offset)
                let srcPtr = UnsafeRawPointer(mapped.pointer).advanced(by: offset)
                try permutePackedChunk(
                    source: srcPtr,
                    destination: outputBuffer,
                    byteCount: sliceBytes,
                    bytesPerPixel: bytesPerPixel,
                    permute4: permute4,
                    permute3: permute3,
                    flags: flags
                )
                try writeAll(UnsafeRawBufferPointer(start: outputBuffer, count: sliceBytes), to: outputFD)
                offset += sliceBytes
            }
            return
        }

        // Streaming FileDescriptor path for pipes / non-regular inputs
        let capacity = (4 << 20 / 12) * 12  // ~4 MiB, divisible by 3 and 4
        let input = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 64)
        let output = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 64)
        defer {
            input.deallocate()
            output.deallocate()
        }

        var remainder = 0
        while true {
            let destSlice = UnsafeMutableRawBufferPointer(
                start: input + remainder, count: capacity - remainder)
            let bytesRead: Int
            do {
                bytesRead = try inputFD.read(into: destSlice, retryOnInterrupt: true)
            } catch {
                throw .ioError(operation: "read", errno: error as? Errno ?? .ioError)
            }

            if bytesRead == 0 {
                guard remainder == 0 else { throw .incompletePixelData }
                return
            }

            let total = remainder + bytesRead
            let completeBytes = (total / bytesPerPixel) * bytesPerPixel
            remainder = total - completeBytes
            if completeBytes == 0 { continue }

            if isIdentity {
                try writeAll(UnsafeRawBufferPointer(start: input, count: completeBytes), to: outputFD)
            } else {
                try permutePackedChunk(
                    source: input,
                    destination: output,
                    byteCount: completeBytes,
                    bytesPerPixel: bytesPerPixel,
                    permute4: permute4,
                    permute3: permute3,
                    flags: flags
                )
                try writeAll(UnsafeRawBufferPointer(start: output, count: completeBytes), to: outputFD)
            }

            if remainder > 0 {
                memmove(input, input + completeBytes, remainder)
            }
        }
    }

    private static func permutePackedChunk(
        source: UnsafeRawPointer,
        destination: UnsafeMutableRawPointer,
        byteCount: Int,
        bytesPerPixel: Int,
        permute4: InlineArray<4, UInt8>?,
        permute3: InlineArray<3, UInt8>?,
        flags: vImage_Flags
    ) throws(FFmpegError) {
        let pixelCount = byteCount / bytesPerPixel
        if bytesPerPixel == 4, let map = permute4 {
            let p0 = map[0]
            let p1 = map[1]
            let p2 = map[2]
            let p3 = map[3]
            let workerCount =
                (flags == vImage_Flags(kvImageDoNotTile) || byteCount < (1 << 20))
                ? 1
                : max(1, min(ProcessInfo.processInfo.activeProcessorCount, byteCount / (512 << 10)))

            if workerCount == 1 {
                var perm: [UInt8] = [p0, p1, p2, p3]
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: source),
                    height: 1,
                    width: vImagePixelCount(pixelCount),
                    rowBytes: byteCount
                )
                var dstBuf = vImage_Buffer(
                    data: destination,
                    height: 1,
                    width: vImagePixelCount(pixelCount),
                    rowBytes: byteCount
                )
                let status = vImagePermuteChannels_ARGB8888(&srcBuf, &dstBuf, &perm, flags)
                guard status == kvImageNoError else { throw .vImageError(status) }
                return
            }

            let pixelsPerSlice = (pixelCount + workerCount - 1) / workerCount
            nonisolated(unsafe) let srcPtr = source
            nonisolated(unsafe) let dstPtr = destination
            var sliceErrors = [vImage_Error](repeating: kvImageNoError, count: workerCount)
            sliceErrors.withUnsafeMutableBufferPointer { errBuf in
                guard let errBase = errBuf.baseAddress else { return }
                nonisolated(unsafe) let errPtr = errBase

                DispatchQueue.concurrentPerform(iterations: workerCount) { sliceIndex in
                    let startPixel = sliceIndex * pixelsPerSlice
                    if startPixel >= pixelCount { return }
                    let countPixels = min(pixelsPerSlice, pixelCount - startPixel)
                    let offset = startPixel * 4
                    let sliceBytes = countPixels * 4
                    var perm: [UInt8] = [p0, p1, p2, p3]
                    var srcBuf = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: srcPtr.advanced(by: offset)),
                        height: 1,
                        width: vImagePixelCount(countPixels),
                        rowBytes: sliceBytes
                    )
                    var dstBuf = vImage_Buffer(
                        data: dstPtr.advanced(by: offset),
                        height: 1,
                        width: vImagePixelCount(countPixels),
                        rowBytes: sliceBytes
                    )
                    errPtr[sliceIndex] = vImagePermuteChannels_ARGB8888(
                        &srcBuf, &dstBuf, &perm, vImage_Flags(kvImageDoNotTile))
                }
            }
            if let firstError = sliceErrors.first(where: { $0 != kvImageNoError }) {
                throw .vImageError(firstError)
            }
        } else if bytesPerPixel == 3, let map = permute3 {
            var perm: [UInt8] = [map[0], map[1], map[2]]
            var srcBuf = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: source),
                height: 1,
                width: vImagePixelCount(pixelCount),
                rowBytes: byteCount
            )
            var dstBuf = vImage_Buffer(
                data: destination,
                height: 1,
                width: vImagePixelCount(pixelCount),
                rowBytes: byteCount
            )
            let status = vImagePermuteChannels_RGB888(&srcBuf, &dstBuf, &perm, flags)
            guard status == kvImageNoError else { throw .vImageError(status) }
        } else {
            memcpy(destination, source, byteCount)
        }
    }

    // MARK: - General Frame Conversion

    public static func convertFrame(
        src: Span<UInt8>,
        srcFormat: RawPixelFormat,
        srcDims: VideoDimensions,
        dst: inout [UInt8],
        dstFormat: RawPixelFormat,
        dstDims: VideoDimensions,
        colorMatrix: VideoColorMatrix? = nil
    ) throws {
        let resolvedMatrix =
            colorMatrix ?? (max(srcDims.width, dstDims.width) >= 1280 ? .bt709 : .bt601)
        // Intermediate RGBA8888 conversion if geometry changes or formats aren't directly packed-equivalent
        if srcDims == dstDims,
            let sb = srcFormat.bytesPerPixelIfPacked,
            let db = dstFormat.bytesPerPixelIfPacked,
            sb == db
        {
            try src.withUnsafeBytes { rawSrc in
                try dst.withUnsafeMutableBytes { rawDst in
                    guard let sPtr = rawSrc.baseAddress, let dPtr = rawDst.baseAddress else { return }
                    if srcFormat == dstFormat {
                        memcpy(dPtr, sPtr, rawSrc.count)
                    } else {
                        try permutePackedChunk(
                            source: sPtr,
                            destination: dPtr,
                            byteCount: rawSrc.count,
                            bytesPerPixel: sb,
                            permute4: permutation4(from: srcFormat, to: dstFormat),
                            permute3: permutation3(from: srcFormat, to: dstFormat),
                            flags: vImage_Flags(kvImageNoFlags)
                        )
                    }
                }
            }
            return
        }

        // Normalize source to RGBA8888 PixelBuffer
        let srcRGBA = vImage.PixelBuffer<vImage.Interleaved8x4>(
            width: srcDims.width, height: srcDims.height)
        try decodeToRGBA8888(
            src: src, format: srcFormat, dims: srcDims, into: srcRGBA, colorMatrix: resolvedMatrix)

        let workingRGBA: vImage.PixelBuffer<vImage.Interleaved8x4>
        if srcDims != dstDims {
            let scaled = vImage.PixelBuffer<vImage.Interleaved8x4>(
                width: dstDims.width, height: dstDims.height)
            srcRGBA.scale(destination: scaled)
            workingRGBA = scaled
        } else {
            workingRGBA = srcRGBA
        }

        try encodeFromRGBA8888(
            workingRGBA, to: dstFormat, dims: dstDims, dst: &dst, colorMatrix: resolvedMatrix)
    }

    private static func decodeToRGBA8888(
        src: Span<UInt8>,
        format: RawPixelFormat,
        dims: VideoDimensions,
        into dest: vImage.PixelBuffer<vImage.Interleaved8x4>,
        colorMatrix: VideoColorMatrix
    ) throws {
        let w = dims.width
        let h = dims.height
        try src.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            switch format {
            case .rgba, .bgra, .argb, .abgr:
                let srcPB = vImage.PixelBuffer<vImage.Interleaved8x4>(
                    data: UnsafeMutableRawPointer(mutating: base),
                    width: w,
                    height: h,
                    byteCountPerRow: w * 4,
                    pixelFormat: vImage.Interleaved8x4.self
                )
                if let map = permutation4(from: format, to: .rgba) {
                    srcPB.permuteChannels(to: (map[0], map[1], map[2], map[3]), destination: dest)
                } else {
                    srcPB.copy(to: dest)
                }
            case .rgb24, .bgr24:
                let mutSrc = UnsafeMutableRawPointer(mutating: base)
                var srcBuf = vImage_Buffer(
                    data: mutSrc, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 3)
                var err = kvImageNoError
                dest.withUnsafeVImageBuffer { dstBuf in
                    var mutableDst = dstBuf
                    err = vImageConvert_RGB888toRGBA8888(
                        &srcBuf, nil, 255, &mutableDst, false, vImage_Flags(kvImageNoFlags))
                }
                guard err == kvImageNoError else { throw FFmpegError.vImageError(err) }
                if format == .bgr24 {
                    dest.permuteChannels(to: (2, 1, 0, 3), destination: dest)
                }
            case .gray:
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base),
                    height: vImagePixelCount(h),
                    width: vImagePixelCount(w),
                    rowBytes: w
                )
                var alpha = [UInt8](repeating: 255, count: w * h)
                var argbErr = kvImageNoError
                dest.withUnsafeVImageBuffer { dstBuf in
                    var mutableDst = dstBuf
                    argbErr = alpha.withUnsafeMutableBytes { alphaBytes in
                        guard let alphaBase = alphaBytes.baseAddress else {
                            return vImage_Error(kvImageMemoryAllocationError)
                        }
                        var alphaBuf = vImage_Buffer(
                            data: alphaBase,
                            height: vImagePixelCount(h),
                            width: vImagePixelCount(w),
                            rowBytes: w
                        )
                        return vImageConvert_Planar8toARGB8888(
                            &srcBuf, &srcBuf, &srcBuf, &alphaBuf, &mutableDst, vImage_Flags(kvImageNoFlags))
                    }
                }
                guard argbErr == kvImageNoError else { throw FFmpegError.vImageError(argbErr) }
            case .yuv420p:
                let yCount = w * h
                let uvW = w / 2
                let uvH = h / 2
                let uvCount = uvW * uvH
                var yBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base), height: vImagePixelCount(h),
                    width: vImagePixelCount(w), rowBytes: w)
                var uBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base.advanced(by: yCount)),
                    height: vImagePixelCount(uvH), width: vImagePixelCount(uvW), rowBytes: uvW)
                var vBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base.advanced(by: yCount + uvCount)),
                    height: vImagePixelCount(uvH), width: vImagePixelCount(uvW), rowBytes: uvW)
                var info = makeYpCbCrToARGBInfo(ypCbCrType: kvImage420Yp8_Cb8_Cr8, colorMatrix: colorMatrix)
                var err = kvImageNoError
                dest.withUnsafeVImageBuffer { dstBuf in
                    var mutableDst = dstBuf
                    var permute: [UInt8] = [1, 2, 3, 0]  // ARGB -> RGBA
                    err = vImageConvert_420Yp8_Cb8_Cr8ToARGB8888(
                        &yBuf, &uBuf, &vBuf, &mutableDst, &info, &permute, 255, vImage_Flags(kvImageNoFlags))
                }
                guard err == kvImageNoError else { throw FFmpegError.vImageError(err) }
            case .nv12:
                let yCount = w * h
                let uvH = h / 2
                var yBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base), height: vImagePixelCount(h),
                    width: vImagePixelCount(w), rowBytes: w)
                var uvBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base.advanced(by: yCount)),
                    height: vImagePixelCount(uvH), width: vImagePixelCount(w / 2), rowBytes: w)
                var info = makeYpCbCrToARGBInfo(ypCbCrType: kvImage420Yp8_CbCr8, colorMatrix: colorMatrix)
                var err = kvImageNoError
                dest.withUnsafeVImageBuffer { dstBuf in
                    var mutableDst = dstBuf
                    var permute: [UInt8] = [1, 2, 3, 0]  // ARGB -> RGBA
                    err = vImageConvert_420Yp8_CbCr8ToARGB8888(
                        &yBuf, &uvBuf, &mutableDst, &info, &permute, 255, vImage_Flags(kvImageNoFlags))
                }
                guard err == kvImageNoError else { throw FFmpegError.vImageError(err) }
            }
        }
    }

    private static func encodeFromRGBA8888(
        _ source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        to format: RawPixelFormat,
        dims: VideoDimensions,
        dst: inout [UInt8],
        colorMatrix: VideoColorMatrix
    ) throws {
        let w = dims.width
        let h = dims.height
        try dst.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            switch format {
            case .rgba, .bgra, .argb, .abgr:
                let dstPB = vImage.PixelBuffer<vImage.Interleaved8x4>(
                    data: base,
                    width: w,
                    height: h,
                    byteCountPerRow: w * 4,
                    pixelFormat: vImage.Interleaved8x4.self
                )
                if let map = permutation4(from: .rgba, to: format) {
                    source.permuteChannels(to: (map[0], map[1], map[2], map[3]), destination: dstPB)
                } else {
                    source.copy(to: dstPB)
                }
            case .rgb24, .bgr24:
                let work = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
                if format == .bgr24 {
                    source.permuteChannels(to: (2, 1, 0, 3), destination: work)
                } else {
                    source.copy(to: work)
                }
                var dstBuf = vImage_Buffer(
                    data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 3)
                var err = kvImageNoError
                work.withUnsafeVImageBuffer { srcBuf in
                    var mutableSrc = srcBuf
                    err = vImageConvert_RGBA8888toRGB888(&mutableSrc, &dstBuf, vImage_Flags(kvImageNoFlags))
                }
                guard err == kvImageNoError else { throw FFmpegError.vImageError(err) }
            case .gray:
                let dstPB = vImage.PixelBuffer<vImage.Planar8>(
                    data: base,
                    width: w,
                    height: h,
                    byteCountPerRow: w,
                    pixelFormat: vImage.Planar8.self
                )
                // BT.601 luminance: (77*R + 150*G + 29*B + 128) >> 8
                source.multiply(
                    by: (77, 150, 29, 0), divisor: 256, preBias: (0, 0, 0, 0), postBias: 128,
                    destination: dstPB)
            case .yuv420p:
                let yCount = w * h
                let uvW = w / 2
                let uvH = h / 2
                let uvCount = uvW * uvH
                var yBuf = vImage_Buffer(
                    data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var uBuf = vImage_Buffer(
                    data: base.advanced(by: yCount), height: vImagePixelCount(uvH),
                    width: vImagePixelCount(uvW), rowBytes: uvW)
                var vBuf = vImage_Buffer(
                    data: base.advanced(by: yCount + uvCount), height: vImagePixelCount(uvH),
                    width: vImagePixelCount(uvW), rowBytes: uvW)
                var info = makeARGBToYpCbCrInfo(ypCbCrType: kvImage420Yp8_Cb8_Cr8, colorMatrix: colorMatrix)
                var err = kvImageNoError
                source.withUnsafeVImageBuffer { srcBuf in
                    var mutableSrc = srcBuf
                    var permute: [UInt8] = [3, 0, 1, 2]  // RGBA -> ARGB
                    err = vImageConvert_ARGB8888To420Yp8_Cb8_Cr8(
                        &mutableSrc, &yBuf, &uBuf, &vBuf, &info, &permute, vImage_Flags(kvImageNoFlags))
                }
                guard err == kvImageNoError else { throw FFmpegError.vImageError(err) }
            case .nv12:
                let yCount = w * h
                let uvH = h / 2
                var yBuf = vImage_Buffer(
                    data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var uvBuf = vImage_Buffer(
                    data: base.advanced(by: yCount), height: vImagePixelCount(uvH),
                    width: vImagePixelCount(w / 2), rowBytes: w)
                var info = makeARGBToYpCbCrInfo(ypCbCrType: kvImage420Yp8_CbCr8, colorMatrix: colorMatrix)
                var err = kvImageNoError
                source.withUnsafeVImageBuffer { srcBuf in
                    var mutableSrc = srcBuf
                    var permute: [UInt8] = [3, 0, 1, 2]  // RGBA -> ARGB
                    err = vImageConvert_ARGB8888To420Yp8_CbCr8(
                        &mutableSrc, &yBuf, &uvBuf, &info, &permute, vImage_Flags(kvImageNoFlags))
                }
                guard err == kvImageNoError else { throw FFmpegError.vImageError(err) }
            }
        }
    }

    // MARK: - Helpers

    private static func makeYpCbCrToARGBInfo(
        ypCbCrType: vImageYpCbCrType, colorMatrix: VideoColorMatrix
    ) -> vImage_YpCbCrToARGB {
        var pixelRange = vImage_YpCbCrPixelRange(
            Yp_bias: 16,
            CbCr_bias: 128,
            YpRangeMax: 235,
            CbCrRangeMax: 240,
            YpMax: 255,
            YpMin: 0,
            CbCrMax: 255,
            CbCrMin: 0
        )
        var matrix: vImage_YpCbCrToARGBMatrix =
            switch colorMatrix {
            case .bt709:
                vImage_YpCbCrToARGBMatrix(
                    Yp: 1.16438356,
                    Cr_R: 1.79274107,
                    Cr_G: -0.53290933,
                    Cb_G: -0.21324861,
                    Cb_B: 2.11240179
                )
            case .bt601:
                vImage_YpCbCrToARGBMatrix(
                    Yp: 1.16438356,
                    Cr_R: 1.59602678,
                    Cr_G: -0.81296764,
                    Cb_G: -0.39176229,
                    Cb_B: 2.01723214
                )
            }
        var info = vImage_YpCbCrToARGB()
        vImageConvert_YpCbCrToARGB_GenerateConversion(
            &matrix,
            &pixelRange,
            &info,
            ypCbCrType,
            kvImageARGB8888,
            vImage_Flags(kvImageNoFlags)
        )
        return info
    }

    private static func makeARGBToYpCbCrInfo(
        ypCbCrType: vImageYpCbCrType, colorMatrix: VideoColorMatrix
    ) -> vImage_ARGBToYpCbCr {
        var pixelRange = vImage_YpCbCrPixelRange(
            Yp_bias: 16,
            CbCr_bias: 128,
            YpRangeMax: 235,
            CbCrRangeMax: 240,
            YpMax: 255,
            YpMin: 0,
            CbCrMax: 255,
            CbCrMin: 0
        )
        var matrix: vImage_ARGBToYpCbCrMatrix =
            switch colorMatrix {
            case .bt709: .itu_R_709_2
            case .bt601: .itu_R_601_4
            }
        var info = vImage_ARGBToYpCbCr()
        vImageConvert_ARGBToYpCbCr_GenerateConversion(
            &matrix,
            &pixelRange,
            &info,
            kvImageARGB8888,
            ypCbCrType,
            vImage_Flags(kvImageNoFlags)
        )
        return info
    }

    private static func permutation4(from src: RawPixelFormat, to dst: RawPixelFormat) -> InlineArray<
        4, UInt8
    >? {
        func indices(_ fmt: RawPixelFormat) -> InlineArray<4, UInt8>? {
            switch fmt {
            case .rgba: [0, 1, 2, 3]
            case .bgra: [2, 1, 0, 3]
            case .argb: [3, 0, 1, 2]
            case .abgr: [3, 2, 1, 0]
            default: nil
            }
        }
        guard let s = indices(src), let d = indices(dst) else { return nil }
        // Find for each output position which input index holds that RGBA component
        var out: InlineArray<4, UInt8> = [0, 1, 2, 3]
        for outPos in 0..<4 {
            let wantedComponent = d[outPos]
            for inPos in 0..<4 where s[inPos] == wantedComponent {
                out[outPos] = UInt8(inPos)
            }
        }
        return out
    }

    private static func permutation3(from src: RawPixelFormat, to dst: RawPixelFormat) -> InlineArray<
        3, UInt8
    >? {
        switch (src, dst) {
        case (.rgb24, .bgr24), (.bgr24, .rgb24): [2, 1, 0]
        case (.rgb24, .rgb24), (.bgr24, .bgr24): [0, 1, 2]
        default: nil
        }
    }

    private struct MappedInput {
        let pointer: UnsafeMutableRawPointer
        let size: Int
    }

    private static func mapRegularInputIfPossible(_ fd: FileDescriptor) throws(FFmpegError)
        -> MappedInput?
    {
        var st = stat()
        guard fstat(fd.rawValue, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let size = Int(st.st_size)
        guard size > 0 else { return nil }
        let ptr = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd.rawValue, 0)
        guard ptr != MAP_FAILED, let validPtr = ptr else { return nil }
        madvise(validPtr, size, MADV_SEQUENTIAL)
        return MappedInput(pointer: validPtr, size: size)
    }

    private static func openInputDescriptor(path: String) throws(FFmpegError) -> FileDescriptor {
        if path == "-" || path == "pipe:0" {
            return .standardInput
        }
        do {
            return try FileDescriptor.open(FilePath(path), .readOnly)
        } catch {
            throw .inputNotFound(path)
        }
    }

    private static func openOutputDescriptor(path: String, overwrite: Bool?) throws(FFmpegError)
        -> FileDescriptor
    {
        if path == "-" || path == "pipe:1" {
            return .standardOutput
        }
        let filePath = FilePath(path)
        let options: FileDescriptor.OpenOptions =
            switch overwrite {
            case true: [.create, .truncate]
            case false, nil: [.create, .exclusiveCreate]
            }
        do {
            return try FileDescriptor.open(
                filePath,
                .writeOnly,
                options: options,
                permissions: [.ownerReadWrite, .groupRead, .otherRead]
            )
        } catch let errno as Errno where errno == .fileExists {
            throw overwrite == false ? .outputCancelledExisting(path) : .outputAlreadyExists(path)
        } catch {
            throw .ioError(operation: "open output", errno: error as? Errno ?? .ioError)
        }
    }

    private static func readExact(from fd: FileDescriptor, into buffer: inout [UInt8])
        throws(FFmpegError) -> Int
    {
        var total = 0
        let count = buffer.count
        while total < count {
            let chunk: Int
            do {
                chunk = try buffer.withUnsafeMutableBytes { raw in
                    let slice = UnsafeMutableRawBufferPointer(rebasing: raw[total..<count])
                    return try fd.read(into: slice, retryOnInterrupt: true)
                }
            } catch {
                throw .ioError(operation: "read", errno: error as? Errno ?? .ioError)
            }
            if chunk == 0 { break }
            total += chunk
        }
        return total
    }

    public static func writeAll(_ bytes: RawSpan, to fd: FileDescriptor) throws {
        try bytes.withUnsafeBytes { raw in
            try writeAll(raw, to: fd)
        }
    }

    public static func writeAll(_ buffer: UnsafeRawBufferPointer, to fd: FileDescriptor)
        throws(FFmpegError)
    {
        var written = 0
        while written < buffer.count {
            let slice = UnsafeRawBufferPointer(rebasing: buffer[written..<buffer.count])
            let count: Int
            do {
                count = try fd.write(slice, retryOnInterrupt: true)
            } catch {
                throw .ioError(operation: "write", errno: error as? Errno ?? .ioError)
            }
            guard count > 0 else {
                throw .ioError(operation: "write", errno: .ioError)
            }
            written += count
        }
    }
}
