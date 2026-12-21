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
                        .frame(width: 420, height: 44)
                        .padding(.top, 52)

                    Spacer(minLength: 24)

                    if monitor.snapshot.sessions.isEmpty {
                        Text("Keine aktiven Agents")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.28))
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
                        .frame(maxWidth: 1120)
                        .padding(.horizontal, 64)
                    } else {
                        VStack(alignment: .leading, spacing: 42) {
                            ForEach(monitor.snapshot.sessions) { session in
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
                        .frame(maxWidth: 1080)
                        .padding(.horizontal, 64)
                    }

                    Spacer(minLength: 24)

                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.clockFmt.string(from: now))
                            .font(.system(size: 26, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.42))

                        Spacer()

                        if let toast = uiState.brightnessToast {
                            Text(toast)
                                .font(.system(size: 16, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.50))
                        }

                        Spacer()

                        Text(footerTokenText)
                            .font(.system(size: 18, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.26))
                    }
                    .padding(.horizontal, 64)
                    .padding(.bottom, 38)
                }
                .offset(x: sin(t / 38) * 6, y: cos(t / 52) * 5)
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

// MARK: - Adaptive Solo Focus (3–4m couch-readable, zero cards/chips)

private struct SoloFocusView: View {
    let session: AgentSession
    let finishedOthers: [AgentSession]
    let now: Date
    let time: Double
    let hovered: Bool
    let onHover: (Bool) -> Void
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            // Hero Header
            HStack(alignment: .top, spacing: 26) {
                LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: 1.35)
                    .frame(width: 54, height: 54)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 8) {
                    Text(session.primaryName)
                        .font(.system(size: 46, weight: .medium))
                        .tracking(-1.0)
                        .foregroundStyle(hovered ? .white : titleColor)
                        .lineLimit(1)

                    if let sub = session.secondaryTitle {
                        Text(sub)
                            .font(.system(size: 22))
                            .foregroundStyle(Color.white.opacity(0.44))
                            .lineLimit(1)
                    }

                    // Single crisp couch-readable summary line
                    HStack(spacing: 14) {
                        Text(timeText)
                            .foregroundStyle(session.status == .attention ? Color(red: 1, green: 0.74, blue: 0.36).opacity(0.88) : Color.white.opacity(0.56))

                        if session.totalFilesChanged > 0 {
                            Text("·").foregroundStyle(Color.white.opacity(0.20))
                            Text("\(session.totalFilesChanged) \(session.totalFilesChanged == 1 ? "Datei" : "Dateien")")
                                .foregroundStyle(Color.white.opacity(0.50))
                        }

                        if session.totalAdded > 0 || session.totalDeleted > 0 {
                            Text("·").foregroundStyle(Color.white.opacity(0.20))
                            HStack(spacing: 8) {
                                Text("+\(session.totalAdded)")
                                    .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50).opacity(0.82))
                                Text("−\(session.totalDeleted)")
                                    .foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52).opacity(0.76))
                            }
                        }

                        Text("·").foregroundStyle(Color.white.opacity(0.20))
                        Text("\(Format.tokens(session.tokens)) tok")
                            .foregroundStyle(Color.white.opacity(0.44))
                    }
                    .font(.system(size: 20, design: .monospaced))
                    .padding(.top, 4)
                }
            }

            // Two quiet borderless columns: Fading Activity Trail + Changed Files with Diffs
            HStack(alignment: .top, spacing: 56) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("VERLAUF")
                        .font(.system(size: 13, design: .monospaced))
                        .tracking(1.8)
                        .foregroundStyle(Color.white.opacity(0.24))

                    let steps = session.activityTrail.isEmpty ? [session.currentStep] : session.activityTrail
                    ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                        HStack(spacing: 11) {
                            if idx == 0 && session.isActive {
                                Circle()
                                    .fill(session.status == .attention ? Color(red: 1, green: 0.65, blue: 0.12) : Color(red: 0.22, green: 0.75, blue: 0.98))
                                    .frame(width: 8, height: 8)
                                    .shadow(color: (session.status == .attention ? Color.orange : Color.cyan).opacity(0.85), radius: 6)
                            }
                            Text(step)
                                .font(.system(size: idx == 0 ? 22 : 20, weight: idx == 0 ? .medium : .regular))
                                .foregroundStyle(trailColor(index: idx))
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !session.fileDiffs.isEmpty {
                    VStack(alignment: .leading, spacing: 13) {
                        Text("GEÄNDERTE DATEIEN")
                            .font(.system(size: 13, design: .monospaced))
                            .tracking(1.8)
                            .foregroundStyle(Color.white.opacity(0.24))

                        ForEach(Array(session.fileDiffs.enumerated()), id: \.element.id) { idx, f in
                            HStack(spacing: 14) {
                                Text(f.name)
                                    .font(.system(size: 18, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(idx == 0 ? 0.76 : 0.48))
                                    .lineLimit(1)
                                Spacer(minLength: 10)
                                HStack(spacing: 9) {
                                    Text("+\(f.added)")
                                        .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.50).opacity(0.78))
                                    Text("−\(f.deleted)")
                                        .foregroundStyle(Color(red: 0.98, green: 0.44, blue: 0.52).opacity(0.72))
                                }
                                .font(.system(size: 16.5, design: .monospaced))
                            }
                        }

                        let extra = session.totalFilesChanged - session.fileDiffs.count
                        if extra > 0 {
                            Text("+ \(extra) weitere \(extra == 1 ? "Datei" : "Dateien")")
                                .font(.system(size: 15, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.22))
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: 440, alignment: .leading)
                }
            }
            .padding(.leading, 80)

            // Whisper-quiet line for any recently finished secondary sessions
            if !finishedOthers.isEmpty {
                let summary = finishedOthers.prefix(2).map {
                    "● \($0.primaryName) fertig \(Format.relative(since: $0.finishedAt, now: now))"
                }.joined(separator: "     ")
                Text(summary)
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(Color(red: 0.43, green: 0.90, blue: 0.68).opacity(0.46))
                    .padding(.leading, 80)
            }
        }
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture(perform: onSelect)
    }

    private var titleColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.96, blue: 0.90)
        case .working:   return Color.white.opacity(0.92)
        case .failed:    return Color(red: 1.0, green: 0.72, blue: 0.70).opacity(0.88)
        case .done:      return Color.white.opacity(0.72)
        }
    }

    private func trailColor(index: Int) -> Color {
        if index == 0 && session.status == .attention {
            return Color(red: 1.0, green: 0.74, blue: 0.36)
        }
        let opacities = [0.86, 0.46, 0.28, 0.16]
        return Color.white.opacity(opacities[min(index, opacities.count - 1)])
    }

    private var timeText: String {
        session.isActive
            ? Format.elapsed(since: session.startedBusyAt ?? session.updatedAt, now: now)
            : Format.relative(since: session.finishedAt, now: now)
    }
}

// MARK: - Compact Multi-Session Row (2+ sessions, 3–4m readable)

private struct SessionRow: View {
    let session: AgentSession
    let now: Date
    let time: Double
    let hovered: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 26) {
            LightNode(status: session.status, time: time, seed: Double(abs(session.id.hashValue % 100)), scale: 1.2)
                .frame(width: 46, height: 46)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(session.primaryName)
                        .font(.system(size: session.status == .attention ? 38 : 34, weight: .medium))
                        .tracking(-0.7)
                        .foregroundStyle(titleColor)
                        .lineLimit(1)

                    if let sub = session.secondaryTitle {
                        Text(sub)
                            .font(.system(size: 19))
                            .foregroundStyle(Color.white.opacity(hovered ? 0.48 : 0.30))
                            .lineLimit(1)
                    }
                }

                Text(session.currentStep)
                    .font(.system(size: 21, weight: session.status == .attention ? .medium : .regular))
                    .foregroundStyle(stepColor)
                    .lineLimit(2)

                if !session.editedFiles.isEmpty {
                    Text(session.editedFiles.joined(separator: "  ·  "))
                        .font(.system(size: 16, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.28))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 24)

            VStack(alignment: .trailing, spacing: 4) {
                Text(timeText)
                    .font(.system(size: 20, design: .monospaced))
                    .foregroundStyle(timeColor)
                Text("\(Format.tokens(session.tokens)) tok")
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.24))
            }
            .padding(.top, 6)
        }
    }

    private var titleColor: Color {
        if hovered { return .white }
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
        case .working:   return Color.white.opacity(0.54)
        case .failed:    return Color(red: 1.0, green: 0.45, blue: 0.42).opacity(0.85)
        case .done:      return Color(red: 0.45, green: 0.86, blue: 0.62).opacity(0.62)
        }
    }

    private var timeColor: Color {
        switch session.status {
        case .attention: return Color(red: 1.0, green: 0.74, blue: 0.36).opacity(0.80)
        case .working:   return Color.white.opacity(0.46)
        case .failed:    return Color(red: 1.0, green: 0.48, blue: 0.45).opacity(0.62)
        case .done:      return Color.white.opacity(0.30)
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
                pulse = 0.55 + 0.45 * beat
                coreR = (7.0 + CGFloat(pulse * 1.4)) * scale
                haloR = (26.0 + CGFloat(pulse * 8.0)) * scale
                colors = [Color(red: 1, green: 0.94, blue: 0.80), Color(red: 1, green: 0.65, blue: 0.12), Color(red: 0.95, green: 0.34, blue: 0.10)]
            case .working:
                pulse = 0.55 + 0.45 * (0.5 + 0.5 * sin(phase * 1.8))
                coreR = (5.6 + CGFloat(pulse * 1.2)) * scale
                haloR = (21.0 + CGFloat(pulse * 5.0)) * scale
                let h = 0.5 + 0.5 * sin(phase * 0.7)
                colors = [Color(red: 0.88, green: 0.97, blue: 1), Color(red: 0.22 + 0.35 * h, green: 0.75 - 0.25 * h, blue: 0.98), Color(red: 0.55, green: 0.35, blue: 0.95)]
            case .failed:
                pulse = 0.5 + 0.5 * (0.5 + 0.5 * sin(phase * 2.2))
                coreR = 5.8 * scale; haloR = 20.0 * scale
                colors = [Color(red: 1, green: 0.85, blue: 0.84), Color(red: 1, green: 0.32, blue: 0.30), Color(red: 0.70, green: 0.12, blue: 0.15)]
            case .done:
                pulse = 0.45 + 0.25 * (0.5 + 0.5 * sin(phase * 0.9))
                coreR = 5.0 * scale; haloR = 17.0 * scale
                colors = [Color(red: 0.82, green: 0.98, blue: 0.89), Color(red: 0.20, green: 0.82, blue: 0.56), Color(red: 0.05, green: 0.45, blue: 0.30)]
            }

            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
                with: .radialGradient(Gradient(colors: [colors[1].opacity(0.45 * pulse), colors[2].opacity(0.14 * pulse), .clear]), center: center, startRadius: 1, endRadius: haloR)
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
            case .attention: (Color(red: 1, green: 0.68, blue: 0.16), Color(red: 1, green: 0.42, blue: 0.26), Color(red: 1, green: 0.72, blue: 0.22), 2.1, 8.2)
            case .working:   (Color(red: 0.22, green: 0.75, blue: 0.98), Color(red: 0.66, green: 0.42, blue: 0.98), Color(red: 0.18, green: 0.84, blue: 0.76), 1.5, 7.2)
            case .failed:    (Color(red: 1, green: 0.34, blue: 0.32), Color(red: 0.90, green: 0.22, blue: 0.40), Color(red: 1, green: 0.34, blue: 0.32), 1.2, 5.2)
            case .done:      (Color(red: 0.20, green: 0.82, blue: 0.56), Color(red: 0.32, green: 0.90, blue: 0.68), Color(red: 0.20, green: 0.82, blue: 0.56), 0.7, 3.8)
            case nil:        (Color.white.opacity(0.22), Color.white.opacity(0.32), Color.white.opacity(0.22), 0.5, 2.4)
            }

            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [
                    .init(color: c1.opacity(0), location: 0),
                    .init(color: c1.opacity(0.9), location: 0.28),
                    .init(color: c2.opacity(0.95), location: 0.52),
                    .init(color: c3.opacity(0.85), location: 0.76),
                    .init(color: c3.opacity(0), location: 1)
                ]),
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: size.width, y: midY)
            )

            let main = wavePath(w: size.width, midY: midY, amp: amp, phase: time * speed, freq: 2.0)
            let echo = wavePath(w: size.width, midY: midY, amp: amp * 0.72, phase: -time * speed * 0.78 + 1.4, freq: 1.7)

            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 6))
                layer.stroke(main, with: shading, style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
            }
            ctx.stroke(echo, with: shading, style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            ctx.stroke(main, with: shading, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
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
