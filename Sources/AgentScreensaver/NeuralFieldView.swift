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
                        .frame(width: 560, height: 52)
                        .padding(.top, 42)

                    Spacer(minLength: 20)

                    if monitor.snapshot.sessions.isEmpty {
                        Text("Keine aktiven Agents")
                            .font(.system(size: 42, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.46))
                    } else if let hero = monitor.snapshot.soloHeroSession {
                        SoloFocusView(
                            session: hero,
                            finishedOthers: monitor.snapshot.soloSecondaryFinished,
                            now: now,
                            time: t,
                            hovered: uiState.hoveredSessionId == hero.id,
                            onHover: { uiState.hoveredSessionId = $0 ? hero.id : nil },
                            onSelect: { onSelectSession(hero) }
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 68)
                    } else {
                        VStack(alignment: .leading, spacing: 44) {
                            ForEach(monitor.snapshot.sessions.prefix(3)) { session in
                                SessionRow(
                                    session: session,
                                    now: now,
                                    time: t,
                                    hovered: uiState.hoveredSessionId == session.id
                                )
                                .contentShape(Rectangle())
                                .onHover { uiState.hoveredSessionId = $0 ? session.id : nil }
                                .onTapGesture { onSelectSession(session) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 68)
                    }

                    Spacer(minLength: 20)

                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.clockFmt.string(from: now))
                            .font(.system(size: 40, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.68))

                        Spacer()

                        if let toast = uiState.brightnessToast {
                            Text(toast)
                                .font(.system(size: 22, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.70))
                        }

                        Spacer()

                        Text(footerTokenText)
                            .font(.system(size: 26, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.48))
                    }
                    .padding(.horizontal, 68)
                    .padding(.bottom, 40)
                }
                .offset(x: sin(t / 38) * 5, y: cos(t / 52) * 4)
            }
        }
        .background(Color.black)
    }

    private var footerTokenText: String {
        let today = Format.tokens(monitor.snapshot.todayTokens)
        if monitor.snapshot.avg7dTokens > 0 {
            return "\(today) heute · Ø \(Format.tokens(monitor.snapshot.avg7dTokens)) (7d)"
        }
        return "\(today) tok heute"
    }
}

// MARK: - Full-Screen 10-Foot Solo Focus (readable from 3–4 meters on a 13–14" screen)

private struct SoloFocusView: View {
    let session: AgentSession
    let finishedOthers: [AgentSession]
    let now: Date
    let time: Double
    let hovered: Bool
    let onHover: (Bool) -> Void
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 44) {
            // Giant Hero Header
            HStack(alignment: .top, spacing: 30) {
                LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: 1.9)
                    .frame(width: 76, height: 76)
                    .padding(.top, 6)

                VStack(alignment: .leading, spacing: 10) {
                    Text(session.primaryName)
                        .font(.system(size: 72, weight: .semibold))
                        .tracking(-1.6)
                        .foregroundStyle(hovered ? .white : titleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)

                    if let sub = session.secondaryTitle {
                        Text(sub)
                            .font(.system(size: 30, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.64))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }

                    // Bold, high-contrast summary line
                    HStack(spacing: 18) {
                        Text(timeText)
                            .foregroundStyle(session.status == .attention ? Color(red: 1, green: 0.76, blue: 0.36) : Color.white.opacity(0.84))

                        if session.totalFilesChanged > 0 {
                            Text("·").foregroundStyle(Color.white.opacity(0.28))
                            Text("\(session.totalFilesChanged) \(session.totalFilesChanged == 1 ? "Datei" : "Dateien")")
                                .foregroundStyle(Color.white.opacity(0.74))
                        }

                        if session.totalAdded > 0 || session.totalDeleted > 0 {
                            Text("·").foregroundStyle(Color.white.opacity(0.28))
                            HStack(spacing: 10) {
                                Text("+\(session.totalAdded)")
                                    .foregroundStyle(Color(red: 0.32, green: 0.92, blue: 0.55))
                                Text("−\(session.totalDeleted)")
                                    .foregroundStyle(Color(red: 1.0, green: 0.48, blue: 0.56))
                            }
                        }

                        Text("·").foregroundStyle(Color.white.opacity(0.28))
                        Text("\(Format.tokens(session.tokens)) tok")
                            .foregroundStyle(Color.white.opacity(0.68))
                    }
                    .font(.system(size: 30, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 6)
                }
            }

            // Full-width two-column couch layout (zero cards, zero borders)
            HStack(alignment: .top, spacing: 56) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("VERLAUF")
                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                        .tracking(2.2)
                        .foregroundStyle(Color.white.opacity(0.42))

                    let steps = Array((session.activityTrail.isEmpty ? [session.currentStep] : session.activityTrail).prefix(3))
                    ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            if idx == 0 && session.isActive {
                                Circle()
                                    .fill(session.status == .attention ? Color(red: 1, green: 0.68, blue: 0.14) : Color(red: 0.25, green: 0.82, blue: 1.0))
                                    .frame(width: 11, height: 11)
                                    .shadow(color: (session.status == .attention ? Color.orange : Color.cyan).opacity(0.9), radius: 7)
                                    .offset(y: -2)
                            }
                            Text(step)
                                .font(.system(size: idx == 0 ? 32 : (idx == 1 ? 26 : 24), weight: idx == 0 ? .medium : .regular))
                                .foregroundStyle(trailColor(index: idx))
                                .lineLimit(idx == 0 ? 2 : 1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !session.fileDiffs.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("DATEIEN")
                            .font(.system(size: 16, weight: .medium, design: .monospaced))
                            .tracking(2.2)
                            .foregroundStyle(Color.white.opacity(0.42))

                        ForEach(Array(session.fileDiffs.prefix(4).enumerated()), id: \.element.id) { idx, f in
                            HStack(spacing: 16) {
                                Text(f.name)
                                    .font(.system(size: 24, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(idx == 0 ? 0.88 : 0.64))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 10)
                                HStack(spacing: 10) {
                                    Text("+\(f.added)")
                                        .foregroundStyle(Color(red: 0.32, green: 0.92, blue: 0.55).opacity(0.92))
                                    Text("−\(f.deleted)")
                                        .foregroundStyle(Color(red: 1.0, green: 0.48, blue: 0.56).opacity(0.86))
                                }
                                .font(.system(size: 22, weight: .medium, design: .monospaced))
                            }
                        }

                        let extra = session.totalFilesChanged - min(4, session.fileDiffs.count)
                        if extra > 0 {
                            Text("+ \(extra) weitere \(extra == 1 ? "Datei" : "Dateien")")
                                .font(.system(size: 20, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.40))
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                }
            }

            if !finishedOthers.isEmpty {
                let summary = finishedOthers.prefix(2).map {
                    "● \($0.primaryName) fertig \(Format.relative(since: $0.finishedAt, now: now))"
                }.joined(separator: "     ")
                Text(summary)
                    .font(.system(size: 22, design: .monospaced))
                    .foregroundStyle(Color(red: 0.43, green: 0.92, blue: 0.68).opacity(0.68))
            }
        }
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture(perform: onSelect)
    }

    private var titleColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.96, blue: 0.90)
        case .working:   return Color.white.opacity(0.96)
        case .failed:    return Color(red: 1.0, green: 0.72, blue: 0.70)
        case .done:      return Color.white.opacity(0.84)
        }
    }

    private func trailColor(index: Int) -> Color {
        if index == 0 && session.status == .attention {
            return Color(red: 1.0, green: 0.76, blue: 0.36)
        }
        let opacities = [0.95, 0.64, 0.42]
        return Color.white.opacity(opacities[min(index, opacities.count - 1)])
    }

    private var timeText: String {
        session.isActive
            ? Format.elapsed(since: session.startedBusyAt ?? session.updatedAt, now: now)
            : Format.relative(since: session.finishedAt, now: now)
    }
}

// MARK: - Full-Screen Multi-Session Row (2–3 sessions, 3–4m readable)

private struct SessionRow: View {
    let session: AgentSession
    let now: Date
    let time: Double
    let hovered: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: 1.55)
                .frame(width: 60, height: 60)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(session.primaryName)
                        .font(.system(size: session.status == .attention ? 56 : 50, weight: .semibold))
                        .tracking(-1.1)
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)

                    if let sub = session.secondaryTitle {
                        Text(sub)
                            .font(.system(size: 24))
                            .foregroundStyle(Color.white.opacity(hovered ? 0.66 : 0.48))
                            .lineLimit(1)
                    }
                }

                Text(session.currentStep)
                    .font(.system(size: 30, weight: session.status == .attention ? .medium : .regular))
                    .foregroundStyle(stepColor)
                    .lineLimit(2)

                if !session.editedFiles.isEmpty {
                    Text(session.editedFiles.joined(separator: "  ·  "))
                        .font(.system(size: 21, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.46))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 28)

            VStack(alignment: .trailing, spacing: 6) {
                Text(timeText)
                    .font(.system(size: 32, weight: .medium, design: .monospaced))
                    .foregroundStyle(timeColor)
                Text("\(Format.tokens(session.tokens)) tok")
                    .font(.system(size: 22, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.46))
            }
            .padding(.top, 8)
        }
    }

    private var titleColor: Color {
        if hovered { return .white }
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.96, blue: 0.90)
        case .working:   return Color.white.opacity(0.95)
        case .failed:    return Color(red: 1.0, green: 0.72, blue: 0.70)
        case .done:      return Color.white.opacity(0.74)
        }
    }

    private var stepColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.76, blue: 0.36)
        case .working:   return Color.white.opacity(0.78)
        case .failed:    return Color(red: 1.0, green: 0.48, blue: 0.45)
        case .done:      return Color(red: 0.45, green: 0.90, blue: 0.65).opacity(0.82)
        }
    }

    private var timeColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.76, blue: 0.36)
        case .working:   return Color.white.opacity(0.76)
        case .failed:    return Color(red: 1.0, green: 0.50, blue: 0.48)
        case .done:      return Color.white.opacity(0.52)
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
                pulse = 0.58 + 0.42 * beat
                coreR = (7.2 + CGFloat(pulse * 1.4)) * scale
                haloR = (26.0 + CGFloat(pulse * 8.0)) * scale
                colors = [Color(red: 1, green: 0.94, blue: 0.80), Color(red: 1, green: 0.65, blue: 0.12), Color(red: 0.95, green: 0.34, blue: 0.10)]
            case .working:
                pulse = 0.58 + 0.42 * (0.5 + 0.5 * sin(phase * 1.8))
                coreR = (5.8 + CGFloat(pulse * 1.2)) * scale
                haloR = (21.0 + CGFloat(pulse * 5.0)) * scale
                let h = 0.5 + 0.5 * sin(phase * 0.7)
                colors = [Color(red: 0.88, green: 0.97, blue: 1), Color(red: 0.22 + 0.35 * h, green: 0.75 - 0.25 * h, blue: 0.98), Color(red: 0.55, green: 0.35, blue: 0.95)]
            case .failed:
                pulse = 0.55 + 0.45 * (0.5 + 0.5 * sin(phase * 2.2))
                coreR = 6.0 * scale; haloR = 20.0 * scale
                colors = [Color(red: 1, green: 0.85, blue: 0.84), Color(red: 1, green: 0.32, blue: 0.30), Color(red: 0.70, green: 0.12, blue: 0.15)]
            case .done:
                pulse = 0.52 + 0.25 * (0.5 + 0.5 * sin(phase * 0.9))
                coreR = 5.4 * scale; haloR = 17.0 * scale
                colors = [Color(red: 0.82, green: 0.98, blue: 0.89), Color(red: 0.20, green: 0.82, blue: 0.56), Color(red: 0.05, green: 0.45, blue: 0.30)]
            }

            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
                with: .radialGradient(Gradient(colors: [colors[1].opacity(0.48 * pulse), colors[2].opacity(0.15 * pulse), .clear]), center: center, startRadius: 1, endRadius: haloR)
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
            case .attention: (Color(red: 1, green: 0.68, blue: 0.16), Color(red: 1, green: 0.42, blue: 0.26), Color(red: 1, green: 0.72, blue: 0.22), 2.1, 10.5)
            case .working:   (Color(red: 0.22, green: 0.75, blue: 0.98), Color(red: 0.66, green: 0.42, blue: 0.98), Color(red: 0.18, green: 0.84, blue: 0.76), 1.5, 9.2)
            case .failed:    (Color(red: 1, green: 0.34, blue: 0.32), Color(red: 0.90, green: 0.22, blue: 0.40), Color(red: 1, green: 0.34, blue: 0.32), 1.2, 6.8)
            case .done:      (Color(red: 0.20, green: 0.82, blue: 0.56), Color(red: 0.32, green: 0.90, blue: 0.68), Color(red: 0.20, green: 0.82, blue: 0.56), 0.7, 5.0)
            case nil:        (Color.white.opacity(0.28), Color.white.opacity(0.40), Color.white.opacity(0.28), 0.5, 3.2)
            }

            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [
                    .init(color: c1.opacity(0), location: 0),
                    .init(color: c1.opacity(0.95), location: 0.28),
                    .init(color: c2.opacity(1.0), location: 0.52),
                    .init(color: c3.opacity(0.9), location: 0.76),
                    .init(color: c3.opacity(0), location: 1)
                ]),
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: size.width, y: midY)
            )

            let main = wavePath(w: size.width, midY: midY, amp: amp, phase: time * speed, freq: 2.0)
            let echo = wavePath(w: size.width, midY: midY, amp: amp * 0.72, phase: -time * speed * 0.78 + 1.4, freq: 1.7)

            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 7))
                layer.stroke(main, with: shading, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
            }
            ctx.stroke(echo, with: shading, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            ctx.stroke(main, with: shading, style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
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
