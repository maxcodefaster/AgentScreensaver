import SwiftUI

struct NeuralFieldView: View {
    @ObservedObject var monitor: OpenCodeMonitor
    @ObservedObject var settings: AppSettings
    let onSelectSession: (AgentSession) -> Void
    let onDismissBackground: () -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let now = timeline.date
            let t = now.timeIntervalSinceReferenceDate
            // Subtle ±6pt sinusoidal anti-burn-in drift over 4 minutes
            let driftX = sin(t / 38.0) * 6.0
            let driftY = cos(t / 52.0) * 5.0

            ZStack {
                // True #000000 black for Mini-LED local dimming
                Color.black
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onDismissBackground()
                    }

                VStack(spacing: 0) {
                    // Top organic Neural Expressive light wave
                    NeuralWaveView(status: monitor.snapshot.globalStatus, time: t)
                        .frame(width: 320, height: 34)
                        .padding(.top, 54)

                    Spacer(minLength: 24)

                    // Center Neural Field — zero cards, zero chips, pure typography + light
                    if monitor.snapshot.sessions.isEmpty {
                        QuietIdleView(time: t)
                    } else {
                        VStack(alignment: .leading, spacing: 36) {
                            ForEach(monitor.snapshot.sessions) { session in
                                AgentFieldRow(
                                    session: session,
                                    now: now,
                                    time: t,
                                    isHovered: settings.hoveredSessionId == session.id
                                )
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    settings.hoveredSessionId = inside ? session.id : nil
                                }
                                .onTapGesture {
                                    onSelectSession(session)
                                }
                            }
                        }
                        .frame(maxWidth: 740)
                        .padding(.horizontal, 56)
                    }

                    Spacer(minLength: 24)

                    // Whisper-quiet bottom footer
                    HStack(alignment: .firstTextBaseline) {
                        Text(clockString(now))
                            .font(.system(size: 18, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.40))

                        Spacer()

                        if settings.showDimToast {
                            Text("Helligkeit \(Int(round(settings.dimness * 100)))%")
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.45))
                                .transition(.opacity)
                        }

                        Spacer()

                        Text("\(Formatters.tokens(monitor.snapshot.todayTokens)) tok heute")
                            .font(.system(size: 13, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.24))
                    }
                    .padding(.horizontal, 56)
                    .padding(.bottom, 34)
                }
                .offset(x: driftX, y: driftY)
                .opacity(settings.dimness)
            }
        }
        .background(Color.black)
    }

    private func clockString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

private struct QuietIdleView: View {
    let time: Double

    var body: some View {
        let breath = 0.20 + 0.14 * (0.5 + 0.5 * sin(time * 0.9))
        VStack(spacing: 14) {
            Circle()
                .fill(Color.white.opacity(breath))
                .frame(width: 8, height: 8)
                .blur(radius: 1.5)
            Text("Keine aktiven Agents")
                .font(.system(size: 20, weight: .light))
                .tracking(-0.3)
                .foregroundStyle(Color.white.opacity(0.28))
        }
    }
}

private struct AgentFieldRow: View {
    let session: AgentSession
    let now: Date
    let time: Double
    let isHovered: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            // Living organic Neural Light Node
            NeuralLightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)))
                .frame(width: 34, height: 34)
                .padding(.top, 2)

            // Pure Typography — zero cards, zero borders, zero chips
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(session.displayPrimaryName)
                        .font(.system(
                            size: session.status == .attention ? 28 : 24,
                            weight: .medium
                        ))
                        .tracking(-0.5)
                        .foregroundStyle(primaryTitleColor)
                        .lineLimit(1)

                    if let sub = session.displaySecondaryTitle {
                        Text(sub)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Color.white.opacity(isHovered ? 0.45 : 0.28))
                            .lineLimit(1)
                    }
                }

                Text(session.currentStep)
                    .font(.system(size: 15, weight: session.status == .attention ? .medium : .regular))
                    .foregroundStyle(stepColor)
                    .lineLimit(2)

                if !session.editedFiles.isEmpty {
                    Text(session.editedFiles.joined(separator: "  ·  "))
                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.26))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 20)

            // Whisper-quiet right telemetry: elapsed time + tokens
            VStack(alignment: .trailing, spacing: 3) {
                Text(timeText)
                    .font(.system(size: 14, weight: .regular, design: .monospaced))
                    .foregroundStyle(timeColor)

                Text("\(Formatters.tokens(session.tokens)) tok")
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.22))
            }
            .padding(.top, 6)
        }
        .animation(.easeOut(duration: 0.18), value: isHovered)
    }

    private var primaryTitleColor: Color {
        if isHovered { return .white }
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.96, blue: 0.90)
        case .working:   return Color.white.opacity(0.88)
        case .failed:    return Color(red: 1.0, green: 0.72, blue: 0.70).opacity(0.86)
        case .done:      return Color.white.opacity(0.58)
        }
    }

    private var stepColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.74, blue: 0.36)
        case .working:   return Color.white.opacity(0.50)
        case .failed:    return Color(red: 1.0, green: 0.45, blue: 0.42).opacity(0.85)
        case .done:      return Color(red: 0.45, green: 0.86, blue: 0.62).opacity(0.60)
        }
    }

    private var timeColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.74, blue: 0.36).opacity(0.78)
        case .working:   return Color.white.opacity(0.42)
        case .failed:    return Color(red: 1.0, green: 0.48, blue: 0.45).opacity(0.60)
        case .done:      return Color.white.opacity(0.28)
        }
    }

    private var timeText: String {
        switch session.status {
        case .attention, .working:
            let ref = session.startedBusyAt ?? session.updatedAt
            return Formatters.elapsed(since: ref, now: now)
        case .done, .failed:
            let ref = session.finishedAt ?? session.updatedAt
            return Formatters.relativeFinished(since: ref, now: now)
        }
    }
}

private struct NeuralLightNode: View {
    let status: AgentStatus
    let time: Double
    let seed: Double

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let phase = time + seed * 0.13

            let pulse: Double
            let coreRadius: CGFloat
            let haloRadius: CGFloat
            let colors: [Color]

            switch status {
            case .attention:
                // Distinct warm amber double-heartbeat every 2.4s
                let cycle = phase.truncatingRemainder(dividingBy: 2.4) / 2.4
                let beat1 = exp(-pow((cycle - 0.14) / 0.065, 2))
                let beat2 = exp(-pow((cycle - 0.34) / 0.075, 2))
                pulse = 0.55 + 0.45 * max(beat1, beat2)
                coreRadius = 7.0 + CGFloat(pulse * 1.4)
                haloRadius = 26.0 + CGFloat(pulse * 8.0)
                colors = [
                    Color(red: 1.0, green: 0.94, blue: 0.80),
                    Color(red: 1.0, green: 0.65, blue: 0.12),
                    Color(red: 0.95, green: 0.34, blue: 0.10)
                ]

            case .working:
                // Calm organic cyan -> violet neural breath
                pulse = 0.55 + 0.45 * (0.5 + 0.5 * sin(phase * 1.8))
                coreRadius = 5.6 + CGFloat(pulse * 1.2)
                haloRadius = 21.0 + CGFloat(pulse * 5.0)
                let hueShift = 0.5 + 0.5 * sin(phase * 0.7)
                colors = [
                    Color(red: 0.88, green: 0.97, blue: 1.0),
                    Color(red: 0.22 + 0.35 * hueShift, green: 0.75 - 0.25 * hueShift, blue: 0.98),
                    Color(red: 0.55, green: 0.35, blue: 0.95)
                ]

            case .failed:
                pulse = 0.5 + 0.5 * (0.5 + 0.5 * sin(phase * 2.2))
                coreRadius = 5.8
                haloRadius = 20.0
                colors = [
                    Color(red: 1.0, green: 0.85, blue: 0.84),
                    Color(red: 1.0, green: 0.32, blue: 0.30),
                    Color(red: 0.70, green: 0.12, blue: 0.15)
                ]

            case .done:
                pulse = 0.45 + 0.25 * (0.5 + 0.5 * sin(phase * 0.9))
                coreRadius = 5.0
                haloRadius = 17.0
                colors = [
                    Color(red: 0.82, green: 0.98, blue: 0.89),
                    Color(red: 0.20, green: 0.82, blue: 0.56),
                    Color(red: 0.05, green: 0.45, blue: 0.30)
                ]
            }

            // Soft localized radial halo
            let haloGradient = Gradient(colors: [
                colors[1].opacity(0.45 * pulse),
                colors[2].opacity(0.14 * pulse),
                Color.clear
            ])
            ctx.fill(
                Path(ellipseIn: CGRect(
                    x: center.x - haloRadius,
                    y: center.y - haloRadius,
                    width: haloRadius * 2,
                    height: haloRadius * 2
                )),
                with: .radialGradient(haloGradient, center: center, startRadius: 1, endRadius: haloRadius)
            )

            // Organic subtly morphing core
            let rx = coreRadius * (1.0 + 0.08 * CGFloat(sin(phase * 2.1)))
            let ry = coreRadius * (1.0 + 0.08 * CGFloat(cos(phase * 1.9)))
            let coreRect = CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
            let coreGradient = Gradient(colors: [colors[0], colors[1], colors[2]])
            ctx.fill(
                Path(ellipseIn: coreRect),
                with: .radialGradient(
                    coreGradient,
                    center: CGPoint(x: center.x - rx * 0.28, y: center.y - ry * 0.28),
                    startRadius: 0.5,
                    endRadius: max(rx, ry) * 1.25
                )
            )
        }
        .allowsHitTesting(false)
    }
}

private struct NeuralWaveView: View {
    let status: AgentStatus?
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let midY = size.height / 2

            let (c1, c2, c3, speed, amp): (Color, Color, Color, Double, Double) = {
                switch status {
                case .attention:
                    return (
                        Color(red: 1.0, green: 0.68, blue: 0.16),
                        Color(red: 1.0, green: 0.42, blue: 0.26),
                        Color(red: 1.0, green: 0.72, blue: 0.22),
                        2.1, 6.2
                    )
                case .working:
                    return (
                        Color(red: 0.22, green: 0.75, blue: 0.98),
                        Color(red: 0.66, green: 0.42, blue: 0.98),
                        Color(red: 0.18, green: 0.84, blue: 0.76),
                        1.5, 5.4
                    )
                case .failed:
                    return (
                        Color(red: 1.0, green: 0.34, blue: 0.32),
                        Color(red: 0.90, green: 0.22, blue: 0.40),
                        Color(red: 1.0, green: 0.34, blue: 0.32),
                        1.2, 4.0
                    )
                case .done:
                    return (
                        Color(red: 0.20, green: 0.82, blue: 0.56),
                        Color(red: 0.32, green: 0.90, blue: 0.68),
                        Color(red: 0.20, green: 0.82, blue: 0.56),
                        0.7, 2.8
                    )
                case nil:
                    return (
                        Color.white.opacity(0.22),
                        Color.white.opacity(0.32),
                        Color.white.opacity(0.22),
                        0.5, 1.8
                    )
                }
            }()

            let gradient = Gradient(stops: [
                .init(color: c1.opacity(0), location: 0.0),
                .init(color: c1.opacity(0.9), location: 0.28),
                .init(color: c2.opacity(0.95), location: 0.52),
                .init(color: c3.opacity(0.85), location: 0.76),
                .init(color: c3.opacity(0), location: 1.0)
            ])

            let shading = GraphicsContext.Shading.linearGradient(
                gradient,
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: w, y: midY)
            )

            // Two organic intersecting light filaments
            let mainPath = wavePath(width: w, midY: midY, amplitude: amp, phase: time * speed, freq: 2.0)
            let echoPath = wavePath(width: w, midY: midY, amplitude: amp * 0.72, phase: -time * speed * 0.78 + 1.4, freq: 1.7)

            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 5))
                layer.stroke(mainPath, with: shading, style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
            }
            ctx.stroke(echoPath, with: shading, style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
            ctx.stroke(mainPath, with: shading, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
        }
        .allowsHitTesting(false)
    }

    private func wavePath(width: CGFloat, midY: CGFloat, amplitude: Double, phase: Double, freq: Double) -> Path {
        var path = Path()
        let steps = 72
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let x = CGFloat(u) * width
            // Smooth Hann window so ends taper cleanly to zero
            let envelope = sin(u * .pi)
            let y = midY + CGFloat(sin(u * .pi * 2.0 * freq + phase) * amplitude * envelope * envelope)
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}
