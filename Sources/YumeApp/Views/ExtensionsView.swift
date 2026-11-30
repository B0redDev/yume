import SwiftUI
import YumeCore

struct ExtensionsView: View {
    @Bindable var store: YumeStore
    @State private var newRepoURL: String = ""

    private var installedKeys: Set<String> {
        Set(store.installedExtensions.map(\.uniqueKey))
    }

    private var filteredAvailable: [RemoteExtensionManifest] {
        let q = store.extensionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.remoteCatalog.filter { m in
            guard !installedKeys.contains(m.uniqueKey) else { return false }
            guard store.extensionLanguageFilter.matches(m.lang) else { return false }
            if !q.isEmpty {
                return m.name.lowercased().contains(q) || m.lang.lowercased().contains(q)
            }
            return true
        }
    }

    private var filteredInstalled: [InstalledExtension] {
        let q = store.extensionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.installedExtensions.filter { ext in
            guard store.extensionLanguageFilter.matches(ext.lang) else { return false }
            if !q.isEmpty {
                return ext.name.lowercased().contains(q) || ext.lang.lowercased().contains(q)
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                repoHeaderCard

                if let err = store.repoSyncError ?? store.extensionActionError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                filterControls

                VStack(alignment: .leading, spacing: 10) {
                    Text("INSTALLATE (\(filteredInstalled.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if filteredInstalled.isEmpty {
                        Text("Nessuna estensione installata corrisponde ai filtri.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(filteredInstalled) { ext in
                            installedRow(ext)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("DISPONIBILI DAI REPOSITORY WOTAKU / MANGAYOMI (\(filteredAvailable.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if store.isSyncingRepos && store.remoteCatalog.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Scaricamento elenchi index.json…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 12)
                    } else if filteredAvailable.isEmpty {
                        Text("Nessuna estensione disponibile con questi filtri.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(filteredAvailable) { manifest in
                                availableRow(manifest)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var repoHeaderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Repository Estensioni Mangayomi JS (Wotaku)")
                        .font(.headline)
                    Text("Esecuzione nativa in-process tramite JavaScriptCore + SwiftSoup · zero JVM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Task { await store.syncRepositories() }
                } label: {
                    if store.isSyncingRepos {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 8)
                    } else {
                        Label("Sincronizza", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isSyncingRepos)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(store.repositories) { repo in
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(repo.name)
                            .font(.caption.weight(.semibold))
                        Text(repo.url)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if repo.extensionCount > 0 {
                            Text("\(repo.extensionCount) fonti JS")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if store.repositories.count > 1 {
                            Button {
                                store.removeRepository(repo)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Aggiungi URL index.json Mangayomi…", text: $newRepoURL)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addCustomRepo() }

                Button("Aggiungi repo") {
                    addCustomRepo()
                }
                .buttonStyle(.bordered)
                .disabled(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var filterControls: some View {
        HStack(spacing: 12) {
            Picker("Lingua", selection: $store.extensionLanguageFilter) {
                ForEach(LanguageFilter.allCases) { lang in
                    Text(lang.rawValue).tag(lang)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 170)

            TextField("Filtra estensioni per nome o lingua…", text: $store.extensionSearchQuery)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)

            Spacer()
        }
    }

    private func installedRow(_ ext: InstalledExtension) -> some View {
        let update = store.updatesAvailable[ext.uniqueKey]
        let busy = store.installingKeys.contains(ext.uniqueKey)

        return HStack(spacing: 12) {
            ExtensionIconView(
                iconUrl: ext.iconUrl,
                baseUrl: ext.baseUrl,
                uniqueKey: ext.uniqueKey,
                monogram: ext.monogram,
                size: 32,
                cornerRadius: 7,
                fallbackTint: .accentColor
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ext.name)
                        .font(.system(size: 13, weight: .semibold))
                    badge(ext.displayLang, color: .secondary)
                    if let update {
                        badge("Aggiorna a v\(update.version)", color: .orange)
                    }
                }
                Text("v\(ext.version) · \(ext.baseUrl)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                if update != nil {
                    Button("Aggiorna") {
                        Task { await store.updateExtension(uniqueKey: ext.uniqueKey) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button("Rimuovi") {
                    store.removeExtension(uniqueKey: ext.uniqueKey)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func availableRow(_ manifest: RemoteExtensionManifest) -> some View {
        let busy = store.installingKeys.contains(manifest.uniqueKey)

        return HStack(spacing: 12) {
            ExtensionIconView(
                iconUrl: manifest.iconUrl,
                baseUrl: manifest.baseUrl,
                uniqueKey: manifest.uniqueKey,
                monogram: manifest.monogram,
                size: 32,
                cornerRadius: 7,
                fallbackTint: .secondary
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(manifest.name)
                        .font(.system(size: 13, weight: .semibold))
                    badge(manifest.displayLang, color: .secondary)
                    if manifest.isNsfw == true {
                        badge("18+", color: .red)
                    }
                }
                Text("v\(manifest.version) · \(manifest.baseUrl ?? "")")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Installa") {
                    Task {
                        if let installed = try? await store.installExtension(manifest) {
                            if store.catalogItems.isEmpty {
                                store.selection = .source(installed.uniqueKey)
                            }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.13), in: Capsule())
            .foregroundStyle(color)
    }

    private func addCustomRepo() {
        let trimmed = newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newRepoURL = ""
        Task { await store.addRepository(urlString: trimmed) }
    }
}
