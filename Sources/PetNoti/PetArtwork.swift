import PetNotiCore
import SwiftUI

/// Native SwiftUI vector rendering for Mochi, Poko, and Pip across all 4 anchors
/// (notch, desk with grounded felt coaster, right edge peek, left edge peek).
struct PetCharacterView: View {
    let pet: PetKind
    let anchor: PerchAnchor
    let mood: AlertLevel?
    let pulseToken: Int
    var mini: Bool = false

    @State private var breathe = false
    @State private var propWave = false
    @State private var hopOffset: CGFloat = 0
    @State private var scaleX: CGFloat = 1
    @State private var scaleY: CGFloat = 1
    @State private var arrivalTask: Task<Void, Never>?

    private var frameSize: CGSize {
        if mini { return CGSize(width: 44, height: 42) }
        switch anchor {
        case .notch: return CGSize(width: 118, height: 82)
        case .desk:  return CGSize(width: 116, height: 112)
        case .right, .left: return CGSize(width: 96, height: 108)
        }
    }

    var body: some View {
        ZStack {
            if anchor == .desk && !mini {
                feltCoaster
            }

            ZStack {
                petCanvas
                if !mini {
                    semanticProps
                }
            }
            .scaleEffect(x: scaleX * (breathe ? 1.018 : 1.0), y: scaleY * (breathe ? 0.985 : 1.0), anchor: animAnchor)
            .offset(y: hopOffset + (anchor == .notch && mood == nil && !mini ? -10 : 0))
            .shadow(color: .black.opacity(0.16), radius: mini ? 2 : 7, x: 0, y: mini ? 1 : 5)
        }
        .frame(width: frameSize.width, height: frameSize.height)
        .onAppear {
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                breathe = true
            }
            withAnimation(.easeInOut(duration: 0.58).repeatForever(autoreverses: true)) {
                propWave = true
            }
        }
        .onChange(of: pulseToken) { _, _ in
            runDisneyArrival()
        }
        .onDisappear {
            arrivalTask?.cancel()
            arrivalTask = nil
        }
    }

    private var animAnchor: UnitPoint {
        switch anchor {
        case .notch: return .top
        case .desk:  return .bottom
        case .right: return .trailing
        case .left:  return .leading
        }
    }

    private func runDisneyArrival() {
        guard !mini else { return }
        arrivalTask?.cancel()
        arrivalTask = Task { @MainActor in
            // Phase 1: Anticipation squash
            withAnimation(.easeOut(duration: 0.09)) {
                scaleX = 1.11
                scaleY = 0.87
                hopOffset = anchor == .desk ? 2 : -4
            }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }

            // Phase 2: Launch & stretch
            withAnimation(.spring(response: 0.28, dampingFraction: 0.58)) {
                scaleX = 0.93
                scaleY = 1.08
                hopOffset = anchor == .desk ? -16 : 5
            }
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled else { return }

            // Phase 3: Contact & settle
            withAnimation(.spring(response: 0.32, dampingFraction: 0.65)) {
                scaleX = 1.0
                scaleY = 1.0
                hopOffset = 0
            }
        }
    }

    // Grounded woven felt coaster & soft contact shadow (desk mode)
    private var feltCoaster: some View {
        ZStack {
            Ellipse()
                .fill(Color(red: 0.81, green: 0.77, blue: 0.69).opacity(0.9))
                .frame(width: 88, height: 18)
                .offset(y: 44)
            Ellipse()
                .fill(Color(red: 0.88, green: 0.84, blue: 0.76))
                .overlay(
                    Ellipse()
                        .stroke(Color(red: 0.74, green: 0.69, blue: 0.60), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                )
                .frame(width: 82, height: 15)
                .offset(y: 42.5)
            Ellipse()
                .fill(Color.black.opacity(0.16))
                .frame(width: 56, height: 10)
                .offset(y: 41.5)
        }
    }

    @ViewBuilder
    private var semanticProps: some View {
        if mood == .urgent {
            // Waving coral pennant flag (flips inward onto screen when perched on the right bezel)
            let onLeftSide = (anchor == .right)
            Canvas { ctx, size in
                if onLeftSide {
                    ctx.translateBy(x: size.width, y: 0)
                    ctx.scaleBy(x: -1, y: 1)
                }
                var pole = Path()
                pole.move(to: CGPoint(x: 92, y: 54))
                pole.addLine(to: CGPoint(x: 102, y: 20))
                ctx.stroke(pole, with: .color(Color(red: 0.42, green: 0.33, blue: 0.25)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

                var flag = Path()
                flag.move(to: CGPoint(x: 102, y: 20))
                flag.addLine(to: CGPoint(x: 118, y: 25))
                flag.addLine(to: CGPoint(x: 99, y: 34))
                flag.closeSubpath()
                ctx.fill(flag, with: .color(Color(hex: "#d94e34")))
            }
            .frame(width: 118, height: 82)
            .rotationEffect(
                .degrees(propWave ? (onLeftSide ? -9 : 9) : (onLeftSide ? 8 : -8)),
                anchor: UnitPoint(x: onLeftSide ? 0.2 : 0.8, y: 0.7)
            )
            .offset(x: anchor == .left ? -18 : (onLeftSide ? -4 : 4), y: anchor == .desk ? 6 : 0)
        } else if mood == .calendar {
            // Swinging brass bell on the left side
            Canvas { ctx, _ in
                var bell = Path()
                bell.move(to: CGPoint(x: 12, y: 36))
                bell.addCurve(to: CGPoint(x: 24, y: 36), control1: CGPoint(x: 12, y: 28), control2: CGPoint(x: 24, y: 28))
                bell.addLine(to: CGPoint(x: 26, y: 44))
                bell.addLine(to: CGPoint(x: 10, y: 44))
                bell.closeSubpath()
                ctx.fill(bell, with: .color(Color(red: 0.89, green: 0.65, blue: 0.23)))
                ctx.stroke(bell, with: .color(Color(red: 0.55, green: 0.36, blue: 0.07)), lineWidth: 1.3)
                ctx.fill(Path(ellipseIn: CGRect(x: 15.8, y: 43, width: 4.4, height: 4.4)), with: .color(Color(red: 0.55, green: 0.36, blue: 0.07)))
            }
            .frame(width: 118, height: 82)
            .rotationEffect(.degrees(propWave ? 12 : -12), anchor: UnitPoint(x: 0.16, y: 0.38))
            .offset(y: anchor == .desk ? 12 : 0)
        }

        if anchor == .desk && mood != nil {
            // Tiny wax-sealed envelope resting beside paws
            Canvas { ctx, _ in
                let rect = CGRect(x: 8, y: 74, width: 24, height: 17)
                let env = Path(roundedRect: rect, cornerRadius: 3)
                ctx.fill(env, with: .color(Color(red: 1.0, green: 0.99, blue: 0.96)))
                ctx.stroke(env, with: .color(Color(red: 0.61, green: 0.52, blue: 0.40)), lineWidth: 1.2)
                var flap = Path()
                flap.move(to: CGPoint(x: 9, y: 76))
                flap.addLine(to: CGPoint(x: 20, y: 84))
                flap.addLine(to: CGPoint(x: 31, y: 76))
                ctx.stroke(flap, with: .color(Color(red: 0.71, green: 0.61, blue: 0.48)), lineWidth: 1.1)
                ctx.fill(Path(ellipseIn: CGRect(x: 17, y: 80.5, width: 6, height: 6)), with: .color(Color(hex: "#d94e34")))
            }
            .frame(width: 116, height: 112)
            .rotationEffect(.degrees(-8))
        }
    }

    private var petCanvas: some View {
        Canvas { ctx, size in
            let scale = min(size.width / 112.0, size.height / (anchor == .desk ? 112.0 : 82.0))
            let isEdge = (anchor == .right || anchor == .left) && !mini
            let isNotch = anchor == .notch && !mini

            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            if anchor == .left && isEdge {
                ctx.scaleBy(x: -1, y: 1)
            }
            if isEdge {
                ctx.rotate(by: .degrees(-14))
            }
            ctx.scaleBy(x: scale, y: scale)
            let yOffset: CGFloat = (anchor == .desk && !mini) ? 14 : 0
            ctx.translateBy(x: -56, y: -41 + yOffset)

            switch pet {
            case .mochi:
                drawMochi(in: &ctx, isNotch: isNotch, isEdge: isEdge)
            case .poko:
                drawPoko(in: &ctx, isNotch: isNotch, isEdge: isEdge)
            case .pip:
                drawPip(in: &ctx, isNotch: isNotch, isEdge: isEdge)
            }
        }
    }

    // MARK: - Character Drawing Primitives

    private func drawMochi(in ctx: inout GraphicsContext, isNotch: Bool, isEdge: Bool) {
        let coat = Color(red: 0.985, green: 0.965, blue: 0.925)
        let stroke = Color(red: 0.84, green: 0.80, blue: 0.72)
        let blush = Color(red: 0.95, green: 0.65, blue: 0.57).opacity(0.6)
        let earInner = Color(red: 0.95, green: 0.72, blue: 0.65).opacity(0.75)

        // Ears
        var leftEar = Path()
        leftEar.move(to: CGPoint(x: 27, y: 30))
        leftEar.addLine(to: CGPoint(x: 22, y: 10))
        leftEar.addLine(to: CGPoint(x: 42, y: 19))
        leftEar.closeSubpath()
        ctx.fill(leftEar, with: .color(coat))
        ctx.stroke(leftEar, with: .color(stroke), lineWidth: 1.3)

        var leftInner = Path()
        leftInner.move(to: CGPoint(x: 28, y: 26))
        leftInner.addLine(to: CGPoint(x: 25, y: 14))
        leftInner.addLine(to: CGPoint(x: 37, y: 21))
        leftInner.closeSubpath()
        ctx.fill(leftInner, with: .color(earInner))

        var rightEar = Path()
        rightEar.move(to: CGPoint(x: 85, y: 30))
        rightEar.addLine(to: CGPoint(x: 90, y: 10))
        rightEar.addLine(to: CGPoint(x: 70, y: 19))
        rightEar.closeSubpath()
        ctx.fill(rightEar, with: .color(coat))
        ctx.stroke(rightEar, with: .color(stroke), lineWidth: 1.3)

        var rightInner = Path()
        rightInner.move(to: CGPoint(x: 84, y: 26))
        rightInner.addLine(to: CGPoint(x: 87, y: 14))
        rightInner.addLine(to: CGPoint(x: 75, y: 21))
        rightInner.closeSubpath()
        ctx.fill(rightInner, with: .color(earInner))

        // Rounded clay body
        let bodyRect = CGRect(x: 23, y: 14, width: 66, height: 55)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 27)
        ctx.fill(bodyPath, with: .color(coat))
        ctx.stroke(bodyPath, with: .color(stroke), lineWidth: 1.3)

        // Rosy cheeks
        ctx.fill(Path(ellipseIn: CGRect(x: 30, y: 42, width: 11, height: 6.5)), with: .color(blush))
        ctx.fill(Path(ellipseIn: CGRect(x: 71, y: 42, width: 11, height: 6.5)), with: .color(blush))

        // Eyes + catchlights
        let ink = Color(red: 0.16, green: 0.13, blue: 0.11)
        ctx.fill(Path(ellipseIn: CGRect(x: 39.5, y: 35, width: 8.6, height: 8.6)), with: .color(ink))
        ctx.fill(Path(ellipseIn: CGRect(x: 41.2, y: 36.2, width: 3.1, height: 3.1)), with: .color(.white))
        ctx.fill(Path(ellipseIn: CGRect(x: 63.9, y: 35, width: 8.6, height: 8.6)), with: .color(ink))
        ctx.fill(Path(ellipseIn: CGRect(x: 65.6, y: 36.2, width: 3.1, height: 3.1)), with: .color(.white))

        // Expressive mouth
        var mouth = Path()
        if mood == .urgent {
            mouth.move(to: CGPoint(x: 52.5, y: 47))
            mouth.addQuadCurve(to: CGPoint(x: 59.5, y: 47), control: CGPoint(x: 56, y: 43))
        } else {
            mouth.move(to: CGPoint(x: 52, y: 45))
            mouth.addQuadCurve(to: CGPoint(x: 60, y: 45), control: CGPoint(x: 56, y: 49))
        }
        ctx.stroke(mouth, with: .color(Color(red: 0.35, green: 0.27, blue: 0.22)), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))

        // Paws anchored to notch rim, desk felt mat, or side bezel
        let pawY: CGFloat = isNotch ? 11 : 62
        let lp = Path(ellipseIn: CGRect(x: isNotch ? 26 : 36, y: pawY, width: 14, height: 8.5))
        let rp = Path(ellipseIn: CGRect(x: isNotch ? 72 : 62, y: pawY, width: 14, height: 8.5))
        ctx.fill(lp, with: .color(.white))
        ctx.stroke(lp, with: .color(stroke), lineWidth: 1.1)
        ctx.fill(rp, with: .color(.white))
        ctx.stroke(rp, with: .color(stroke), lineWidth: 1.1)
        _ = isEdge
    }

    private func drawPoko(in ctx: inout GraphicsContext, isNotch: Bool, isEdge: Bool) {
        let coat = Color(red: 0.90, green: 0.67, blue: 0.42)
        let stroke = Color(red: 0.72, green: 0.49, blue: 0.25)
        let cream = Color(red: 1.0, green: 0.97, blue: 0.92)
        let green = Color(red: 0.18, green: 0.36, blue: 0.30)
        let brass = Color(red: 0.91, green: 0.76, blue: 0.42)

        // Curled Shiba tail on desk
        if !isNotch {
            var tail = Path()
            tail.move(to: CGPoint(x: 83, y: 58))
            tail.addCurve(to: CGPoint(x: 87, y: 40), control1: CGPoint(x: 96, y: 55), control2: CGPoint(x: 97, y: 40))
            ctx.stroke(tail, with: .color(coat), style: StrokeStyle(lineWidth: 7, lineCap: .round))
        }

        // Shiba ears
        var le = Path()
        le.move(to: CGPoint(x: 31, y: 28))
        le.addLine(to: CGPoint(x: 27, y: 11))
        le.addLine(to: CGPoint(x: 44, y: 19))
        le.closeSubpath()
        ctx.fill(le, with: .color(coat))
        ctx.stroke(le, with: .color(stroke), lineWidth: 1.2)

        var re = Path()
        re.move(to: CGPoint(x: 81, y: 28))
        re.addLine(to: CGPoint(x: 85, y: 11))
        re.addLine(to: CGPoint(x: 68, y: 19))
        re.closeSubpath()
        ctx.fill(re, with: .color(coat))
        ctx.stroke(re, with: .color(stroke), lineWidth: 1.2)

        // Rounded Shiba body/head
        let head = Path(roundedRect: CGRect(x: 26, y: 15, width: 60, height: 54), cornerRadius: 24)
        ctx.fill(head, with: .color(coat))
        ctx.stroke(head, with: .color(stroke), lineWidth: 1.2)

        // Cream muzzle & belly
        ctx.fill(Path(ellipseIn: CGRect(x: 34, y: 36, width: 44, height: 30)), with: .color(cream))

        // Forest-green postman cap + brass button
        var cap = Path()
        cap.move(to: CGPoint(x: 39, y: 19))
        cap.addQuadCurve(to: CGPoint(x: 73, y: 19), control: CGPoint(x: 56, y: 5))
        cap.closeSubpath()
        ctx.fill(cap, with: .color(green))
        ctx.fill(Path(roundedRect: CGRect(x: 36, y: 18, width: 40, height: 3.5), cornerRadius: 1.8), with: .color(green.opacity(0.9)))
        ctx.fill(Path(ellipseIn: CGRect(x: 53.8, y: 12.8, width: 4.4, height: 4.4)), with: .color(brass))

        // Satchel strap across chest on desk
        if !isNotch {
            var strap = Path()
            strap.move(to: CGPoint(x: 36, y: 52))
            strap.addLine(to: CGPoint(x: 74, y: 65))
            ctx.stroke(strap, with: .color(green), style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
        }

        // Eyes, nose, smile
        let ink = Color(red: 0.17, green: 0.13, blue: 0.09)
        ctx.fill(Path(ellipseIn: CGRect(x: 41.5, y: 32.5, width: 7.2, height: 7.2)), with: .color(ink))
        ctx.fill(Path(ellipseIn: CGRect(x: 43, y: 33.7, width: 2.5, height: 2.5)), with: .color(.white))
        ctx.fill(Path(ellipseIn: CGRect(x: 63.3, y: 32.5, width: 7.2, height: 7.2)), with: .color(ink))
        ctx.fill(Path(ellipseIn: CGRect(x: 64.8, y: 33.7, width: 2.5, height: 2.5)), with: .color(.white))
        ctx.fill(Path(ellipseIn: CGRect(x: 52.8, y: 40, width: 6.4, height: 4.4)), with: .color(ink))

        var smile = Path()
        smile.move(to: CGPoint(x: 52, y: 46.5))
        smile.addQuadCurve(to: CGPoint(x: 60, y: 46.5), control: CGPoint(x: 56, y: 50))
        ctx.stroke(smile, with: .color(Color(red: 0.30, green: 0.22, blue: 0.16)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))

        // Paws
        let pawY: CGFloat = isNotch ? 11 : 62
        ctx.fill(Path(ellipseIn: CGRect(x: isNotch ? 28 : 37, y: pawY, width: 13, height: 8)), with: .color(cream))
        ctx.fill(Path(ellipseIn: CGRect(x: isNotch ? 71 : 62, y: pawY, width: 13, height: 8)), with: .color(cream))
        _ = isEdge
    }

    private func drawPip(in ctx: inout GraphicsContext, isNotch: Bool, isEdge: Bool) {
        let body = Color(red: 0.15, green: 0.18, blue: 0.24)
        let rim = Color.white.opacity(0.20)
        let eyeGlow = mood == .urgent ? Color(hex: "#f7ba59") : Color(hex: "#6ee7c8")

        // Owl-cat ear tufts
        var le = Path()
        le.move(to: CGPoint(x: 27, y: 30))
        le.addLine(to: CGPoint(x: 21, y: 9))
        le.addLine(to: CGPoint(x: 43, y: 19))
        le.closeSubpath()
        ctx.fill(le, with: .color(body))
        ctx.stroke(le, with: .color(rim), lineWidth: 1.2)

        var re = Path()
        re.move(to: CGPoint(x: 85, y: 30))
        re.addLine(to: CGPoint(x: 91, y: 9))
        re.addLine(to: CGPoint(x: 69, y: 19))
        re.closeSubpath()
        ctx.fill(re, with: .color(body))
        ctx.stroke(re, with: .color(rim), lineWidth: 1.2)

        // Rounded obsidian sprite body
        let bodyPath = Path(roundedRect: CGRect(x: 23, y: 14, width: 66, height: 55), cornerRadius: 27)
        ctx.fill(bodyPath, with: .color(body))
        ctx.stroke(bodyPath, with: .color(rim), lineWidth: 1.2)

        // Luminous eyes
        let socket = Color(red: 0.05, green: 0.07, blue: 0.10)
        ctx.fill(Path(ellipseIn: CGRect(x: 37.5, y: 33, width: 12.4, height: 13.2)), with: .color(socket))
        ctx.fill(Path(ellipseIn: CGRect(x: 40.3, y: 36, width: 7.0, height: 7.0)), with: .color(eyeGlow))
        ctx.fill(Path(ellipseIn: CGRect(x: 41.3, y: 37, width: 2.3, height: 2.3)), with: .color(.white))

        ctx.fill(Path(ellipseIn: CGRect(x: 62.1, y: 33, width: 12.4, height: 13.2)), with: .color(socket))
        ctx.fill(Path(ellipseIn: CGRect(x: 64.9, y: 36, width: 7.0, height: 7.0)), with: .color(eyeGlow))
        ctx.fill(Path(ellipseIn: CGRect(x: 65.9, y: 37, width: 2.3, height: 2.3)), with: .color(.white))

        var smile = Path()
        smile.move(to: CGPoint(x: 52, y: 48))
        smile.addQuadCurve(to: CGPoint(x: 60, y: 48), control: CGPoint(x: 56, y: 51.5))
        ctx.stroke(smile, with: .color(Color(red: 0.59, green: 0.72, blue: 0.77)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))

        let pawY: CGFloat = isNotch ? 11 : 62
        let pawCol = Color(red: 0.22, green: 0.26, blue: 0.34)
        ctx.fill(Path(ellipseIn: CGRect(x: isNotch ? 26 : 36, y: pawY, width: 14, height: 8.5)), with: .color(pawCol))
        ctx.fill(Path(ellipseIn: CGRect(x: isNotch ? 72 : 62, y: pawY, width: 14, height: 8.5)), with: .color(pawCol))
        _ = isEdge
    }
}
