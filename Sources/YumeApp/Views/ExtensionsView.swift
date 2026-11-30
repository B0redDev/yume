import SwiftUI
import YumeCore

struct ExtensionsView: View {
    @Bindable var store: YumeStore
    @State private var showCatalogsSheet: Bool = false

    private let columns = [
        GridItem(.adaptive(minimum: 300, maximum: 460), spacing: 12, alignment: .top)
    ]

    private var installedKeys: Set<String> {
        Set(store.installedExtensions.map(\.uniqueKey))
    }

    private var filteredAvailable: [RemoteExtensionManifest] {
        let q = store.extensionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.remoteCatalog.filter { m in
            guard !installedKeys.contains(m.uniqueKey) else { return false }
            guard store.extensionLanguageFilter.matches(m.lang) else { return false }
            if !q.isEmpty {
                return m.name.lowercased().contains(q)
                    || m.lang.lowercased().contains(q)
                    || (m.baseUrl?.lowercased().contains(q) ?? false)
            }
            return true
        }
    }

    private var filteredInstalled: [InstalledExtension] {
        let q = store.extensionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.installedExtensions.filter { ext in
            guard store.extensionLanguageFilter.matches(ext.lang) else { return false }
            if !q.isEmpty {
                return ext.name.lowercased().contains(q)
                    || ext.lang.lowercased().contains(q)
                    || ext.baseUrl.lowercased().contains(q)
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summaryBar

                if let err = store.repoSyncError ?? store.extensionActionError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("Installate", count: filteredInstalled.count)

                    if filteredInstalled.isEmpty {
                        Text("Nessuna fonte installata corrisponde alla ricerca.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(filteredInstalled) { ext in
                                installedCard(ext)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("Disponibili", count: filteredAvailable.count)

                    if store.isSyncingRepos && store.remoteCatalog.isEmpty {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(0..<6, id: \.self) { _ in
                                extensionCardSkeleton
                            }
                        }
                    } else if filteredAvailable.isEmpty {
                        Text("Nessun'altra fonte disponibile con questi filtri.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(filteredAvailable) { manifest in
                                availableCard(manifest)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .searchable(text: $store.extensionSearchQuery, placement: .toolbar, prompt: "Cerca fonti…")
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Picker("Lingua", selection: $store.extensionLanguageFilter) {
                    ForEach(LanguageFilter.allCases) { lang in
                        Text(lang.rawValue).tag(lang)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 146)

                Button {
                    showCatalogsSheet = true
                } label: {
                    Label("Cataloghi", systemImage: "tray.full")
                }
                .help("Gestisci i cataloghi fonti")

                Button {
                    Task { await store.syncRepositories() }
                } label: {
                    if store.isSyncingRepos {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Aggiorna", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(store.isSyncingRepos)
                .help("Aggiorna elenco fonti")
            }
        }
        .sheet(isPresented: $showCatalogsSheet) {
            CatalogsSheet(store: store)
        }
    }

    private var summaryBar: some View {
        HStack(spacing: 12) {
            Text("\(store.installedExtensions.count) fonti installate · \(filteredAvailable.count) disponibili")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()

            Button {
                showCatalogsSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "tray.full")
                        .font(.caption)
                    Text("Gestisci cataloghi (\(store.repositories.count))")
                        .monospacedDigit()
                }
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.headline)
            Text("\(count)")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }

    private func installedCard(_ ext: InstalledExtension) -> some View {
        let update = store.updatesAvailable[ext.uniqueKey]
        let busy = store.installingKeys.contains(ext.uniqueKey)

        return HStack(spacing: 12) {
            ExtensionIconView(
                iconUrl: ext.iconUrl,
                baseUrl: ext.baseUrl,
                uniqueKey: ext.uniqueKey,
                monogram: ext.monogram,
                size: 38,
                cornerRadius: 9,
                fallbackTint: .accentColor
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(ext.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)

                    badge(ext.displayLang, color: .secondary)

                    if let update {
                        badge("v\(update.version)", color: .orange)
                    }
                }

                Text(subtitleText(baseUrl: ext.baseUrl, version: ext.version))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                HStack(spacing: 6) {
                    if update != nil {
                        Button("Aggiorna") {
                            Task { await store.updateExtension(uniqueKey: ext.uniqueKey) }
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }

                    Button("Rimuovi") {
                        store.removeExtension(uniqueKey: ext.uniqueKey)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func availableCard(_ manifest: RemoteExtensionManifest) -> some View {
        let busy = store.installingKeys.contains(manifest.uniqueKey)

        return HStack(spacing: 12) {
            ExtensionIconView(
                iconUrl: manifest.iconUrl,
                baseUrl: manifest.baseUrl,
                uniqueKey: manifest.uniqueKey,
                monogram: manifest.monogram,
                size: 38,
                cornerRadius: 9,
                fallbackTint: .secondary
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(manifest.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)

                    badge(manifest.displayLang, color: .secondary)

                    if manifest.isNsfw == true {
                        badge("18+", color: .red)
                    }
                }

                Text(subtitleText(baseUrl: manifest.baseUrl ?? "", version: manifest.version))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Installa") {
                    Task {
                        if let installed = try? await store.installExtension(manifest),
                           store.catalogItems.isEmpty {
                            store.selection = .source(installed.uniqueKey)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var extensionCardSkeleton: some View {
        HStack(spacing: 12) {
            SkeletonBlock(cornerRadius: 9)
                .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 6) {
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 120, height: 12)
                SkeletonBlock(cornerRadius: 4)
                    .frame(width: 150, height: 10)
            }

            Spacer()

            SkeletonBlock(cornerRadius: 11)
                .frame(width: 62, height: 22)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.13), in: Capsule())
            .foregroundStyle(color)
    }

    private func subtitleText(baseUrl: String, version: String) -> String {
        let host = cleanDomain(from: baseUrl)
        if host.isEmpty { return "v\(version)" }
        return "\(host) · v\(version)"
    }

    private func cleanDomain(from rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let host = URL(string: trimmed)?.host {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return trimmed
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "www.", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

private struct CatalogsSheet: View {
    @Bindable var store: YumeStore
    @Environment(\.dismiss) private var dismiss
    @State private var newCatalogURL: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cataloghi fonti")
                    .font(.title3.weight(.semibold))
                Text("Scegli gli elenchi da cui scaricare nuove fonti manga.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 8) {
                ForEach(store.repositories) { repo in
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(repo.name)
                                    .font(.system(size: 13, weight: .semibold))
                                if repo.extensionCount > 0 {
                                    Text("\(repo.extensionCount) fonti")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                            }
                            Text(repo.url)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        if store.repositories.count > 1 {
                            Button {
                                store.removeRepository(repo)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Rimuovi catalogo")
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Aggiungi un elenco personalizzato")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    TextField("Incolla URL dell'elenco…", text: $newCatalogURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addCatalog() }

                    Button("Aggiungi") {
                        addCatalog()
                    }
                    .buttonStyle(.bordered)
                    .disabled(newCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            HStack {
                Button {
                    Task { await store.syncRepositories() }
                } label: {
                    if store.isSyncingRepos {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Aggiorna elenchi", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(store.isSyncingRepos)

                Spacer()

                Button("Fine") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 520)
    }

    private func addCatalog() {
        let trimmed = newCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newCatalogURL = ""
        Task { await store.addRepository(urlString: trimmed) }
    }
}
