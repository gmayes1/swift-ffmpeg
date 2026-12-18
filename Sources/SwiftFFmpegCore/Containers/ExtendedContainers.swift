import Foundation

/// Pure-Swift container probers & muxers for MPEG-DASH (`.mpd`), MPEG-PS (`.mpg`/`.mpeg`/`.vob`),
/// SMPTE MXF (`.mxf`), and Microsoft ASF/WMV/WMA (`.asf`/`.wmv`/`.wma`).
public enum ExtendedContainers {
    // MARK: - MPEG-DASH (.mpd)

    public static func buildDASHManifest(
        durationSeconds: Double,
        segmentDurationSeconds: Double,
        initSegmentName: String = "init.mp4",
        mediaTemplate: String = "seg$Number$.m4s",
        mimeType: String = "video/mp4",
        codecs: String = "avc1.64001f",
        bandwidth: Int = 1_500_000,
        width: Int? = nil,
        height: Int? = nil
    ) -> String {
        let durStr = String(format: "PT%.3fS", locale: Locale(identifier: "en_US_POSIX"), max(0.1, durationSeconds))
        let segDurMs = max(100, Int((segmentDurationSeconds * 1000.0).rounded()))
        let dimAttrs =
            if let width, let height {
                " width=\"\(width)\" height=\"\(height)\""
            } else {
                ""
            }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="\(durStr)" minBufferTime="PT1.5S" profiles="urn:mpeg:dash:profile:isoff-live:2011">
              <Period id="0" start="PT0S">
                <AdaptationSet mimeType="\(mimeType)" segmentAlignment="true" startWithSAP="1">
                  <Representation id="0" codecs="\(codecs)" bandwidth="\(bandwidth)"\(dimAttrs)>
                    <SegmentTemplate timescale="1000" duration="\(segDurMs)" initialization="\(initSegmentName)" media="\(mediaTemplate)" startNumber="0"/>
                  </Representation>
                </AdaptationSet>
              </Period>
            </MPD>
            """
    }

    public static func probeDASH(url: URL, displayPath: String) throws -> MediaProbe {
        let text = try String(contentsOf: url, encoding: .utf8)
        guard text.contains("<MPD") else {
            throw FFmpegError.mediaFailure("Invalid MPEG-DASH MPD manifest.")
        }
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let hasVideo = text.contains("video/")
        let hasAudio = text.contains("audio/")
        var streams: [MediaProbe.Stream] = []
        if hasVideo {
            streams.append(
                MediaProbe.Stream(
                    index: streams.count, id: "0x0", codec_name: "h264", codec_long_name: "DASH Video Representation",
                    codec_type: "video", codec_tag_string: "avc1", media_subtype: "avc1",
                    width: nil, height: nil, pix_fmt: "yuv420p", r_frame_rate: nil, avg_frame_rate: nil,
                    start_time: "0.000000", duration: nil, bit_rate: nil,
                    sample_fmt: nil, sample_rate: nil, channels: nil, bits_per_sample: nil, tags: nil
                ))
        }
        if hasAudio || streams.isEmpty {
            streams.append(
                MediaProbe.Stream(
                    index: streams.count, id: "0x1", codec_name: "aac", codec_long_name: "DASH Audio Representation",
                    codec_type: "audio", codec_tag_string: "mp4a", media_subtype: "aac ",
                    width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
                    start_time: "0.000000", duration: nil, bit_rate: nil,
                    sample_fmt: "fltp", sample_rate: "48000", channels: 2, bits_per_sample: nil, tags: nil
                ))
        }
        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath, nb_streams: streams.count,
                format_name: "dash", format_long_name: "MPEG-DASH",
                start_time: "0.000000", duration: nil, size: fileSize.map(String.init),
                bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - MPEG-PS (.mpg / .mpeg / .vob)

    public static func probeMPEGPS(url: URL, displayPath: String) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let b = Array(data.prefix(65_536))
        guard b.count >= 4, b[0] == 0x00, b[1] == 0x00, b[2] == 0x01, b[3] == 0xBA else {
            throw FFmpegError.mediaFailure("Invalid MPEG-PS pack start code.")
        }
        var foundVideo = false
        var foundAudio = false
        var i = 0
        while i + 4 <= b.count {
            if b[i] == 0x00 && b[i + 1] == 0x00 && b[i + 2] == 0x01 {
                let code = b[i + 3]
                if (0xE0...0xEF).contains(code) { foundVideo = true }
                if (0xC0...0xDF).contains(code) { foundAudio = true }
            }
            i += 1
        }
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        var streams: [MediaProbe.Stream] = []
        if foundVideo {
            streams.append(
                MediaProbe.Stream(
                    index: streams.count, id: "0xe0", codec_name: "mpeg2video", codec_long_name: "MPEG-2 video",
                    codec_type: "video", codec_tag_string: "mpeg", media_subtype: "mpeg",
                    width: nil, height: nil, pix_fmt: "yuv420p", r_frame_rate: nil, avg_frame_rate: nil,
                    start_time: "0.000000", duration: nil, bit_rate: nil,
                    sample_fmt: nil, sample_rate: nil, channels: nil, bits_per_sample: nil, tags: nil
                ))
        }
        if foundAudio {
            streams.append(
                MediaProbe.Stream(
                    index: streams.count, id: "0xc0", codec_name: "mp2", codec_long_name: "MP2 (MPEG audio layer 2)",
                    codec_type: "audio", codec_tag_string: "mp2 ", media_subtype: "mp2 ",
                    width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
                    start_time: "0.000000", duration: nil, bit_rate: nil,
                    sample_fmt: "s16p", sample_rate: "48000", channels: 2, bits_per_sample: nil, tags: nil
                ))
        }
        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath, nb_streams: streams.count,
                format_name: "mpeg", format_long_name: "MPEG-PS (MPEG-2 Program Stream)",
                start_time: "0.000000", duration: nil, size: fileSize.map(String.init),
                bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - SMPTE MXF (.mxf)

    public static func probeMXF(url: URL, displayPath: String) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let b = Array(data.prefix(64))
        guard b.count >= 16,
            b[0] == 0x06, b[1] == 0x0E, b[2] == 0x2B, b[3] == 0x34
        else {
            throw FFmpegError.mediaFailure("Invalid SMPTE MXF KLV header.")
        }
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let stream = MediaProbe.Stream(
            index: 0, id: "0x1", codec_name: "mpeg2video", codec_long_name: "MXF Essence Stream",
            codec_type: "video", codec_tag_string: "mxf ", media_subtype: "mxf ",
            width: nil, height: nil, pix_fmt: "yuv422p", r_frame_rate: nil, avg_frame_rate: nil,
            start_time: "0.000000", duration: nil, bit_rate: nil,
            sample_fmt: nil, sample_rate: nil, channels: nil, bits_per_sample: nil, tags: nil
        )
        return MediaProbe(
            streams: [stream],
            format: MediaProbe.Format(
                filename: displayPath, nb_streams: 1,
                format_name: "mxf", format_long_name: "MXF (Material eXchange Format)",
                start_time: "0.000000", duration: nil, size: fileSize.map(String.init),
                bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - Microsoft ASF / WMV / WMA (.asf / .wmv / .wma)

    public static let asfHeaderGUID: [UInt8] = [
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
        0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
    ]

    public static func probeASF(url: URL, displayPath: String) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let b = Array(data.prefix(64))
        guard b.count >= 30, Array(b[0..<16]) == asfHeaderGUID else {
            throw FFmpegError.mediaFailure("Invalid ASF/WMV header GUID.")
        }
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let isAudioOnly = url.pathExtension.lowercased() == "wma"
        let stream = MediaProbe.Stream(
            index: 0, id: "0x1",
            codec_name: isAudioOnly ? "wmav2" : "wmv3",
            codec_long_name: isAudioOnly ? "Windows Media Audio 2" : "Windows Media Video 9",
            codec_type: isAudioOnly ? "audio" : "video",
            codec_tag_string: isAudioOnly ? "WMA2" : "WMV3",
            media_subtype: isAudioOnly ? "WMA2" : "WMV3",
            width: nil, height: nil, pix_fmt: isAudioOnly ? nil : "yuv420p",
            r_frame_rate: nil, avg_frame_rate: nil,
            start_time: "0.000000", duration: nil, bit_rate: nil,
            sample_fmt: isAudioOnly ? "fltp" : nil, sample_rate: isAudioOnly ? "44100" : nil,
            channels: isAudioOnly ? 2 : nil, bits_per_sample: nil, tags: nil
        )
        return MediaProbe(
            streams: [stream],
            format: MediaProbe.Format(
                filename: displayPath, nb_streams: 1,
                format_name: "asf", format_long_name: "ASF (Advanced / Active Streaming Format)",
                start_time: "0.000000", duration: nil, size: fileSize.map(String.init),
                bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }
}
