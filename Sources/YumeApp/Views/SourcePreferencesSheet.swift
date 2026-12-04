import SwiftUI
import YumeCore

/// Icon button for an installed source's card; renders nothing unless the source declares valid preferences.
struct SourcePreferencesButton: View {
    let store: YumeStore
    let ext: InstalledExtension
    @State private var list: SourcePreferenceList?
    @State private var presenting = false

    var body: some View {
        // The empty case is a real zero-size view: `.task` never runs on content that renders nothing.
        Group {
            if let list, !list.descriptors.isEmpty {
                Button {
                    presenting = true
                } label: {
                    Label(L10n.text("Preferences"), systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .help(L10n.text("Preferences for \(ext.name)"))
                .sheet(isPresented: $presenting) {
                    SourcePreferencesSheet(store: store, ext: ext, list: list)
                }
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: ext.version) {
            list = try? store.sourcePreferenceList(for: ext.uniqueKey)
        }
    }
}

struct SourcePreferencesSheet: View {
    let store: YumeStore
    let ext: InstalledExtension
    let list: SourcePreferenceList
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: SourcePreferenceValue]
    @State private var drafts: [String: String]
    @FocusState private var focusedKey: String?

    init(store: YumeStore, ext: InstalledExtension, list: SourcePreferenceList) {
        self.store = store
        self.ext = ext
        self.list = list
        let snapshot = Self.snapshot(store: store, ext: ext, list: list)
        _values = State(initialValue: snapshot.values)
        _drafts = State(initialValue: snapshot.drafts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ext.name)
                    .font(.title3.weight(.semibold))
                Text(L10n.text("Source preferences"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Form {
                ForEach(list.descriptors) { descriptor in
                    row(descriptor)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 160, maxHeight: 440)

            if !list.issues.isEmpty {
                Text(L10n.text("Some preferences declared by this source are invalid and were ignored."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button(L10n.text("Restore defaults")) {
                    restoreDefaults()
                }
                .disabled(list.descriptors.allSatisfy { current($0) == $0.defaultValue })

                Spacer()

                Button(L10n.text("Done")) {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: focusedKey) { old, _ in
            if let old, let descriptor = list.descriptors.first(where: { $0.key == old }) {
                commitDraft(descriptor)
            }
        }
        .onDisappear {
            list.descriptors.forEach(commitDraft)
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ descriptor: SourcePreferenceDescriptor) -> some View {
        switch descriptor.kind {
        case .list(let entries, let entryValues, _):
            Picker(selection: stringBinding(descriptor)) {
                ForEach(entries.indices, id: \.self) { index in
                    Text(entries[index]).tag(entryValues[index])
                }
            } label: {
                label(descriptor)
            }
            .pickerStyle(.menu)

        case .multiSelect(let entries, let entryValues, _):
            Section {
                ForEach(entries.indices, id: \.self) { index in
                    Toggle(entries[index], isOn: selectionBinding(descriptor, entryValues: entryValues, value: entryValues[index]))
                        .toggleStyle(.checkbox)
                }
            } header: {
                label(descriptor)
            }

        case .text:
            LabeledContent {
                TextField(descriptor.title, text: draftBinding(descriptor))
                    .labelsHidden()
                    .focused($focusedKey, equals: descriptor.key)
                    .onSubmit { commitDraft(descriptor) }
            } label: {
                label(descriptor)
            }

        case .toggle(_, let style):
            if style == .switch {
                Toggle(isOn: boolBinding(descriptor)) { label(descriptor) }
                    .toggleStyle(.switch)
            } else {
                Toggle(isOn: boolBinding(descriptor)) { label(descriptor) }
                    .toggleStyle(.checkbox)
            }
        }
    }

    private func label(_ descriptor: SourcePreferenceDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(descriptor.title)
            if !descriptor.summary.isEmpty {
                Text(descriptor.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - State

    private static func snapshot(
        store: YumeStore, ext: InstalledExtension, list: SourcePreferenceList
    ) -> (values: [String: SourcePreferenceValue], drafts: [String: String]) {
        var values: [String: SourcePreferenceValue] = [:]
        var drafts: [String: String] = [:]
        for descriptor in list.descriptors {
            let value = store.sourcePreferences.value(for: descriptor, source: ext.uniqueKey)
            values[descriptor.key] = value
            if case .string(let text) = value, case .text = descriptor.kind { drafts[descriptor.key] = text }
        }
        return (values, drafts)
    }

    /// The value the controls show: for text fields that includes a draft not yet committed.
    private func current(_ descriptor: SourcePreferenceDescriptor) -> SourcePreferenceValue {
        if let draft = drafts[descriptor.key] { return .string(draft) }
        return values[descriptor.key] ?? descriptor.defaultValue
    }

    private func write(_ value: SourcePreferenceValue, _ descriptor: SourcePreferenceDescriptor) {
        values[descriptor.key] = value
        store.setSourcePreference(value, for: descriptor, source: ext.uniqueKey)
    }

    private func commitDraft(_ descriptor: SourcePreferenceDescriptor) {
        guard let draft = drafts[descriptor.key], values[descriptor.key] != .string(draft) else { return }
        write(.string(draft), descriptor)
    }

    private func restoreDefaults() {
        focusedKey = nil
        store.resetSourcePreferences(list.descriptors, source: ext.uniqueKey)
        let snapshot = Self.snapshot(store: store, ext: ext, list: list)
        values = snapshot.values
        drafts = snapshot.drafts
    }

    private func stringBinding(_ descriptor: SourcePreferenceDescriptor) -> Binding<String> {
        Binding(
            get: { if case .string(let value) = current(descriptor) { value } else { "" } },
            set: { write(.string($0), descriptor) }
        )
    }

    private func draftBinding(_ descriptor: SourcePreferenceDescriptor) -> Binding<String> {
        Binding(get: { drafts[descriptor.key] ?? "" }, set: { drafts[descriptor.key] = $0 })
    }

    private func boolBinding(_ descriptor: SourcePreferenceDescriptor) -> Binding<Bool> {
        Binding(
            get: { if case .bool(let value) = current(descriptor) { value } else { false } },
            set: { write(.bool($0), descriptor) }
        )
    }

    private func selectionBinding(_ descriptor: SourcePreferenceDescriptor, entryValues: [String], value: String) -> Binding<Bool> {
        Binding(
            get: { if case .strings(let selected) = current(descriptor) { selected.contains(value) } else { false } },
            set: { isOn in
                guard case .strings(var selected) = current(descriptor) else { return }
                selected.removeAll { $0 == value }
                if isOn { selected.append(value) }
                write(.strings(entryValues.filter(selected.contains)), descriptor)
            }
        )
    }
}
