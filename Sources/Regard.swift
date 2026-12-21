// Ce que le moteur Vision d'Apple voit dans une image : empreinte, sujets, visages, texte, note esthétique.
import Foundation
import Vision

/// Le moteur Vision d'Apple, sur une image.
enum Regard {
    /// Côté de l'image analysée. En dessous de 1 000 pixels environ, les empreintes ne sont plus comparables.
    static let cote: CGFloat = 1600

    static func analyser(_ im: CGImage, texte: Bool = true) -> (Mesures, [Float])? {
        let h = VNImageRequestHandler(cgImage: im, options: [:])
        let fp = VNGenerateImageFeaturePrintRequest(), cls = VNClassifyImageRequest(), fr = VNDetectFaceCaptureQualityRequest(), bar = VNDetectBarcodesRequest()
        fp.revision = VNGenerateImageFeaturePrintRequestRevision2
        fp.imageCropAndScaleOption = .scaleFill
        guard (try? h.perform([fp])) != nil, let o = fp.results?.first as? VNFeaturePrintObservation, o.elementCount == Regroupement.dimension, o.elementType == .float else { return nil }
        let v = o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var m = Mesures()
        try? h.perform([cls])
        for x in cls.results ?? [] where x.confidence > 0.15 { m.s[x.identifier] = (Double(x.confidence) * 1000).rounded() / 1000 }
        try? h.perform([fr])
        m.v = (fr.results ?? []).map { let b = $0.boundingBox; return Visage(x: b.midX, y: b.midY, l: b.width, h: b.height, q: Double($0.faceCaptureQuality ?? 0)) }
        try? h.perform([bar])
        m.b = bar.results?.count ?? 0
        if texte {
            let txt = VNRecognizeTextRequest()
            txt.recognitionLanguages = ["fr-FR", "en-US"]
            try? h.perform([txt])
            let lignes = (txt.results ?? []).compactMap { $0.topCandidates(1).first }
            m.t = lignes.map(\.string).joined(separator: " ").count
            let lettres = lignes.reduce(0) { $0 + $1.string.count }
            m.f = lettres == 0 ? 0 : (lignes.reduce(0) { $0 + Double($1.confidence) * Double($1.string.count) } / Double(lettres) * 100).rounded() / 100
        }
        if #available(macOS 15, *) {
            let e = VNCalculateImageAestheticsScoresRequest()
            try? h.perform([e])
            if let x = e.results?.first { m.e = Double(x.overallScore); m.u = x.isUtility }
        }
        if let g = Gris(im, cote: 1024) { m.n = g.nettete; m.l = Double(g.moyenne) / 255; m.c = Double(g.ecartType) / 255 }
        return (m, v)
    }
}
