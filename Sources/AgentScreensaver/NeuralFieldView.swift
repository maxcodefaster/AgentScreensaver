import SwiftUI

struct NeuralFieldView: View {
    @ObservedObject var monitor: OpenCodeMonitor
    @ObservedObject var uiState: UIState
    let onSelectSession: (AgentSession) -> Void
    let onDismiss: () -> Void

    private static let clockFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let now = timeline.date
            let t = now.timeIntervalSinceReferenceDate

            ZStack {
                Color.black
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onDismiss)

                VStack(spacing: 0) {
                    NeuralWave(status: monitor.snapshot.globalStatus, time: t)
                        .frame(width: 640, height: 56)
                        .padding(.top, 46)

                    Spacer(minLength: 20)

                    if monitor.snapshot.sessions.isEmpty {
                        Text("Keine aktiven Agents")
                            .font(.system(size: 56, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.48))
                    } else if let hero = monitor.snapshot.soloHeroSession {
                        SoloPosterView(
                            session: hero,
                            now: now,
                            time: t,
                            hovered: uiState.hoveredSessionId == hero.id,
                            onHover: { uiState.hoveredSessionId = $0 ? hero.id : nil },
                            onSelect: { onSelectSession(hero) }
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 72)
                    } else {
                        let visible = Array(monitor.snapshot.sessions.prefix(3))
                        let compact = visible.count >= 3
                        VStack(alignment: .leading, spacing: compact ? 42 : 60) {
                            ForEach(visible) { session in
                                MultiPosterRow(
                                    session: session,
                                    now: now,
                                    time: t,
                                    compact: compact,
                                    hovered: uiState.hoveredSessionId == session.id
                                )
                                .contentShape(Rectangle())
                                .onHover { uiState.hoveredSessionId = $0 ? session.id : nil }
                                .onTapGesture { onSelectSession(session) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 72)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.clockFmt.string(from: now))
                            .font(.system(size: 52, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.78))

                        Spacer()

                        if let toast = uiState.brightnessToast {
                            Text(toast)
                                .font(.system(size: 28, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.75))
                        }

                        Spacer()

                        Text(footerTokenText)
                            .font(.system(size: 44, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.52))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 72)
                    .padding(.bottom, 44)
                }
                .offset(x: sin(t / 38) * 5, y: cos(t / 52) * 4)
            }
        }
        .background(Color.black)
    }

    private var footerTokenText: String {
        let today = Format.tokens(monitor.snapshot.todayTokens)
        if monitor.snapshot.avg7dTokens > 0 {
            return "\(today) · Ø\(Format.tokens(monitor.snapshot.avg7dTokens))"
        }
        return "\(today) tok"
    }
}

// MARK: - 4-Meter StandBy Solo Poster (44pt–96pt, effortless couch legibility)

private struct SoloPosterView: View {
    let session: AgentSession
    let now: Date
    let time: Double
    let hovered: Bool
    let onHover: (Bool) -> Void
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 44) {
            // 1. Giant Orb + Project Name (96pt)
            HStack(alignment: .center, spacing: 36) {
                LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: 2.3)
                    .frame(width: 90, height: 90)

                Text(session.primaryName)
                    .font(.system(size: 96, weight: .semibold))
                    .tracking(-2.4)
                    .foregroundStyle(hovered ? .white : titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.52)
            }

            // 2. Giant Current Step (56pt)
            Text(session.currentStep)
                .font(.system(size: 56, weight: session.status == .attention ? .semibold : .regular))
                .tracking(-1.0)
                .foregroundStyle(stepColor)
                .lineLimit(2)
                .minimumScaleFactor(0.72)

            // 3. Billboard Tabular Numbers (68pt)
            HStack(alignment: .firstTextBaseline, spacing: 48) {
                Text(timeText)
                    .foregroundStyle(session.status == .attention ? Color(red: 1, green: 0.76, blue: 0.36) : Color.white.opacity(0.94))

                if session.totalAdded > 0 || session.totalDeleted > 0 {
                    HStack(spacing: 22) {
                        Text("+\(session.totalAdded)")
                            .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50))
                        Text("−\(session.totalDeleted)")
                            .foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52))
                    }
                }

                if session.totalFilesChanged > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(session.totalFilesChanged)")
                            .foregroundStyle(Color.white.opacity(0.68))
                        Text(session.totalFilesChanged == 1 ? "file" : "files")
                            .font(.system(size: 42, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Format.tokens(session.tokens))
                            .foregroundStyle(Color.white.opacity(0.68))
                        Text("tok")
                            .font(.system(size: 42, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                }
            }
            .font(.system(size: 68, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.62)
            .padding(.top, 8)
        }
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture(perform: onSelect)
    }

    private var titleColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.97, blue: 0.90)
        case .working:   return .white
        case .failed:    return Color(red: 1.0, green: 0.72, blue: 0.70)
        case .done:      return Color.white.opacity(0.86)
        }
    }

    private var stepColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.75, blue: 0.36)
        case .working:   return Color.white.opacity(0.78)
        case .failed:    return Color(red: 1.0, green: 0.48, blue: 0.45)
        case .done:      return Color(red: 0.34, green: 0.88, blue: 0.60)
        }
    }

    private var timeText: String {
        session.isActive
            ? Format.elapsed(since: session.startedBusyAt ?? session.updatedAt, now: now)
            : Format.relative(since: session.finishedAt, now: now)
    }
}

// MARK: - 4-Meter StandBy Multi-Session Row (2–3 sessions)

private struct MultiPosterRow: View {
    let session: AgentSession
    let now: Date
    let time: Double
    let compact: Bool
    let hovered: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 30) {
            LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: compact ? 1.65 : 1.95)
                .frame(width: compact ? 66 : 78, height: compact ? 66 : 78)

            VStack(alignment: .leading, spacing: 8) {
                Text(session.primaryName)
                    .font(.system(size: compact ? 58 : 72, weight: .semibold))
                    .tracking(-1.6)
                    .foregroundStyle(hovered ? .white : titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Text(subtitleLine)
                    .font(.system(size: compact ? 34 : 42, weight: session.status == .attention ? .medium : .regular))
                    .foregroundStyle(stepColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }

            Spacer(minLength: 24)

            Text(timeText)
                .font(.system(size: compact ? 50 : 60, weight: .semibold, design: .monospaced))
                .foregroundStyle(session.status == .attention ? Color(red: 1, green: 0.76, blue: 0.36) : Color.white.opacity(0.84))
                .lineLimit(1)
        }
    }

    private var subtitleLine: String {
        if session.status == .working && (session.totalAdded > 0 || session.totalDeleted > 0) {
            return "\(session.currentStep)  ·  +\(session.totalAdded) −\(session.totalDeleted)"
        }
        return session.currentStep
    }

    private var titleColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.96, blue: 0.90)
        case .working:   return .white
        case .failed:    return Color(red: 1.0, green: 0.72, blue: 0.70)
        case .done:      return Color.white.opacity(0.76)
        }
    }

    private var stepColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.75, blue: 0.36)
        case .working:   return Color.white.opacity(0.66)
        case .failed:    return Color(red: 1.0, green: 0.48, blue: 0.45)
        case .done:      return Color(red: 0.34, green: 0.88, blue: 0.60).opacity(0.85)
        }
    }

    private var timeText: String {
        session.isActive
            ? Format.elapsed(since: session.startedBusyAt ?? session.updatedAt, now: now)
            : Format.relative(since: session.finishedAt, now: now)
    }
}

// MARK: - Living Neural Light & Wave Primitives

private struct LightNode: View {
    let status: AgentStatus
    let time: Double
    let seed: Double
    var scale: CGFloat = 1.0

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let phase = time + seed * 0.13

            let pulse: Double
            let coreR: CGFloat
            let haloR: CGFloat
            let colors: [Color]

            switch status {
            case .attention:
                let c = phase.truncatingRemainder(dividingBy: 2.4) / 2.4
                let beat = max(exp(-pow((c - 0.14) / 0.065, 2)), exp(-pow((c - 0.34) / 0.075, 2)))
                pulse = 0.62 + 0.38 * beat
                coreR = (7.4 + CGFloat(pulse * 1.4)) * scale
                haloR = (26.0 + CGFloat(pulse * 8.0)) * scale
                colors = [Color(red: 1, green: 0.96, blue: 0.84), Color(red: 1, green: 0.66, blue: 0.14), Color(red: 0.95, green: 0.34, blue: 0.10)]
            case .working:
                pulse = 0.62 + 0.38 * (0.5 + 0.5 * sin(phase * 1.8))
                coreR = (6.2 + CGFloat(pulse * 1.2)) * scale
                haloR = (22.0 + CGFloat(pulse * 5.0)) * scale
                let h = 0.5 + 0.5 * sin(phase * 0.7)
                colors = [.white, Color(red: 0.22 + 0.35 * h, green: 0.76 - 0.24 * h, blue: 1.0), Color(red: 0.55, green: 0.35, blue: 0.98)]
            case .failed:
                pulse = 0.58 + 0.42 * (0.5 + 0.5 * sin(phase * 2.2))
                coreR = 6.2 * scale; haloR = 21.0 * scale
                colors = [Color(red: 1, green: 0.86, blue: 0.85), Color(red: 1, green: 0.32, blue: 0.30), Color(red: 0.72, green: 0.12, blue: 0.15)]
            case .done:
                pulse = 0.56 + 0.24 * (0.5 + 0.5 * sin(phase * 0.9))
                coreR = 5.8 * scale; haloR = 19.0 * scale
                colors = [Color(red: 0.84, green: 1.0, blue: 0.91), Color(red: 0.20, green: 0.84, blue: 0.58), Color(red: 0.05, green: 0.46, blue: 0.30)]
            }

            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
                with: .radialGradient(Gradient(colors: [colors[1].opacity(0.52 * pulse), colors[2].opacity(0.18 * pulse), .clear]), center: center, startRadius: 1, endRadius: haloR)
            )
            let rx = coreR * (1 + 0.08 * CGFloat(sin(phase * 2.1)))
            let ry = coreR * (1 + 0.08 * CGFloat(cos(phase * 1.9)))
            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)),
                with: .radialGradient(Gradient(colors: colors), center: CGPoint(x: center.x - rx * 0.28, y: center.y - ry * 0.28), startRadius: 0.5, endRadius: max(rx, ry) * 1.25)
            )
        }
        .allowsHitTesting(false)
    }
}

private struct NeuralWave: View {
    let status: AgentStatus?
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            let midY = size.height / 2
            let (c1, c2, c3, speed, amp): (Color, Color, Color, Double, Double) = switch status {
            case .attention: (Color(red: 1, green: 0.68, blue: 0.16), Color(red: 1, green: 0.42, blue: 0.26), Color(red: 1, green: 0.72, blue: 0.22), 2.1, 11.5)
            case .working:   (Color(red: 0.22, green: 0.78, blue: 1.0), Color(red: 0.68, green: 0.44, blue: 1.0), Color(red: 0.18, green: 0.86, blue: 0.78), 1.5, 10.0)
            case .failed:    (Color(red: 1, green: 0.34, blue: 0.32), Color(red: 0.90, green: 0.22, blue: 0.40), Color(red: 1, green: 0.34, blue: 0.32), 1.2, 7.5)
            case .done:      (Color(red: 0.20, green: 0.84, blue: 0.58), Color(red: 0.34, green: 0.92, blue: 0.70), Color(red: 0.20, green: 0.84, blue: 0.58), 0.7, 5.5)
            case nil:        (Color.white.opacity(0.32), Color.white.opacity(0.46), Color.white.opacity(0.32), 0.5, 3.6)
            }

            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [
                    .init(color: c1.opacity(0), location: 0),
                    .init(color: c1.opacity(0.95), location: 0.28),
                    .init(color: c2.opacity(1.0), location: 0.52),
                    .init(color: c3.opacity(0.95), location: 0.76),
                    .init(color: c3.opacity(0), location: 1)
                ]),
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: size.width, y: midY)
            )

            let main = wavePath(w: size.width, midY: midY, amp: amp, phase: time * speed, freq: 2.0)
            let echo = wavePath(w: size.width, midY: midY, amp: amp * 0.72, phase: -time * speed * 0.78 + 1.4, freq: 1.7)

            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 8))
                layer.stroke(main, with: shading, style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
            }
            ctx.stroke(echo, with: shading, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            ctx.stroke(main, with: shading, style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
        }
        .allowsHitTesting(false)
    }

    private func wavePath(w: CGFloat, midY: CGFloat, amp: Double, phase: Double, freq: Double) -> Path {
        var path = Path()
        for i in 0...72 {
            let u = Double(i) / 72.0
            let env = sin(u * .pi)
            let pt = CGPoint(x: CGFloat(u) * w, y: midY + CGFloat(sin(u * .pi * 2 * freq + phase) * amp * env * env))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }
}
