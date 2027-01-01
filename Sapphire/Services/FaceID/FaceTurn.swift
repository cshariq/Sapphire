import CoreGraphics
import Foundation
import Vision

struct FaceTurn: Equatable {
    var precise: Double?
    var outline: Double?
    var coarse: Double

    private enum Limit {
        static let precise = 0.17
        static let outline = 0.24
        static let coarse = 0.5
        static let center = 0.35
    }

    init(precise: Double? = nil, outline: Double? = nil, coarse: Double = 0) {
        self.precise = precise
        self.outline = outline
        self.coarse = coarse
    }

    var isCentered: Bool {
        abs(coarse) < Limit.coarse && abs(precise ?? 0) < Limit.center
    }

    var isLeft: Bool { mirrored.isRight }

    var isRight: Bool {
        (precise ?? 0) > Limit.precise || (outline ?? 0) > Limit.outline || coarse > Limit.coarse
    }

    var mirrored: FaceTurn {
        FaceTurn(precise: precise.map { -$0 }, outline: outline.map { -$0 }, coarse: -coarse)
    }

    func relative(to rest: FaceTurn) -> FaceTurn {
        FaceTurn(
            precise: precise.map { $0 - (rest.precise ?? 0) },
            outline: outline.map { $0 - (rest.outline ?? 0) },
            coarse: coarse
        )
    }

    static func average(_ turns: [FaceTurn]) -> FaceTurn {
        func mean(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        return FaceTurn(precise: mean(turns.compactMap(\.precise)), outline: mean(turns.compactMap(\.outline)))
    }

    static func outline(nose: [CGPoint], contour: [CGPoint]) -> Double? {
        guard !nose.isEmpty,
              let left = contour.map(\.x).min(),
              let right = contour.map(\.x).max(),
              right - left > 0.01 else { return nil }
        let noseX = nose.reduce(0) { $0 + $1.x } / CGFloat(nose.count)
        return Double((noseX - (left + right) / 2) / (right - left)) * 2.2
    }
}

final class FaceTurnReader {
    private let request: VNDetectFaceRectanglesRequest = {
        let request = VNDetectFaceRectanglesRequest()
        request.revision = VNDetectFaceRectanglesRequestRevision3
        return request
    }()

    func turn(of face: VNFaceObservation, in pixelBuffer: CVPixelBuffer, isMirrored: Bool) -> FaceTurn {
        let turn = FaceTurn(
            precise: preciseYaw(near: face.boundingBox, in: pixelBuffer),
            outline: face.landmarks.flatMap { landmarks in
                guard let nose = landmarks.nose, let contour = landmarks.faceContour else { return nil }
                return FaceTurn.outline(nose: nose.normalizedPoints, contour: contour.normalizedPoints)
            },
            coarse: face.yaw?.doubleValue ?? 0
        )
        return isMirrored ? turn : turn.mirrored
    }

    private func preciseYaw(near box: CGRect, in pixelBuffer: CVPixelBuffer) -> Double? {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? handler.perform([request])
        let center = CGPoint(x: box.midX, y: box.midY)
        return request.results?.first { $0.boundingBox.contains(center) }?.yaw?.doubleValue
    }
}

enum FaceSharpness {
    static let enrollment: Float = 5.5
    static let unlock: Float = 3.5
    static let patience: TimeInterval = 1.5

    static func enrollmentThreshold(waited: TimeInterval) -> Float {
        waited < patience ? enrollment : unlock
    }
}

enum FaceSample {
    case embedding([Float])
    case blurry
    case unavailable
}
