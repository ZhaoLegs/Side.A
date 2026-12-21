import SwiftUI
import QuartzCore
import simd

extension EnvironmentValues {
    /// Rotation around the two in-plane axes in radians. Only the optical surfaces observe motion.
    @Entry var caseLightTilt: CGSize = .zero
}

/// Six planes and the internal hinge share the same local coordinates in every layout.
/// Only the camera and the on-screen pose vary. The source art stays at its native size.
struct JewelCaseModel {
    let width: CGFloat
    let height: CGFloat
    let depth: CGFloat
    private let transform: CATransform3D
    private let sight: SIMD3<Float>
    private let inverseDistance: Float

    init(width: CGFloat, rotation: simd_quatf, center: CGPoint, scale: CGFloat = 1,
         perspective: CGFloat, alignFront: Bool = false) {
        self.width = width
        let k = width / JewelCase.caseWidth
        height = JewelCase.caseHeight * k
        depth = JewelCase.caseDepth * k
        let q = simd_normalize(rotation)
        let axes = simd_float3x3(q)
        var m = CATransform3DIdentity
        m.m11 = CGFloat(axes.columns.0.x); m.m12 = CGFloat(axes.columns.0.y); m.m13 = CGFloat(axes.columns.0.z)
        m.m21 = CGFloat(axes.columns.1.x); m.m22 = CGFloat(axes.columns.1.y); m.m23 = CGFloat(axes.columns.1.z)
        m.m31 = CGFloat(axes.columns.2.x); m.m32 = CGFloat(axes.columns.2.y); m.m33 = CGFloat(axes.columns.2.z)
        m = CATransform3DConcat(m, CATransform3DMakeScale(scale, scale, scale))
        let recess = alignFront ? depth * scale / 2 : 0
        m.m43 = -recess
        var lens = CATransform3DIdentity
        lens.m34 = -perspective
        transform = CATransform3DConcat(CATransform3DConcat(m, lens),
                                        CATransform3DMakeTranslation(center.x, center.y, 0))
        sight = q.inverse.act(SIMD3(0, 0, 1))
        inverseDistance = Float(scale * perspective / (1 + recess * perspective))
    }

    init(detail turn: JewelCaseTurn) {
        let midpoint = DS.sleeve / 2
        self.init(width: JewelCase.detailCaseRect.width,
                  rotation: simd_quatf(angle: Float(turn.degrees * .pi / 180), axis: SIMD3(0, 1, 0)),
                  center: CGPoint(x: midpoint, y: midpoint), perspective: 1 / JewelCaseTurn.camera,
                  alignFront: true)
    }

    func visible(_ face: JewelCaseOrbit.Face) -> Bool {
        let axis: Float
        let extent: CGFloat
        switch face {
        case .face, .back: axis = face == .face ? sight.z : -sight.z; extent = depth
        case .left, .right: axis = face == .right ? sight.x : -sight.x; extent = width
        case .top, .bottom: axis = face == .bottom ? sight.y : -sight.y; extent = height
        }
        return axis > Float(extent / 2) * inverseDistance + 0.00001
    }

    /// Test the visible shell, including the narrow edges of a turned case.
    func contains(_ point: CGPoint) -> Bool {
        for face in JewelCaseOrbit.Face.allCases where visible(face) {
            let size: CGSize
            switch face {
            case .face, .back: size = CGSize(width: width, height: height)
            case .left, .right: size = CGSize(width: depth, height: height)
            case .top, .bottom: size = CGSize(width: width, height: depth)
            }
            let local = point.applying(ProjectionTransform(plane(face)).inverted())
            if CGRect(origin: .zero, size: size).contains(local) { return true }
        }
        return false
    }

    func plane(_ face: JewelCaseOrbit.Face) -> CATransform3D {
        let local: CATransform3D
        let x = width / 2, y = height / 2, z = depth / 2
        switch face {
        case .face:
            local = CATransform3DMakeTranslation(-x, -y, z)
        case .back:
            local = CATransform3DConcat(CATransform3DMakeRotation(.pi, 0, 1, 0),
                                         CATransform3DMakeTranslation(x, -y, -z))
        case .left, .right:
            let sign: CGFloat = face == .left ? -1 : 1
            local = CATransform3DConcat(CATransform3DMakeRotation(sign * .pi / 2, 0, 1, 0),
                                         CATransform3DMakeTranslation(sign * x, -y, sign * z))
        case .top, .bottom:
            let sign: CGFloat = face == .top ? -1 : 1
            local = CATransform3DConcat(CATransform3DMakeRotation(-sign * .pi / 2, 1, 0, 0),
                                         CATransform3DMakeTranslation(-x, sign * y, sign * z))
        }
        return CATransform3DConcat(local, transform)
    }

    var hinge: CATransform3D {
        CATransform3DConcat(CATransform3DMakeTranslation(-width / 2, -height / 2, 0), transform)
    }
}

struct JewelCaseHinge: View {
    let width: CGFloat

    var body: some View {
        let k = width / JewelCase.caseWidth
        let rect = JewelCase.spineRect
        Image(uiImage: JewelCaseArt.crateHinge).resizable()
            .frame(width: rect.width * k, height: rect.height * k)
            .position(x: rect.midX * k, y: rect.midY * k)
            .frame(width: width, height: JewelCase.caseHeight * k)
    }
}

/// The cover stays mounted as the case turns. Hidden edges have no view cost,
/// and the caller can defer track data until the first turn.
struct JewelCaseShell<Front: View, Rear: View, Spine: View>: View {
    let model: JewelCaseModel
    var opened = false
    @ViewBuilder var front: () -> Front
    @ViewBuilder var rear: () -> Rear
    @ViewBuilder var spine: () -> Spine

    var body: some View {
        let w = model.width, h = model.height, d = model.depth
        ZStack(alignment: .topLeading) {
            if !opened {
                JewelCaseHinge(width: w)
                    .projectionEffect(ProjectionTransform(model.hinge))
                    .transition(.identity)
            }
            front()
                .frame(width: w, height: h)
                .projectionEffect(ProjectionTransform(model.plane(.face)))
                .opacity(model.visible(.face) ? 1 : 0)
            rear()
                .frame(width: w, height: h)
                .projectionEffect(ProjectionTransform(model.plane(.back)))
                .opacity(model.visible(.back) ? 1 : 0)
            if model.visible(.left) {
                spine().frame(width: d, height: h)
                    .projectionEffect(ProjectionTransform(model.plane(.left)))
                    .transition(.identity)
            }
            if model.visible(.right) {
                CaseEdgeStyle.side.frame(width: d, height: h)
                    .projectionEffect(ProjectionTransform(model.plane(.right)))
                    .transition(.identity)
            }
            if model.visible(.top) {
                CaseEdgeStyle.horizontal.frame(width: w, height: d)
                    .projectionEffect(ProjectionTransform(model.plane(.top)))
                    .transition(.identity)
            }
            if model.visible(.bottom) {
                CaseEdgeStyle.horizontal.frame(width: w, height: d)
                    .projectionEffect(ProjectionTransform(model.plane(.bottom)))
                    .transition(.identity)
            }
        }
        .frame(width: 0, height: 0, alignment: .topLeading)
    }
}

/// A closed case turns about the centre of its thickness. The two outward-facing
/// planes and the exposed spine share the same pinhole camera, including at 90°.
struct JewelCaseTurn {
    let degrees: Double
    init(degrees: Double) { self.degrees = degrees }
    static var camera: CGFloat { DS.sleeve / 0.55 }
    private var halfDepth: CGFloat { JewelCase.caseDepth * JewelCase.detailK / 2 }
    var rear: Bool { degrees > 90 }
    var yaw: CGFloat { CGFloat(degrees - (rear ? 180 : 0)) * .pi / 180 }
    // Lens position in the visible face's local X/Z plane, measured in mm.
    private var distance: CGFloat { (Self.camera + halfDepth) / JewelCase.detailK }
    var eyeX: CGFloat { -distance * sin(yaw) }
    var eyeZ: CGFloat { distance * cos(yaw) - JewelCase.caseDepth / 2 }
    var showsFace: Bool { eyeZ > 0 }
    var recess: CGFloat { JewelCase.caseDepth - JewelCase.dataDepth }
    var trayParallax: CGFloat { recess / (max(0, eyeZ) + recess) }

    private func projected(_ local: CATransform3D, yaw: CGFloat) -> ProjectionTransform {
        let center = DS.sleeve / 2
        var m = CATransform3DConcat(local, CATransform3DMakeRotation(yaw, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(0, 0, -halfDepth))
        var lens = CATransform3DIdentity
        lens.m34 = -1 / Self.camera
        m = CATransform3DConcat(m, lens)
        return ProjectionTransform(CATransform3DConcat(m, CATransform3DMakeTranslation(center, center, 0)))
    }

    var face: ProjectionTransform {
        let center = DS.sleeve / 2
        return projected(CATransform3DMakeTranslation(-center, -center, halfDepth), yaw: yaw)
    }

    var spine: ProjectionTransform {
        let size = JewelCase.detailCaseRect.size
        let local = CATransform3DConcat(CATransform3DMakeRotation(-.pi / 2, 0, 1, 0),
                                        CATransform3DMakeTranslation(-size.width / 2, -size.height / 2, -halfDepth))
        return projected(local, yaw: CGFloat(degrees) * .pi / 180)
    }

    var showsSpine: Bool {
        sin(CGFloat(degrees) * .pi / 180) * (Self.camera + halfDepth) > JewelCase.detailCaseRect.width / 2
    }
}

/// Shared face identifiers and affine projection helpers for the shelf and detail case.
struct JewelCaseOrbit {
    enum Face: Hashable, CaseIterable { case back, left, right, top, bottom, face }

    /// Pure 2D affine: map a view rectangle onto a screen parallelogram.
    static func affineMap(size: CGSize, tl: CGPoint, tr: CGPoint, bl: CGPoint) -> CATransform3D {
        let w = max(size.width, 1), h = max(size.height, 1)
        var t = CATransform3DIdentity
        t.m11 = (tr.x - tl.x) / w
        t.m12 = (tr.y - tl.y) / w
        t.m21 = (bl.x - tl.x) / h
        t.m22 = (bl.y - tl.y) / h
        t.m41 = tl.x
        t.m42 = tl.y
        return t
    }

    static func plane(atDepth mm: CGFloat, face: CATransform3D, back: CATransform3D) -> CATransform3D {
        let f = mm / JewelCase.caseDepth
        var t = face
        t.m11 += (back.m11 - face.m11) * f
        t.m12 += (back.m12 - face.m12) * f
        t.m21 += (back.m21 - face.m21) * f
        t.m22 += (back.m22 - face.m22) * f
        t.m41 += (back.m41 - face.m41) * f
        t.m42 += (back.m42 - face.m42) * f
        return t
    }
}

/// Detail-only analytical geometry. Use millimetres for the disc, its recess
/// and the camera so the same model works at every display scale.
struct OpticalDisc: View {
    let turn: JewelCaseTurn
    let clock: DiscSpinClock?
    let angle: Angle
    @Environment(\.caseLightTilt) private var tilt
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if let clock {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: clock.paused || scenePhase != .active)) { frame in
                foil(degrees: clock.angle(frame.date))
            }
        } else {
            foil(degrees: angle.degrees)
        }
    }

    private func foil(degrees: Double) -> some View {
        let phase = degrees.truncatingRemainder(dividingBy: 360) * .pi / 180
        return Rectangle().fill(.white)
            .colorEffect(ShaderLibrary.sideaDisc(
                .float2(JewelCase.detailCaseRect.size),
                .float4(Float(JewelCase.detailK), Float(turn.eyeX), Float(turn.eyeZ), Float(JewelCase.discOffsetX)),
                .float3(Float(JewelCase.discDiameter / 2), Float(JewelCase.discThickness),
                        Float(turn.recess)),
                .float4(Float(turn.yaw), Float(tilt.width), Float(tilt.height), Float(phase))))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Keep reflections on the clear plastic independent of the printed paper and rotating metal.
struct AcrylicGlints: View {
    let yaw: CGFloat
    var pitch: CGFloat = 0
    @Environment(\.caseLightTilt) private var tilt

    var body: some View {
        Rectangle().fill(.white)
            .colorEffect(ShaderLibrary.sideaAcrylic(
                .float2(JewelCase.detailCaseRect.size), .float(Float(JewelCase.detailK)),
                .float2(Float(pitch + tilt.width), Float(yaw + tilt.height))))
            .frame(width: JewelCase.detailCaseRect.width, height: JewelCase.detailCaseRect.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
