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
        // 30 FPS is butter-smooth for slow ambient waves and halves GPU work
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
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

                    if let sharedProject = monitor.snapshot.sharedProjectHeader, monitor.snapshot.soloHeroSession == nil {
                        Text(sharedProject)
                            .font(.system(size: 28, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.42))
                            .padding(.top, 12)
                    }

                    Spacer(minLength: 20)

                    if monitor.snapshot.sessions.isEmpty {
                        Text("Keine aktiven Agents")
                            .font(.system(size: 56, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.48))
                    } else if let hero = monitor.snapshot.soloHeroSession {
                        SoloPosterView(
                            session: hero, now: now, time: t,
                            hovered: uiState.hoveredSessionId == hero.id,
                            onHover: { uiState.hoveredSessionId = $0 ? hero.id : nil },
                            onSelect: { onSelectSession(hero) }
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 72)
                    } else {
                        let visible = monitor.snapshot.sessions
                        let compact = visible.count >= 3
                        VStack(alignment: .leading, spacing: compact ? 42 : 60) {
                            ForEach(visible) { session in
                                MultiPosterRow(
                                    session: session, now: now, time: t, compact: compact,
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
        return monitor.snapshot.avg7dTokens > 0
            ? "\(today) · Ø\(Format.tokens(monitor.snapshot.avg7dTokens))"
            : "\(today) tok"
    }
}

private struct SoloPosterView: View {
    let session: AgentSession
    let now: Date
    let time: Double
    let hovered: Bool
    let onHover: (Bool) -> Void
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 44) {
            HStack(alignment: .center, spacing: 36) {
                LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: 2.3)
                    .frame(width: 90, height: 90)
                Text(session.primaryName)
                    .font(.system(size: 96, weight: .semibold))
                    .tracking(-2.4)
                    .foregroundStyle(hovered ? .white : session.status.titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.52)
            }

            Text(session.currentStep)
                .font(.system(size: 56, weight: session.status == .attention ? .semibold : .regular))
                .tracking(-1.0)
                .foregroundStyle(session.status.stepColor)
                .lineLimit(2)
                .minimumScaleFactor(0.72)

            HStack(alignment: .firstTextBaseline, spacing: 48) {
                Text(session.timeLabel(now: now))
                    .foregroundStyle(session.status == .attention || session.status == .failed ? Color(red: 1, green: 0.46, blue: 0.36) : (session.status == .unseenDone ? Color(red: 0.36, green: 0.90, blue: 0.60) : Color.white.opacity(0.94)))

                if session.totalAdded > 0 || session.totalDeleted > 0 {
                    HStack(spacing: 22) {
                        Text("+\(session.totalAdded)").foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50))
                        Text("−\(session.totalDeleted)").foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52))
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if session.totalFilesChanged > 0 {
                        Text("\(session.totalFilesChanged)").foregroundStyle(Color.white.opacity(0.68))
                        Text(session.totalFilesChanged == 1 ? "file" : "files")
                            .font(.system(size: 42, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.42))
                    } else {
                        Text(Format.tokens(session.tokens)).foregroundStyle(Color.white.opacity(0.68))
                        Text("tok")
                            .font(.system(size: 42, design: .monospaced))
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
}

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
                    .foregroundStyle(hovered ? .white : session.status.titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Text(subtitle)
                    .font(.system(size: compact ? 34 : 42, weight: session.status == .attention ? .medium : .regular))
                    .foregroundStyle(session.status.stepColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }

            Spacer(minLength: 24)

            Text(session.timeLabel(now: now))
                .font(.system(size: compact ? 50 : 60, weight: .semibold, design: .monospaced))
                .foregroundStyle(session.status == .attention || session.status == .failed ? Color(red: 1, green: 0.46, blue: 0.36) : (session.status == .unseenDone ? Color(red: 0.36, green: 0.90, blue: 0.60) : Color.white.opacity(0.84)))
                .lineLimit(1)
        }
    }

    private var subtitle: String {
        session.status == .working && (session.totalAdded > 0 || session.totalDeleted > 0)
            ? "\(session.currentStep)  ·  +\(session.totalAdded) −\(session.totalDeleted)"
            : session.currentStep
    }
}

private extension AgentSession {
    func timeLabel(now: Date) -> String {
        isActive ? Format.elapsed(since: startedBusyAt ?? updatedAt, now: now) : Format.relative(since: finishedAt, now: now)
    }
}

private extension AgentStatus {
    var titleColor: Color {
        switch self {
        case .attention, .failed: Color(red: 1.0, green: 0.92, blue: 0.90)
        case .unseenDone:         Color(red: 0.90, green: 1.0, blue: 0.94)
        case .working:            .white
        case .done:               Color.white.opacity(0.80)
        }
    }
    var stepColor: Color {
        switch self {
        case .attention, .failed: Color(red: 1.0, green: 0.46, blue: 0.36) // Warm coral-ember
        case .unseenDone:         Color(red: 0.36, green: 0.90, blue: 0.60) // Jade-moss
        case .working:            Color.white.opacity(0.74)
        case .done:               Color(red: 0.34, green: 0.88, blue: 0.60).opacity(0.82)
        }
    }
}

private struct LightNode: View {
    let status: AgentStatus
    let time: Double
    let seed: Double
    var scale: CGFloat = 1.0

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let p = time + seed * 0.13
            let (pulse, coreR, haloR, colors): (Double, CGFloat, CGFloat, [Color]) = {
                switch status {
                case .attention, .failed:
                    // Warm ember coral double-breath
                    let cy = p.truncatingRemainder(dividingBy: 2.2) / 2.2
                    let v = 0.62 + 0.38 * max(exp(-pow((cy - 0.16) / 0.075, 2)), exp(-pow((cy - 0.38) / 0.085, 2)))
                    return (v, (7.4 + CGFloat(v * 1.4)) * scale, (26 + CGFloat(v * 8)) * scale, [Color(red: 1, green: 0.90, blue: 0.86), Color(red: 1, green: 0.38, blue: 0.28), Color(red: 0.78, green: 0.16, blue: 0.12)])
                case .unseenDone:
                    // Calm slow botanical jade-moss breath
                    let v = 0.60 + 0.36 * (0.5 + 0.5 * sin(p * 1.1))
                    return (v, (6.4 + CGFloat(v * 1.0)) * scale, (22 + CGFloat(v * 5)) * scale, [Color(red: 0.86, green: 1, blue: 0.92), Color(red: 0.22, green: 0.86, blue: 0.56), Color(red: 0.06, green: 0.48, blue: 0.28)])
                case .working:
                    let v = 0.62 + 0.38 * (0.5 + 0.5 * sin(p * 1.8))
                    let h = 0.5 + 0.5 * sin(p * 0.7)
                    return (v, (6.2 + CGFloat(v * 1.2)) * scale, (22 + CGFloat(v * 5)) * scale, [.white, Color(red: 0.22 + 0.35 * h, green: 0.76 - 0.24 * h, blue: 1), Color(red: 0.55, green: 0.35, blue: 0.98)])
                case .done:
                    return (0.56 + 0.24 * (0.5 + 0.5 * sin(p * 0.9)), 5.8 * scale, 19 * scale, [Color(red: 0.84, green: 1, blue: 0.91), Color(red: 0.20, green: 0.84, blue: 0.58), Color(red: 0.05, green: 0.46, blue: 0.30)])
                }
            }()

            ctx.fill(Path(ellipseIn: CGRect(x: c.x - haloR, y: c.y - haloR, width: haloR * 2, height: haloR * 2)),
                     with: .radialGradient(Gradient(colors: [colors[1].opacity(0.52 * pulse), colors[2].opacity(0.18 * pulse), .clear]), center: c, startRadius: 1, endRadius: haloR))
            let rx = coreR * (1 + 0.08 * CGFloat(sin(p * 2.1))), ry = coreR * (1 + 0.08 * CGFloat(cos(p * 1.9)))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)),
                     with: .radialGradient(Gradient(colors: colors), center: CGPoint(x: c.x - rx * 0.28, y: c.y - ry * 0.28), startRadius: 0.5, endRadius: max(rx, ry) * 1.25))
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
            case .attention, .failed: (Color(red: 1, green: 0.40, blue: 0.28), Color(red: 0.95, green: 0.24, blue: 0.26), Color(red: 1, green: 0.46, blue: 0.30), 2.0, 11.0)
            case .unseenDone:         (Color(red: 0.20, green: 0.86, blue: 0.56), Color(red: 0.36, green: 0.94, blue: 0.68), Color(red: 0.20, green: 0.86, blue: 0.56), 0.7, 6.2)
            case .working:            (Color(red: 0.22, green: 0.78, blue: 1), Color(red: 0.68, green: 0.44, blue: 1), Color(red: 0.18, green: 0.86, blue: 0.78), 1.5, 10.0)
            case .done:               (Color(red: 0.20, green: 0.84, blue: 0.58), Color(red: 0.34, green: 0.92, blue: 0.70), Color(red: 0.20, green: 0.84, blue: 0.58), 0.7, 5.5)
            case nil:                 (Color.white.opacity(0.32), Color.white.opacity(0.46), Color.white.opacity(0.32), 0.5, 3.6)
            }
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [.init(color: c1.opacity(0), location: 0), .init(color: c1.opacity(0.95), location: 0.28), .init(color: c2, location: 0.52), .init(color: c3.opacity(0.95), location: 0.76), .init(color: c3.opacity(0), location: 1)]),
                startPoint: CGPoint(x: 0, y: midY), endPoint: CGPoint(x: size.width, y: midY)
            )
            func wave(_ a: Double, _ ph: Double, _ f: Double) -> Path {
                Path { path in
                    for i in 0...64 {
                        let u = Double(i) / 64, env = sin(u * .pi)
                        let pt = CGPoint(x: CGFloat(u) * size.width, y: midY + CGFloat(sin(u * .pi * 2 * f + ph) * a * env * env))
                        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
            }
            let main = wave(amp, time * speed, 2.0), echo = wave(amp * 0.72, -time * speed * 0.78 + 1.4, 1.7)
            ctx.drawLayer { l in l.addFilter(.blur(radius: 8)); l.stroke(main, with: shading, style: StrokeStyle(lineWidth: 6.5, lineCap: .round)) }
            ctx.stroke(echo, with: shading, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            ctx.stroke(main, with: shading, style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
        }
        .allowsHitTesting(false)
    }
}
