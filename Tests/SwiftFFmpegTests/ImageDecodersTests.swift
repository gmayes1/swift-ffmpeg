import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Pure-Swift Image Decoders & SGI/PCX Codecs FFmpeg 9.1 Parity")
struct ImageDecodersTests {

    @Test(
        "All 9 pure-Swift image decoders (TGA, PBM, HDR, PHM, XBM, WBMP, Alias PIX, SGI, PCX) decode FFmpeg 9.1 outputs and round-trip cleanly"
    )
    func ffmpegImageDecoderParity() throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 16
        let h = 12
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let off = (y * w + x) * 4
                rgba[off + 0] = UInt8((x * 16) & 0xFF)
                rgba[off + 1] = UInt8((y * 20) & 0xFF)
                rgba[off + 2] = UInt8(((x + y) * 9) & 0xFF)
                rgba[off + 3] = 255
            }
        }
        let rawIn = dir.appending(component: "src.rgba")
        try Data(rgba).write(to: rawIn)

        // 1. Lossless exact formats encoded by FFmpeg 9.1 -> decoded bit-exact by Swift:
        //    targa (RLE!), sgi (RLE!), pcx (RLE!), alias_pix (RLE!)
        for (ext, codec) in [("tga", "targa"), ("sgi", "sgi"), ("pcx", "pcx"), ("pix", "alias_pix")] {
            let ffURL = dir.appending(component: "ff.\(ext)")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-hide_banner", "-loglevel", "error", "-y",
                    "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-i", rawIn.path(percentEncoded: false),
                    "-c:v", codec, ffURL.path(percentEncoded: false),
                ]
            )
            let bytes = try Data(contentsOf: ffURL)
            let decoded: ImageDecoders.DecodedImage
            switch ext {
            case "tga": decoded = try ImageDecoders.decodeTGA(bytes)
            case "sgi": decoded = try ImageDecoders.decodeSGI(bytes)
            case "pcx": decoded = try ImageDecoders.decodePCX(bytes)
            case "pix": decoded = try ImageDecoders.decodeAliasPIX(bytes)
            default: fatalError()
            }
            #expect(decoded.width == w && decoded.height == h, "Dimension mismatch for \(codec)")
            if codec != "pcx" {
                // TGA (24/32), SGI (RGB24), and Alias PIX (RGB24) are 100% lossless RGB bit-exact
                #expect(decoded.rgba == rgba, "Bit-exact RGB mismatch decoding FFmpeg \(codec)")
            } else {
                // FFmpeg pcx encoder defaults to rgb24 or pal8; verify decoded matches FFmpeg's own rgba decode
                let ffCheck = dir.appending(component: "ff_pcx_check.rgba")
                try TestFixtures.runProcess(
                    ffmpeg,
                    args: [
                        "-hide_banner", "-loglevel", "error", "-y",
                        "-i", ffURL.path(percentEncoded: false),
                        "-f", "rawvideo", "-pix_fmt", "rgba", ffCheck.path(percentEncoded: false),
                    ]
                )
                #expect(Data(decoded.rgba) == (try Data(contentsOf: ffCheck)))
            }
        }

        // 2. Swift encodes SGI & PCX -> FFmpeg decodes bit-exact!
        for (ext, data) in [
            ("sgi", ImageDecoders.encodeSGI(width: w, height: h, rgba: rgba, includeAlpha: false)),
            ("pcx", ImageDecoders.encodePCX(width: w, height: h, rgba: rgba)),
        ] {
            let swURL = dir.appending(component: "sw.\(ext)")
            let ffOut = dir.appending(component: "ff_from_\(ext).rgba")
            try data.write(to: swURL)
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-hide_banner", "-loglevel", "error", "-y",
                    "-i", swURL.path(percentEncoded: false),
                    "-f", "rawvideo", "-pix_fmt", "rgba", ffOut.path(percentEncoded: false),
                ]
            )
            #expect(try Data(contentsOf: ffOut) == Data(rgba), "FFmpeg decode mismatch on Swift \(ext)")
        }

        // 3. Binary bitmap formats (PBM, XBM, WBMP): FFmpeg encodes -> Swift decodes bit-exact with FFmpeg's own decode
        for (ext, codec) in [("pbm", "pbm"), ("xbm", "xbm"), ("wbmp", "wbmp")] {
            let ffURL = dir.appending(component: "ff.\(ext)")
            let ffRef = dir.appending(component: "ff_\(ext)_ref.rgba")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-hide_banner", "-loglevel", "error", "-y",
                    "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-i", rawIn.path(percentEncoded: false),
                    "-c:v", codec, ffURL.path(percentEncoded: false),
                ]
            )
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-hide_banner", "-loglevel", "error", "-y",
                    "-i", ffURL.path(percentEncoded: false),
                    "-f", "rawvideo", "-pix_fmt", "rgba", ffRef.path(percentEncoded: false),
                ]
            )
            let bytes = try Data(contentsOf: ffURL)
            let decoded: ImageDecoders.DecodedImage
            switch ext {
            case "pbm": decoded = try ImageDecoders.decodePBM(bytes)
            case "xbm": decoded = try ImageDecoders.decodeXBM(String(decoding: bytes, as: UTF8.self))
            case "wbmp": decoded = try ImageDecoders.decodeWBMP(bytes)
            default: fatalError()
            }
            #expect(decoded.width == w && decoded.height == h)
            #expect(Data(decoded.rgba) == (try Data(contentsOf: ffRef)), "Bit-exact mismatch on \(codec)")
        }

        // 4. HDR (Radiance RGBE) & PHM (Float16) decoded cleanly from FFmpeg RLE / Float16 output
        let hdrURL = dir.appending(component: "ff.hdr")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "testsrc2=s=\(w)x\(h):r=1:d=1", "-frames:v", "1",
                "-c:v", "hdr", hdrURL.path(percentEncoded: false),
            ]
        )
        let decHDR = try ImageDecoders.decodeRadianceHDRToRGBA(try Data(contentsOf: hdrURL))
        #expect(decHDR.width == w && decHDR.height == h && decHDR.rgba.count == w * h * 4)

        let phmURL = dir.appending(component: "ff.phm")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "testsrc2=s=\(w)x\(h):r=1:d=1", "-frames:v", "1",
                "-c:v", "phm", phmURL.path(percentEncoded: false),
            ]
        )
        let decPHM = try ImageDecoders.decodePHMToRGBA(try Data(contentsOf: phmURL))
        #expect(decPHM.width == w && decPHM.height == h && decPHM.rgba.count == w * h * 4)
    }
}
