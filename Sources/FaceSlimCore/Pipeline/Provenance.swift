// Provenance.swift — 1:1 port of the AI-disclosure metadata in
// faceslim/pipeline.py.
//
// Exports declare that the media was algorithmically modified, using the IPTC
// digital source type plus an XMP packet and EXIF tags. The JPEG XMP segment is
// written by hand, because PIL cannot attach one — the Python does the same
// APP1 surgery, and this port reproduces it byte for byte.

import Foundation

public struct ProvenanceContext {
    public let tool: String
    public let editedAt: String
    public let sourceFile: String
    public let sourceMetadataPreserved: Bool
    public let disclosureWatermark: Bool
    public let digitalSourceType: String
    public let description: String

    /// Port of `_provenance_context`.
    public init(sourcePath: String? = nil,
                preserveMetadata: Bool = true,
                watermark: Bool = false,
                editedAt: String? = nil) {
        self.tool = "FaceSlim v\(Runtime.version)"
        self.editedAt = editedAt ?? Runtime.timestamp(format: "yyyy-MM-dd'T'HH:mm:ss'Z'", utc: true)
        self.sourceFile = sourcePath.map { PathUtil.basename($0) } ?? ""
        self.sourceMetadataPreserved = preserveMetadata
        self.disclosureWatermark = watermark
        self.digitalSourceType = Runtime.iptcDigitalSourceType
        self.description = "AI modified by FaceSlim face reshaping and retouch pipeline."
    }

    /// Port of `_provenance_description`.
    public var fullDescription: String {
        let watermark = disclosureWatermark ? "yes" : "no"
        let preserved = sourceMetadataPreserved ? "yes" : "no"
        return "\(description) Tool: \(tool); edited: \(editedAt); "
            + "visual watermark: \(watermark); source metadata preserved: \(preserved)."
    }
}

public enum Provenance {

    /// `xml.sax.saxutils.escape` plus the quote escaping the attributes need.
    /// saxutils.escape handles &, <, > only; the Python relies on values never
    /// containing a quote, but escaping it here is strictly safer and cannot
    /// change well-formed output.
    public static func xmlEscape(_ text: String, escapeQuotes: Bool = false) -> String {
        var result = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        if escapeQuotes {
            result = result.replacingOccurrences(of: "\"", with: "&quot;")
        }
        return result
    }

    /// Port of `build_provenance_xmp`.
    public static func buildXMP(sourcePath: String? = nil,
                                preserveMetadata: Bool = true,
                                watermark: Bool = false,
                                context: ProvenanceContext? = nil) -> Data {
        let ctx = context ?? ProvenanceContext(sourcePath: sourcePath,
                                               preserveMetadata: preserveMetadata,
                                               watermark: watermark)
        let description = ctx.fullDescription

        // Attribute order is fixed so the output is byte-reproducible.
        let attributes: [(String, String)] = [
            ("xmp:CreatorTool", ctx.tool),
            ("photoshop:Instructions", description),
            ("Iptc4xmpExt:DigitalSourceType", ctx.digitalSourceType),
            ("faceslim:Version", Runtime.version),
            ("faceslim:EditedAt", ctx.editedAt),
            ("faceslim:SourceFile", ctx.sourceFile),
            ("faceslim:SourceMetadataPreserved", ctx.sourceMetadataPreserved ? "true" : "false"),
            ("faceslim:DisclosureWatermark", ctx.disclosureWatermark ? "true" : "false")
        ]
        let attributeText = attributes
            .map { "\($0.0)=\"\(xmlEscape($0.1, escapeQuotes: true))\"" }
            .joined(separator: "\n   ")

        let packet = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
           xmlns:Iptc4xmpExt="http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
           xmlns:faceslim="https://github.com/SysAdminDoc/FaceSlim/ns/1.0/"
           \(attributeText)>
           <dc:description>
            <rdf:Alt>
             <rdf:li xml:lang="x-default">\(xmlEscape(description))</rdf:li>
            </rdf:Alt>
           </dc:description>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        return Data(packet.utf8)
    }

    /// The EXIF tags `_apply_exif_provenance` writes.
    public static let exifImageDescription = 270
    public static let exifSoftware = 305
    public static let exifUserComment = 37510

    /// Port of `_apply_exif_provenance`.
    public static func exifTags(context: ProvenanceContext) -> [Int: String] {
        return [
            exifImageDescription: context.fullDescription,
            exifSoftware: context.tool,
            // The Python writes b"ASCII\0\0\0" + desc; the codec re-adds the
            // UserComment character-code prefix, so the value is stored plain.
            exifUserComment: context.fullDescription
        ]
    }

    /// The PNG text chunks the Python adds.
    public static func pngTextChunks(context: ProvenanceContext, xmp: Data) -> [String: String] {
        return [
            "XML:com.adobe.xmp": String(decoding: xmp, as: UTF8.self),
            "Software": context.tool,
            "Description": context.fullDescription,
            "IPTC:DigitalSourceType": context.digitalSourceType,
            "FaceSlim:SourceMetadataPreserved": context.sourceMetadataPreserved ? "true" : "false",
            "FaceSlim:DisclosureWatermark": context.disclosureWatermark ? "true" : "false"
        ]
    }

    // MARK: - JPEG APP1 XMP

    static let jpegXMPHeader = Data("http://ns.adobe.com/xap/1.0/\u{0}".utf8)

    /// Port of `_jpeg_without_existing_xmp` — strips any APP1 segment whose
    /// payload starts with the XMP header, leaving everything else intact.
    public static func jpegWithoutExistingXMP(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return data }

        var out: [UInt8] = [bytes[0], bytes[1]]
        var index = 2
        let header = [UInt8](jpegXMPHeader)

        while index < bytes.count {
            if bytes[index] != 0xFF || index + 4 > bytes.count {
                out.append(contentsOf: bytes[index...])
                break
            }
            // Start of scan: everything after is entropy-coded data.
            if bytes[index + 1] == 0xDA {
                out.append(contentsOf: bytes[index...])
                break
            }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let end = index + 2 + length
            if end > bytes.count {
                out.append(contentsOf: bytes[index...])
                break
            }
            let payloadStart = index + 4
            let isXMP = bytes[index + 1] == 0xE1
                && payloadStart + header.count <= end
                && Array(bytes[payloadStart..<(payloadStart + header.count)]) == header
            if isXMP {
                index = end
                continue
            }
            out.append(contentsOf: bytes[index..<end])
            index = end
        }
        return Data(out)
    }

    /// Port of `_write_jpeg_xmp`.
    ///
    /// Returns the rewritten file bytes, or nil when the packet cannot fit in a
    /// single APP1 segment — in which case the Python silently writes nothing.
    public static func jpegInsertingXMP(_ data: Data, xmp: Data) -> Data? {
        var payload = jpegXMPHeader
        payload.append(xmp)
        if payload.count + 2 > 65535 { return nil }

        let stripped = jpegWithoutExistingXMP(data)
        let bytes = [UInt8](stripped)
        guard bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }

        let segmentLength = payload.count + 2
        var segment: [UInt8] = [0xFF, 0xE1,
                                UInt8((segmentLength >> 8) & 0xFF),
                                UInt8(segmentLength & 0xFF)]
        segment.append(contentsOf: [UInt8](payload))

        var out: [UInt8] = [bytes[0], bytes[1]]
        out.append(contentsOf: segment)
        out.append(contentsOf: bytes[2...])
        return Data(out)
    }

    // MARK: - Save

    public enum SaveError: Error, CustomStringConvertible {
        case noCodec
        case writeFailed(String)

        public var description: String {
            switch self {
            case .noCodec:
                return "No image codec is registered (call FaceSlimAppleKit.install())"
            case .writeFailed(let message):
                return message
            }
        }
    }

    /// Port of `save_rgb_image`. Returns the path actually written, which gains
    /// a `.png` extension when the caller supplied none.
    @discardableResult
    public static func saveRGBImage(outputPath: String,
                                    image: Image,
                                    sourcePath: String? = nil,
                                    preserveMetadata: Bool = true,
                                    watermark: Bool = false) throws -> String {
        guard let codec = Platform.imageCodec else { throw SaveError.noCodec }

        var path = outputPath
        var ext = PathUtil.ext(path)
        if ext.isEmpty {
            path += ".png"
            ext = ".png"
        }

        let context = ProvenanceContext(sourcePath: sourcePath,
                                        preserveMetadata: preserveMetadata,
                                        watermark: watermark)
        let xmp = buildXMP(context: context)

        var metadata = ImageMetadata()
        if preserveMetadata, let sourcePath = sourcePath, PathUtil.exists(sourcePath),
           let source = codec.readMetadata(path: sourcePath) {
            metadata = source
        }

        if ext == ".png" {
            // Source text chunks first, so provenance wins on a key clash.
            for (key, value) in pngTextChunks(context: context, xmp: xmp) {
                metadata.pngText[key] = value
            }
        }
        if [".jpg", ".jpeg", ".tif", ".tiff", ".webp"].contains(ext) {
            for (tag, value) in exifTags(context: context) {
                metadata.exif[tag] = value
            }
        }

        let request = ImageWriteRequest(path: path,
                                        image: image,
                                        metadata: metadata,
                                        xmpPacket: xmp)
        if let failure = codec.write(request) {
            throw SaveError.writeFailed(failure)
        }

        // PIL cannot write JPEG XMP, so the Python appends the APP1 segment
        // after saving. Same here.
        if ext == ".jpg" || ext == ".jpeg" {
            let url = URL(fileURLWithPath: path)
            if let existing = try? Data(contentsOf: url),
               let rewritten = jpegInsertingXMP(existing, xmp: xmp) {
                try? rewritten.write(to: url)
            }
        }
        return path
    }
}
