import AppKit
import SwiftUI

// Settings, in the standard modern macOS layout: a native sidebar of sections, and a
// detail page with its title, section headings and rounded cards of rows (icon, title,
// grey description; control on the right; hairlines between rows).
enum SettingsSection: String, CaseIterable, Identifiable {
    case status, beforePausing
    var id: String { rawValue }
    var title: String { self == .status ? "Status" : "Before Saving" }
    var symbol: String { self == .status ? "waveform" : "tray.and.arrow.down" }
    var subtitle: String {
        self == .status ? "How the menu shows what each tab is doing."
            : "What Intermission asks Claude to do before it saves and closes a session."
    }
}

struct SettingsRedesignView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var styles = MarkStyleStore.shared
    @ViewState var section: SettingsSection? = .beforePausing

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(section: $section)
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            SettingsDetail(section: section ?? .beforePausing, store: store, styles: styles)
        }
        .navigationTitle("Intermission Settings")
        .frame(minWidth: 720, minHeight: 520)
    }
}

struct SettingsSidebar: View {
    @Binding var section: SettingsSection?
    var body: some View {
        List(SettingsSection.allCases, selection: $section) { item in
            Label(item.title, systemImage: item.symbol).tag(item)
        }
        .listStyle(.sidebar)
    }
}

struct SettingsDetail: View {
    let section: SettingsSection
    @ObservedObject var store: SettingsStore
    @ObservedObject var styles: MarkStyleStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(section.title).font(.system(size: 26, weight: .bold))
                Text(section.subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(.top, 4).padding(.bottom, 26)
                switch section {
                case .beforePausing: BeforePausingPane(store: store)
                case .status: StatusPane(styles: styles)
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

// The card pieces, shared by both panes.
enum SettingsCard {
    static func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 15, weight: .semibold))
            .padding(.leading, 4).padding(.bottom, 10)
            .accessibilityAddTraits(.isHeader)
    }

    static func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 18)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.bottom, 26)
    }

    static func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary)
            .frame(width: 22).accessibilityHidden(true)
    }

    static func row<Control: View>(_ symbol: String, _ title: String, _ detail: String?, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            icon(symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13))
                if let detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control()
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    static var hairline: some View { Divider() }
}

// Each agent in its own card; only Claude for now.
struct BeforePausingPane: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        // Codex's card comes back when saving Codex works; its settings are kept in the
        // file meanwhile.
        group(.claude)
        Text(store.error ?? "Changes save automatically.")
            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 4)
    }

    // Each control edits only its own agent's settings, through the store's
    // save (which merges into the latest file).
    // Wrap-up on with nothing to send: Pause would refuse it.
    static func instructionWarning(_ preparation: PreparationSettings) -> String? {
        preparation.enabled && preparation.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Enter an instruction, or turn wrap-up off." : nil
    }

    static func binding<T>(_ store: SettingsStore, _ provider: AgentProvider, _ path: WritableKeyPath<PreparationSettings, T>) -> Binding<T> {
        Binding(get: { store.preparation(provider)[keyPath: path] },
                set: { store.update(provider, path, $0) })
    }
    private func binding<T>(_ provider: AgentProvider, _ path: WritableKeyPath<PreparationSettings, T>) -> Binding<T> {
        BeforePausingPane.binding(store, provider, path)
    }

    @ViewBuilder private func group(_ provider: AgentProvider) -> some View {
        let preparation = store.preparation(provider)
        SettingsCard.heading(provider.displayName)
        SettingsCard.card {
            SettingsCard.row("text.bubble", "Run a wrap-up instruction", "Sent when you click Save; Intermission waits for it to finish.") {
                Toggle("Run a wrap-up instruction", isOn: binding(provider, \.enabled)).toggleStyle(.switch).labelsHidden()
            }
            SettingsCard.hairline
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) { SettingsCard.icon("text.cursor"); Text("Instruction").font(.system(size: 13)) }
                TextField("Instruction", text: binding(provider, \.instruction), prompt: Text("Write down where you got to and what’s next"), axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4).labelsHidden()
                    .accessibilityLabel("Wrap-up instruction for " + provider.displayName)
                    .padding(.leading, 34)
                if let warning = BeforePausingPane.instructionWarning(preparation) {
                    // Pause refuses this, so it is said where it's fixed. Orange only on
                    // the icon; the words in the primary text colour, to be readable in
                    // both modes.
                    Label {
                        Text(warning).foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
                    }
                    .font(.system(size: 12))
                    .padding(.leading, 34)
                }
            }
            .padding(.vertical, 14).disabled(!preparation.enabled)
            SettingsCard.hairline
            SettingsCard.row("timer", "Wait up to", "If it takes longer, the session stays open.") {
                Stepper(value: binding(provider, \.timeoutMinutes), in: 5...120, step: 5) {
                    Text("\(preparation.timeoutMinutes) minutes").monospacedDigit()
                }
                .fixedSize().accessibilityLabel("Wrap-up time limit")
            }
            .disabled(!preparation.enabled)
        }
        .disabled(store.error != nil)
    }
}

// The mark left of each tab: the style, and its three states live.
struct StatusPane: View {
    @ObservedObject var styles: MarkStyleStore
    var animating = true

    static func name(_ style: MarkStyle) -> String {
        switch style {
        case .waveform: return "Wave"
        case .halftone: return "Dots"
        case .m3: return "Shape"
        }
    }

    var body: some View {
        SettingsCard.heading("Open Tabs")
        SettingsCard.card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    SettingsCard.icon("waveform")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Style").font(.system(size: 13))
                        Text("Each tile shows Thinking, Ready and Needs you, left to right.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 14) {
                    ForEach([MarkStyle.waveform, .halftone, .m3], id: \.self) { style in
                        StyleTile(style: style, chosen: styles.style == style, animating: animating) { styles.style = style }
                    }
                }
                .padding(.leading, 34)
            }
            .padding(.vertical, 14)
        }
    }
}

// One style as a small card of its three marks; the chosen one outlined.
struct StyleTile: View {
    let style: MarkStyle
    let chosen: Bool
    var animating = true
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach([AgentSpinner.Kind.thinking, .ready, .needsYou], id: \.self) { kind in
                        AgentSpinner(kind: kind, animating: animating, style: style)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(chosen ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: chosen ? 2.5 : 1))
                Text(StatusPane.name(style)).font(.system(size: 12, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(StatusPane.name(style) + " style")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
