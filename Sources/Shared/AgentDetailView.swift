#if os(macOS)
import AppKit
import SwiftUI

package struct AgentDetailView: View {
    @Environment(\.rendersPanelGlass) private var rendersGlass
    let agent: AgentDefinition
    private let nativeStyle: Bool

    package init(agent: AgentDefinition, nativeStyle: Bool = false) {
        self.agent = agent
        self.nativeStyle = nativeStyle
    }

    package var body: some View {
        Group {
            if nativeStyle {
                ScrollView { profile.padding(24) }.scrollBounceBehavior(.basedOnSize)
            } else if rendersGlass {
                ScrollView { panelProfile }.scrollBounceBehavior(.basedOnSize)
            } else {
                panelProfile.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .foregroundStyle(nativeStyle ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelStyle.primaryText))
    }

    private var panelProfile: some View {
        profile
            .padding(24)
            .modifier(ControlCenterCard())
            .padding(DesignSystem.inset)
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: DesignSystem.inset) {
                SourceIconView(SourceIcon(source: agent.platform), size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.name).font(.title.bold())
                    Text([agent.platform, agent.model].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(nativeStyle ? AnyShapeStyle(.secondary) : AnyShapeStyle(PanelStyle.secondaryText))
                }
                Spacer()
                openChat
                .disabled(agent.openURL == nil)
                .help(agent.openURL == nil ? "No chat URL configured" : "Open agent source")
            }
            if !agent.role.isEmpty { Text(agent.role).font(.headline) }
            let summary = agent.summary.hasPrefix(agent.role + "\n\n")
                ? String(agent.summary.dropFirst(agent.role.count + 2)) : agent.summary
            if !summary.isEmpty && summary != agent.role {
                Text(summary).textSelection(.enabled)
            }
            Divider()
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 18) {
                    section("Responsibilities", agent.responsibilities)
                    section("Routines", agent.routines.map { "\($0.name) · \($0.schedule)" })
                    section("Memory", agent.memory)
                }
                VStack(alignment: .leading, spacing: 18) {
                    section("Skills", agent.skills)
                    section("Connectors", agent.connectors)
                    section("Recent work", agent.recentWork)
                }
            }
        }
    }

    @ViewBuilder
    private var openChat: some View {
        if nativeStyle {
            Button("Open chat", action: openChatURL).buttonStyle(.borderedProminent)
        } else {
            Button(action: openChatURL) { Text("Open chat").glassCapsule(primary: true) }
                .buttonStyle(.plain)
        }
    }

    private func openChatURL() {
        if let url = agent.openURL { NSWorkspace.shared.open(url) }
    }

    @ViewBuilder
    private func section(_ title: String, _ values: [String]) -> some View {
        if nativeStyle {
            GroupBox(title) {
                VStack(alignment: .leading, spacing: 4) { sectionValues(values) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: DesignSystem.compact) {
                Text(title).font(.headline)
                sectionValues(values)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func sectionValues(_ values: [String]) -> some View {
        if values.isEmpty {
            Text("None listed")
                .foregroundStyle(nativeStyle ? AnyShapeStyle(.secondary) : AnyShapeStyle(PanelStyle.secondaryText))
        }
        ForEach(Array(values.enumerated()), id: \.offset) { _, value in
            Text(value).textSelection(.enabled)
        }
    }
}
#endif
