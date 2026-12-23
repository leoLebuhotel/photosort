// What Apple's Vision engine sees in a picture: featureprint, topics, faces, text, aesthetic score.
import Foundation
import Vision

/// Apple's Vision engine, on one picture.
enum ImageAnalyzer {
    /// Side of the analyzed picture. Below roughly 1,000 pixels, featureprints can no longer be compared.
    static let maxSide: CGFloat = 1600

    static func analyze(_ im: CGImage, readsText: Bool = true) -> (Measures, [Float])? {
        let h = VNImageRequestHandler(cgImage: im, options: [:])
        let fp = VNGenerateImageFeaturePrintRequest(), cls = VNClassifyImageRequest(), fr = VNDetectFaceCaptureQualityRequest(), bar = VNDetectBarcodesRequest()
        fp.revision = VNGenerateImageFeaturePrintRequestRevision2
        fp.imageCropAndScaleOption = .scaleFill
        guard (try? h.perform([fp])) != nil, let o = fp.results?.first as? VNFeaturePrintObservation, o.elementCount == Grouping.dimension, o.elementType == .float else { return nil }
        let v = o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var m = Measures()
        try? h.perform([cls])
        for x in cls.results ?? [] where x.confidence > 0.15 { m.topics[x.identifier] = (Double(x.confidence) * 1000).rounded() / 1000 }
        try? h.perform([fr])
        m.faces = (fr.results ?? []).map { let b = $0.boundingBox; return FaceBox(x: b.midX, y: b.midY, w: b.width, h: b.height, quality: Double($0.faceCaptureQuality ?? 0)) }
        try? h.perform([bar])
        m.barcodes = bar.results?.count ?? 0
        if readsText {
            let txt = VNRecognizeTextRequest()
            txt.recognitionLanguages = ["fr-FR", "en-US"]
            try? h.perform([txt])
            let lines = (txt.results ?? []).compactMap { $0.topCandidates(1).first }
            m.letters = lines.map(\.string).joined(separator: " ").count
            let letterCount = lines.reduce(0) { $0 + $1.string.count }
            m.textConfidence = letterCount == 0 ? 0 : (lines.reduce(0) { $0 + Double($1.confidence) * Double($1.string.count) } / Double(letterCount) * 100).rounded() / 100
        }
        if #available(macOS 15, *) {
            let e = VNCalculateImageAestheticsScoresRequest()
            try? h.perform([e])
            if let x = e.results?.first { m.aesthetics = Double(x.overallScore); m.isUtility = x.isUtility }
        }
        if let g = GrayImage(im, maxSide: 1024) { m.sharpness = g.sharpness; m.light = Double(g.mean) / 255; m.contrast = Double(g.standardDeviation) / 255 }
        return (m, v)
    }
}
