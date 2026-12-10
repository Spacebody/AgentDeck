import SwiftUI

enum DashboardStyle {
    static let background = Color(hex: 0x101315)
    static let accent = Color(hex: 0x9be4cd)
}

struct DashboardHeading: View {
    let text: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(.system(size: 13, weight: .semibold))
            if let count { Text("\(count)").foregroundStyle(Theme.ink3).monospacedDigit() }
            Spacer(minLength: 0)
        }.foregroundStyle(Theme.ink).font(.system(size: 12))
    }
}

struct SessionActivityLabel: View {
    let status: String
    let tool: String
    @ObservedObject private var palette = AgentColors.shared
    var body: some View {
        HStack(spacing: 5) {
            if status == "busy" {
                let color = Brand(rawValue: tool)?.accent ?? Theme.ok
                SessionActivityDot(color: color, size: 6)
            }
            Text(L(status == "busy" ? "active.busy" : "active.idle"))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink2)
        }.fixedSize()
    }
}

struct SessionActivityDot: View {
    let color: Color
    let size: CGFloat
    @Environment(\.flatCard) private var flat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if GlassRender.useNativeEffect && !flat && !reduceMotion {
                Lamp(color: color)
            } else {
                Circle().fill(color).shadow(color: color.opacity(0.65), radius: 2)
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Lamp: NSViewRepresentable {
        let color: Color
        func makeNSView(context: Context) -> ActivityLampView { ActivityLampView() }
        func updateNSView(_ view: ActivityLampView, context: Context) {
            view.setColor(NSColor(color).cgColor)
        }
    }
}

// Keep the repeating animation off the layout layer when rows move or resize.
final class ActivityLampView: NSView {
    let dot = CALayer()

    func setColor(_ color: CGColor) {
        wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dot.superlayer == nil { layer?.addSublayer(dot) }
        dot.backgroundColor = color
        dot.shadowColor = color
        dot.shadowOpacity = 0.65
        dot.shadowRadius = 2
        dot.shadowOffset = .zero
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = bounds
        dot.cornerRadius = bounds.width / 2
        dot.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            dot.removeAnimation(forKey: "breath")
            return
        }
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = 1
        breath.toValue = 0.35
        breath.duration = 0.8
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(breath, forKey: "breath")
    }
}

enum SessionRowLayout {
    static let badge: CGFloat = 26
    static let inset: CGFloat = 9
    static let trailing: CGFloat = 126
}

/// Keep the status in the same column, whether or not a session can be opened.
struct ActiveSessionAccessory: View {
    let session: ActiveSession
    let performanceRequest: SessionPerformanceRequest
    let showsOpen: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            VStack(alignment: .trailing, spacing: 5) {
                if let status = session.status, ["busy", "idle"].contains(status) {
                    SessionActivityLabel(status: status, tool: session.tool)
                }
                if session.status == "busy" {
                    SessionSpeedView(request: performanceRequest, compactWidth: nil, currentTurnOnly: true)
                }
            }
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11)).foregroundStyle(Theme.ink3)
                .opacity(showsOpen ? 1 : 0).accessibilityHidden(true)
        }
    }
}

struct DashboardActiveList: View {
    let sessions: [ActiveSession]
    var showsHeading = true
    var onOpen: (ActiveSession) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsHeading { DashboardHeading(text: L("active.running", ["n": "\(sessions.count)"])) }
            ForEach(Array(sessions.enumerated()), id: \.offset) { _, session in
                Button { onOpen(session) } label: {
                    HStack(alignment: .top, spacing: 9) {
                        SessionIcon(tool: session.tool, badgeSize: SessionRowLayout.badge)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(session.title ?? session.project ?? session.cwd ?? session.tool)
                                .font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Text(session.cwd ?? session.tool).font(.system(size: 10))
                                .foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        ActiveSessionAccessory(session: session, performanceRequest: session.performanceRequest,
                                               showsOpen: SessionTools.canFocus(session.tool))
                            .frame(width: SessionRowLayout.trailing, alignment: .trailing)
                    }.frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
                        .padding(.horizontal, SessionRowLayout.inset).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!SessionTools.canFocus(session.tool))
                    .help(SessionTools.canFocus(session.tool) ? L("v3.open") : "")
            }
        }
    }
}

struct DashboardDoneList: View {
    let events: [DoneEvent]
    var onOpen: (DoneEvent) -> Void
    @State private var expanded: Set<String> = []
    private var groups: [(String, [DoneEvent])] {
        Dictionary(grouping: events, by: { $0.cwd ?? $0.project ?? "" })
            .map { ($0.key, $0.value.sorted { $0.ts > $1.ts }) }
            .sorted { ($0.1.first?.ts ?? 0) > ($1.1.first?.ts ?? 0) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DashboardHeading(text: L("done.recent"))
            ForEach(groups, id: \.0) { path, items in
                VStack(alignment: .leading, spacing: 5) {
                    Button {
                        if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "folder").foregroundStyle(Theme.ink3)
                            Text(items.first?.project ?? URL(fileURLWithPath: path).lastPathComponent)
                                .lineLimit(1).truncationMode(.middle)
                            Text("\(items.count)").foregroundStyle(Theme.ink3)
                            Spacer()
                            Image(systemName: expanded.contains(path) ? "chevron.down" : "chevron.right")
                        }.font(.system(size: 12, weight: .medium)).padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    ForEach(Array((expanded.contains(path) ? items : Array(items.prefix(1))).enumerated()), id: \.offset) { _, event in
                        Button { onOpen(event) } label: {
                            HStack(spacing: 8) {
                                SessionIcon(tool: event.tool)
                                Text(event.title ?? "").font(.system(size: 11)).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(Fmt.relative(Date(timeIntervalSince1970: event.ts)))
                                    .font(.system(size: 10)).foregroundStyle(Theme.ink3)
                            }.padding(.vertical, 7).padding(.leading, 22).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!SessionTools.canFocus(event.tool))
                    }
                }
                Divider().opacity(0.4)
            }
        }
    }
}

struct QuotaAmountRows: View {
    let amounts: [QuotaAmount]
    var body: some View {
        ForEach(amounts) { item in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.label ?? item.id)
                    Spacer(minLength: 4)
                    Text(L("quota.amountRemaining", ["n": item.remaining.formatted()])).monospacedDigit()
                }
                if let date = item.resetsAt?.date {
                    Text(Fmt.countdown(date)).foregroundStyle(Theme.ink3)
                }
            }.font(.system(size: 11))
        }
    }
}

struct UnavailableQuotaRows: View {
    let node: QuotaNode
    var body: some View {
        ForEach(node.unavailableWindows ?? []) { window in
            Text((window.label ?? window.id) + " · " + L(window.status == "expired" ? "quota.nextCycle" : "quota.unknownValue"))
                .font(.caption).foregroundStyle(Theme.ink3)
        }
    }
}

struct DashboardQuota: View {
    @ObservedObject private var palette = AgentColors.shared
    let brand: Brand
    let node: QuotaNode
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
            HStack(spacing: 6) {
                BrandGlyph(brand: brand, glyph: compact ? 14 : MiniDonut.defaultDiameter)
                Text(brand.rawValue == "qoder_cn" ? "Qoder CN" : brand.rawValue.capitalized)
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
            }
            if let account = node.account, !account.isEmpty {
                Text(account).font(.system(size: 10)).foregroundStyle(Theme.ink3)
                    .lineLimit(1).truncationMode(.middle).help(account)
            }
            ForEach(node.displayWindows) { window in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(window.displayLabel).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text("\(Int(window.usedPercent.rounded()))%")
                            .font(.system(size: 14, weight: .semibold)).monospacedDigit().fixedSize()
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule().fill(window.usedPercent >= 95 ? Theme.danger : window.usedPercent >= 80 ? Theme.warn :
                                brand.accent)
                                .frame(width: proxy.size.width * min(100, max(0, window.usedPercent)) / 100)
                        }
                    }.frame(height: 5)
                    if !compact, let date = window.resetsAt?.date {
                        Text(Fmt.countdown(date)).font(.system(size: 10)).foregroundStyle(Theme.ink3)
                    }
                    if let stamp = window.sampledAt, stamp != node.sampledAt, let date = Fmt.parseISO(stamp) {
                        Text(L("quota.sampledAt", ["time": Fmt.relative(date)]))
                            .font(.caption).foregroundStyle(Theme.ink3)
                    }
                }
            }
            UnavailableQuotaRows(node: node)
            QuotaAmountRows(amounts: node.remainingAmounts ?? [])
            if brand == .antigravity, node.hidden != true, let state = node.samplingSetup, state != .ready {
                AntigravitySamplingView(state: state)
            } else if node.displayWindows.isEmpty && (node.remainingAmounts ?? []).isEmpty && (node.unavailableWindows ?? []).isEmpty {
                Text(L(node.hidden == true ? "quota.loading" : node.noQuota == true ? (brand == .antigravity ? "quota.noAntigravitySample" : "quota.noQuota") : node.ok == true ? "quota.noOther" : "quota.fetchFailed"))
                    .font(.system(size: 11)).foregroundStyle(Theme.ink3)
                if node.hidden != true, !(brand == .antigravity && node.noQuota == true), let error = node.error, !error.isEmpty {
                    Text(error).font(.system(size: 11)).foregroundStyle(Theme.warn)
                        .lineLimit(3).help(error)
                }
            }
            if let status = quotaStatusInfo(node: node) {
                Text(status.text).font(.system(size: compact ? 10 : 11)).foregroundStyle(status.stale ? Theme.warn : Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
