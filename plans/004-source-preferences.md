# Plan 004: Preferenze native per ogni fonte installata (list, multi-select, testo, switch/checkbox)

> **Executor instructions**: segui il piano passo per passo. Esegui ogni comando di
> verifica e conferma il risultato atteso prima di passare al passo successivo. Se
> si verifica una condizione della sezione "STOP conditions", fermati e riporta: non
> improvvisare. A lavoro finito aggiorna la riga di questo piano in
> `plans/README.md` (se esiste e lo elenca), a meno che chi ti ha dispatchato non ti
> abbia detto che l'indice lo mantiene lui. Non committare e non fare push, salvo
> istruzione esplicita dell'operatore.
>
> **Drift check (da eseguire per primo)**:
> `git diff --stat ec176c8..HEAD -- Sources/YumeCore/Runtime/JSExtensionRuntime.swift Sources/YumeCore/Store/YumeStore.swift Sources/YumeCore/Models/ExtensionModels.swift Sources/YumeApp/Views/ExtensionsView.swift Sources/YumeCore/Resources/it.lproj/Localizable.strings Tests/YumeCoreTests/JSRuntimeTests.swift`
> e, per l'evidenza esterna, `git -C ../yume-sources diff --stat 07743d0..HEAD -- sources/mangadex.js index.json`.
> Se uno di questi file è cambiato, confronta gli estratti di "Current state" con
> il codice vivo: se non coincidono, è una STOP condition.

## Status

- **Stato**: TODO
- **Priority**: P2
- **Effort**: M
- **Risk**: MED (tocca il bridge `SharedPreferences` che ogni adapter usa; il resto è additivo)
- **Depends on**: none
- **Category**: direction
- **Planned at**: commit `ec176c8`, 2026-12-04 (`../yume-sources` a `07743d0`, working tree pulito)

## Why this matters

Gli adapter dichiarano preferenze con `getSourcePreferences()` (MangaDex ne dichiara
tre, `../yume-sources/sources/mangadex.js:212-249`) e il runtime di Yume le legge già
da `UserDefaults`, ma **nessuna UI le scrive**: l'unico modo di cambiarle è
`defaults write` a mano o uno `setString` dal JS. Le preferenze dichiarate sono quindi
codice morto dal punto di vista dell'utente (lingua originale dei titoli, User-Agent).
In più il bridge attuale è fragile: scrive sempre stringhe, legge qualunque tipo
senza validarlo contro il descrittore, usa `UserDefaults.standard` cablato (i test
non possono isolarsi) e la cache degli header (30 min) farebbe sembrare ignorato un
cambio di User-Agent. Questo piano consegna un livello preferenze tipizzato e
testabile in due fasi: **Fase A** (modello + store + runtime + `YumeStore`, tutta
verificabile senza GUI) e **Fase B** (un foglio SwiftUI nativo dalla scheda della
fonte). Lo scopo è una decisione chiusa e un'accettazione testabile, non una
riscrittura dell'estensionistica.

## Current state

File rilevanti (tutti letti per scrivere il piano):

- `Sources/YumeCore/Runtime/JSExtensionRuntime.swift` — runtime JavaScriptCore per fonte; legge i default dal descrittore e implementa `SharedPreferences`.
- `Sources/YumeCore/Store/YumeStore.swift` — `runtimeCache`, `headerCache`, installazione/rimozione estensioni.
- `Sources/YumeCore/Models/ExtensionModels.swift` — `uniqueKey` (`<nome>_<lang>`).
- `Sources/YumeApp/Views/ExtensionsView.swift` — schermata "Fonti", scheda `installedCard`.
- `../yume-sources/sources/mangadex.js` — **solo evidenza**, non va modificato.
- `Tests/YumeCoreTests/JSRuntimeTests.swift` — test esistente che usa `SharedPreferences().get("custom_ua")`.

Il runtime parsa il descrittore una volta sola nell'init e ne estrae solo i default
(`JSExtensionRuntime.swift`):

```swift
28:    private var preferenceDefaults: [String: Any] = [:]
...
116:            // Cache default preference values declared by `getSourcePreferences()` so `SharedPreferences.get(...)` works automatically.
118:            if let prefsVal = ctx.evaluateScript("""
119:            (() => {
120:                try {
121:                    if (typeof extention.getSourcePreferences === 'function') {
122:                        return JSON.stringify(extention.getSourcePreferences() || []);
123:                    }
124:                } catch (_) {}
125:                return "[]";
126:            })()
127:            """),
...
130:               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
131:                self.preferenceDefaults = Self.extractPreferenceDefaults(from: arr)
...
141:    private static func extractPreferenceDefaults(from prefs: [[String: Any]]) -> [String: Any] {
...
145:            if let listPref = item["listPreference"] as? [String: Any],
146:               let entries = listPref["entryValues"] as? [Any] {
147:                let idx = listPref["valueIndex"] as? Int ?? 0
148:                if idx >= 0 && idx < entries.count {
149:                    defaults[key] = entries[idx]
150:                }
151:            } else if let multi = item["multiSelectListPreference"] as? [String: Any] {
152:                defaults[key] = multi["values"] as? [Any] ?? []
153:            } else if let edit = item["editTextPreference"] as? [String: Any] {
154:                defaults[key] = edit["value"] as? String ?? ""
155:            } else if let sw = item["switchPreferenceCompat"] as? [String: Any] {
156:                defaults[key] = sw["value"] as? Bool ?? false
157:            } else if let cb = item["checkBoxPreference"] as? [String: Any] {
158:                defaults[key] = cb["value"] as? Bool ?? false
```

Il bridge usa `UserDefaults.standard` e la chiave `yume.ext.<uniqueKey>.<key>`; il solo
writer è `setString` (sempre `String`):

```swift
164:    private func registerPreferencesBridge(in ctx: JSContext) {
165:        let sourceKey = installedExtension.uniqueKey
166:        let prefPrefix = "yume.ext.\(sourceKey)."
168:        let getPref: @convention(block) (String, JSValue?) -> Any = { [weak self] key, fallback in
169:            if let stored = UserDefaults.standard.object(forKey: prefPrefix + key) {
170:                return stored
171:            }
172:            if let def = self?.preferenceDefaults[key] {
173:                return def
174:            }
175:            if let fallback, !fallback.isUndefined, !fallback.isNull, let obj = fallback.toObject() {
176:                return obj
177:            }
178:            return ""
179:        }
181:        let getPrefStr: @convention(block) (String, String) -> String = { [weak self] key, defaultVal in
182:            if let stored = UserDefaults.standard.string(forKey: prefPrefix + key) { return stored }
185:            if let def = self?.preferenceDefaults[key] as? String { return def }
188:            return defaultVal
189:        }
191:        let setPrefStr: @convention(block) (String, String) -> Void = { key, value in
192:            UserDefaults.standard.set(value, forKey: prefPrefix + key)
193:        }
...
199:        ctx.evaluateScript("""
200:        class SharedPreferences {
201:            get(key, defaultValue) { return __yume_pref_get(String(key), defaultValue); }
202:            getString(key, defaultValue) { return __yume_pref_getString(String(key), String(defaultValue ?? '')); }
203:            setString(key, value) { __yume_pref_setString(String(key), String(value ?? '')); }
204:        }
```

`YumeStore` cache dei runtime e degli header; l'header cache dura 30 minuti ed è
l'unico posto che invalida un cambio di preferenza sugli header (`YumeStore.swift`):

```swift
98:    private var runtimeCache: [String: JSExtensionRuntime] = [:]
99:    private var headerCache: [String: (headers: [String: String], baseUrl: String, fetchedAt: Date)] = [:]
...
374:    public func runtime(for sourceKey: String) throws -> JSExtensionRuntime {
375:        if let cached = runtimeCache[sourceKey] { return cached }
378:        guard let ext = installedExtensions.first(where: { $0.uniqueKey == sourceKey }) else {
379:            throw JSExtensionError.missingResult(source: sourceKey, method: "init")
380:        }
381:        let script = try repositoryService.loadScript(for: ext)
382:        let rt = try JSExtensionRuntime(installedExtension: ext, scriptSource: script)
383:        runtimeCache[sourceKey] = rt
384:        return rt
385:    }
387:    public func cachedHeaders(for sourceKey: String) async -> (headers: [String: String], baseUrl: String) {
389:        if let entry = headerCache[sourceKey], now.timeIntervalSince(entry.fetchedAt) < 30 * 60 {
...
402:    public func invalidateHeaderCache(for sourceKey: String? = nil) {
```

`installExtension` (343-344) e `removeExtension` (360-361) rimuovono runtime e header
cache ma **non toccano** `UserDefaults`: i valori sopravvivono a update/rimozione.
L'init di `YumeStore` (108-123) prende store opzionali (`readingProgress:`, `library:`,
`metadataCache:`) con default di produzione.

`uniqueKey` non contiene punti, quindi `yume.ext.<uniqueKey>.` è un prefisso non
ambiguo (`ExtensionModels.swift:148-153`):

```swift
148:    public var uniqueKey: String {
149:        let cleanName = name.lowercased()
150:            .replacingOccurrences(of: " ", with: "_")
151:            .filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
152:        return "\(cleanName)_\(lang.lowercased())"
```

Il catalogo Yume Library elenca **due** MangaDex (`it` id 127887438, `en` id
810342358, `../yume-sources/index.json`), cioè `mangadex_it` e `mangadex_en` condividono
lo stesso script e le stesse chiavi di preferenza: l'isolamento per fonte non è
teorico. Nessun altro adapter del catalogo dichiara preferenze (grep di
`getSourcePreferences|SharedPreferences|getPreference` su `mangafox/mangago/manganato/mangaworld`: 0 match).

**Evidenza MangaDex** (`../yume-sources/sources/mangadex.js`, sola lettura):

```js
6:    getHeaders(url) {
7:        return {
8:            "user-agent": this.getPreference("custom_user_agent")
9:        };
201:    preferenceOriginalLanguages() {
202:        const originalLanguages = this.getPreference("original_languages", []);
203:        return Array.isArray(originalLanguages) && originalLanguages.length ? `&${originalLanguages.join("&")}` : "";
205:    getPreference(key, defaultValue) {
206:        const preferences = new SharedPreferences();
207:        return preferences.get(key, defaultValue);
212:    getSourcePreferences() {
215:                "key": "cover_quality",
216:                "listPreference": {
219:                    "valueIndex": 0,
220:                    "entries": ["Original", "Medium", "Low"],
221:                    "entryValues": ["", ".512.jpg", ".256.jpg"]
225:                "key": "original_languages",
226:                "multiSelectListPreference": {
229:                    "entries": ["Japanese", "Chinese", "Korean"],
230:                    "entryValues": [ "originalLanguage[]=ja", "originalLanguage[]=zh&originalLanguage[]=zh-hk", "originalLanguage[]=ko" ],   // righe 230-234
235:                    "values": []
239:                "key": "custom_user_agent",
240:                "editTextPreference": {
243:                    "value": "Dalvik/2.1.0 (Linux; U; Android 14; 22081212UG Build/UKQ1.230917.001)",
```

Osservazioni (verificate con grep): `cover_quality` compare **una sola volta** (riga 215):
`getCover` (195-200) costruisce l'URL della copertina senza leggerla, quindi oggi la
preferenza "Cover quality" di MangaDex non ha effetto. È un difetto dell'adapter, fuori
da questo piano (vedi Maintenance). `original_languages` finisce nell'URL di
`getPopular`/`getLatestUpdates` (righe 13 e 33) e `custom_user_agent` negli header di
ogni richiesta e di ogni immagine (`getHeaders`, usato da `YumeStore.cachedHeaders` e
dal lettore/download).

Convenzioni del repo da rispettare (`AGENTS.md`, inlined):

- DI: «every store takes `baseDirectory:` / `userDefaults:` / `session:` init parameters with production defaults. Tests inject temp directories.» Esemplare: `ReadingProgressStore.init(baseDirectory:userDefaults: = .standard)` (`ReaderModels.swift:268`).
- Chiavi `UserDefaults` con prefisso `yume.` (qui resta `yume.ext.`, formato **già persistito**: non cambiarlo, nessuna migrazione).
- Localizzazione: sempre `L10n.text("English key \(value)")`; ogni chiave nuova va in `Sources/YumeCore/Resources/it.lproj/Localizable.strings` (l'inglese usa la chiave stessa; `en.lproj` ha solo `.stringsdict`). Evita i plurali (richiederebbero `.stringsdict` in entrambe le lingue).
- UI: controlli nativi prima; i pulsanti solo-icona richiedono `.help` e un'etichetta di accessibilità; commenti solo per un perché non ovvio. Esemplare di foglio: `CatalogsSheet` (`ExtensionsView.swift:343-464`: `@Environment(\.dismiss)`, "Done" con `.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)`, `.padding(20)`).
- Test: Swift Testing per i nuovi test; isolamento con `UserDefaults(suiteName:)` + `removePersistentDomain` in `defer`, come `LibraryStoreTests.swift:31-33`; store di `YumeStore` iniettati come `ExtensionCatalogTests.swift:14-40`.
- Il pannello Impostazioni esistente (`SettingsView`) usa «Restore defaults» e salvataggio istantaneo: la UI qui segue la stessa semantica.

## Decisions taken (non riaprirle durante l'esecuzione)

| # | Decisione | Motivazione / alternativa scartata |
|---|-----------|-------------------------------------|
| D1 | Formato di storage invariato: `UserDefaults`, chiave `yume.ext.<uniqueKey>.<key>`. Tipo nativo per tipo di preferenza: **list → `String`** (un elemento di `entryValues`), **multiSelect → `[String]`** (sottoinsieme di `entryValues`, in ordine di `entryValues`, senza duplicati), **text → `String`**, **switch/checkbox → `Bool`**. | I valori già scritti da `setString` restano leggibili. Scartato: JSON blob per fonte (migrazione + nessun beneficio). |
| D2 | Isolamento per `uniqueKey` (non per nome di script): `mangadex_it` ≠ `mangadex_en`. Il prefisso termina con `.`; `uniqueKey` non contiene punti, quindi nessuna collisione tra prefissi. | Le due MangaDex condividono script e chiavi. |
| D3 | I default vengono **solo** dal descrittore; un'impostazione utente è sempre scritta esplicitamente (anche se uguale al default). «Restore defaults» **rimuove** le chiavi dichiarate di quella fonte; è disabilitato quando tutti i valori correnti sono uguali ai default (stessa logica di `readingProgress.preferences == ReaderPreferences()` in `SettingsView`). Il reset rimuove solo le chiavi **dichiarate**, mai quelle private scritte da uno script con `setString`. | Coerente con le Impostazioni; nessuna cancellazione per prefisso. |
| D4 | Descrittori non validi: vengono **scartati** (non mostrati, nessun default) e registrati come `SourcePreferenceIssue`; gli altri descrittori restano. Regole nella tabella sotto. | Un adapter rotto non deve rompere la UI né l'intera fonte. |
| D5 | Valori memorizzati non validi per il descrittore corrente (tipo sbagliato, valore non più in `entryValues`) non vengono mai restituiti: lettura → default (multi-select: elementi sconosciuti filtrati, il resto resta). Chiavi **non dichiarate** (scritte da script con `setString`) continuano a funzionare come oggi. | Un update dell'adapter può cambiare le entry senza lasciare l'utente in uno stato impossibile. |
| D6 | Effetto live: le letture vanno sempre a `UserDefaults` (nessuna cache nello store), quindi basta scrivere. In più, a ogni scrittura/reset `YumeStore` invalida `headerCache` della fonte **e scarta il runtime dalla `runtimeCache`**, così anche un adapter che legge le preferenze nel costruttore vede il valore alla richiesta successiva. Le richieste già in volo finiscono sul vecchio runtime (lo tiene vivo il metodo `async` in esecuzione). | Senza l'invalidazione dell'header cache un cambio di User-Agent resterebbe ignorato fino a 30 min. |
| D7 | **Non** si invalidano `detailCache` e `MetadataDiskCache` (nessuna API per fonte; soft TTL 15 min / hard 24 h). Oggi nessuna preferenza dichiarata cambia l'output di `getDetail`. Se ne comparisse una, la follow-up è invalidazione per fonte (vedi Maintenance). | Limite dichiarato, non nascosto. |
| D8 | Update e rimozione dell'estensione **non** cancellano i valori: la scelta dell'utente sopravvive a reinstallazione/aggiornamento. | Coerente con `installExtension`/`removeExtension` attuali. |
| D9 | `setString` dal JS resta invariato (scrive `String`); la protezione dei tipi è sul lato lettura (D5). | Nessun adapter scrive preferenze; evita di cambiare l'API Mangayomi-compatibile. |
| D10 | `getString(key, default)` restituisce il valore risolto solo se è `String`; per chiavi dichiarate Bool/multi-select restituisce il `default` del chiamante (non `UserDefaults.string(forKey:)`). | Comportamento definito, non dipendente da come `UserDefaults` converte `NSNumber`. |
| D11 | UI: foglio (`.sheet`) aperto da un pulsante solo-icona nella scheda **installata** in `ExtensionsView`, visibile **solo** se la fonte dichiara almeno un descrittore valido. Niente nuova tab in Impostazioni. | La scheda è già per-fonte; le Impostazioni sono pannelli a larghezza fissa globali. I descrittori si leggono lazy dal runtime già in cache (`.task`), senza istanziare runtime per tutte le fonti all'apertura. |
| D12 | Controlli: list → `Picker` stile `.menu` con `entries` (valore = `entryValues`); multiSelect → una `Section` con un `Toggle` checkbox per entry, scritta in ordine di `entryValues`; text → `TextField` con bozza locale, commit su invio, perdita di focus e chiusura del foglio (una sola scrittura per modifica); switchPreferenceCompat → `Toggle` `.switch`; checkBoxPreference → `Toggle` `.checkbox`. Titolo e `summary` vengono dall'adapter e **non** si localizzano. Salvataggio istantaneo, nessun "Applica". | Controlli nativi, stessa semantica di `SettingsView`. |

**Regole di parsing (D4)** — un elemento di `getSourcePreferences()` è valido se:

| Caso | Esito |
|------|-------|
| Risultato non è un array di oggetti | nessun descrittore, issue `.notAnArray` |
| `key` assente, non `String` o vuota | scartato, `.missingKey(index:)` |
| `key` già vista | il secondo è scartato, `.duplicateKey(key)` |
| nessuno dei 5 sotto-oggetti (`listPreference`, `multiSelectListPreference`, `editTextPreference`, `switchPreferenceCompat`, `checkBoxPreference`) | scartato, `.unknownKind(key)` |
| più di un sotto-oggetto | scartato, `.ambiguousKind(key)` |
| list/multi: `entries`/`entryValues` non array di `String`, lunghezze diverse, vuoti o `entryValues` con duplicati | scartato, `.invalidEntries(key)` |
| list: `valueIndex` assente o fuori range | indice 0 (nessuna issue) |
| multi: `values` assente | `[]`; elementi non in `entryValues` rimossi dal default |
| text: `value` non `String` | `""` |
| switch/checkbox: `value` non `Bool` | `false` |
| `title` assente o vuoto | `key` |
| `summary` assente | `""` |

Un `getSourcePreferences()` che lancia (la classe base `MProvider` lancia «not
implemented») o non è definito → lista vuota **senza** issue: è il caso normale di
una fonte senza preferenze.

## Commands you will need

| Purpose | Command | Expected on success |
|---------|---------|---------------------|
| Compile check | `swift build --product Yume` | exit 0 |
| Nuovi test | `swift test --filter SourcePreferenceTests` | tutti verdi |
| Regressione runtime | `swift test --filter JSRuntimeTests` | tutti verdi |
| Regressione estensioni/store | `swift test --filter ExtensionCatalogTests` | tutti verdi |

## Suggested executor toolkit

- Skill `write-swift` (se disponibile) per `Sendable`/isolation: i target usano `.swiftLanguageMode(.v5)`, ma tieni l'isolamento esplicito.
- Skill `ui-taste` o `emil-design-eng` (se disponibili) solo per rifinire il foglio SwiftUI nel Passo 6.

## Scope

**In scope** (gli unici file da modificare/creare):

- `Sources/YumeCore/Models/SourcePreferenceModels.swift` (create) — `SourcePreferenceDescriptor`, `SourcePreferenceValue`, `SourcePreferenceIssue`, `SourcePreferenceList`, `SourcePreferenceStore`
- `Sources/YumeCore/Runtime/JSExtensionRuntime.swift`
- `Sources/YumeCore/Store/YumeStore.swift`
- `Sources/YumeApp/Views/SourcePreferencesSheet.swift` (create) — `SourcePreferencesButton` + `SourcePreferencesSheet`
- `Sources/YumeApp/Views/ExtensionsView.swift` (una riga nella `installedCard`)
- `Sources/YumeCore/Resources/it.lproj/Localizable.strings`
- `Tests/YumeCoreTests/SourcePreferenceTests.swift` (create)
- `plans/README.md` (solo la riga di stato)

**Out of scope** (NON toccare, anche se sembrano correlati):

- `../yume-sources/**` — nessun adapter né `index.json`: `git -C ../yume-sources status --short` deve restare vuoto. L'inutilizzo di `cover_quality` in `mangadex.js` è un follow-up separato (bump di versione nel manifest incluso), non di questo piano.
- `MetadataDiskCache`, `detailCache` (D7).
- `getFilterList()` / filtri di ricerca (feature distinta).
- `SettingsView` / scene `Settings` (D11).
- `Package.swift`, `scripts/*`, `Info.plist`.
- Il formato della chiave `yume.ext.…` e i test live (`LiveExtensionSmokeTests`).

## Git workflow

- Branch: `advisor/004-source-preferences` (se il repo è già su un branch di lavoro scelto dall'operatore, usa quello).
- Un commit per passo logico, messaggio imperativo in sentence case senza prefisso, come `git log` (es. «Add a settings button at the bottom of the sidebar»): «Add typed source preference descriptors and store», «Route SharedPreferences through the source preference store», «Refresh headers and runtime when a source preference changes», «Add a preferences sheet to installed sources».
- Non committare/pushare senza istruzione dell'operatore: in quel caso lascia l'albero di lavoro per la review.

## Steps

### Step 0: baseline

Conferma lo stato di partenza **prima** di modificare.

**Verify**: `swift build --product Yume` → exit 0; `swift test --filter JSRuntimeTests` → verde. Se già rossi, STOP.

### Step 1: modello e parser dei descrittori (`SourcePreferenceModels.swift`)

Crea il file con (forma target; i nomi sono quelli che usano i test):

```swift
public enum SourcePreferenceValue: Equatable, Sendable {
    case string(String), strings([String]), bool(Bool)
    var scriptValue: Any   // String / [String] / Bool, passato così a JavaScriptCore
}

public struct SourcePreferenceDescriptor: Identifiable, Equatable, Sendable {
    public enum ToggleStyle: Equatable, Sendable { case `switch`, checkbox }
    public enum Kind: Equatable, Sendable {
        case list(entries: [String], values: [String], defaultIndex: Int)
        case multiSelect(entries: [String], values: [String], defaults: [String])
        case text(defaultValue: String)
        case toggle(defaultValue: Bool, style: ToggleStyle)
    }
    public var id: String { key }
    public let key: String, title: String, summary: String, kind: Kind
    public var defaultValue: SourcePreferenceValue { /* list → .string(values[defaultIndex]), … */ }
}

public enum SourcePreferenceIssue: Equatable, Sendable {
    case notAnArray, missingKey(index: Int), duplicateKey(String)
    case unknownKind(String), ambiguousKind(String), invalidEntries(String)
}

public struct SourcePreferenceList: Equatable, Sendable {
    public let descriptors: [SourcePreferenceDescriptor]
    public let issues: [SourcePreferenceIssue]
    public static let empty = SourcePreferenceList(descriptors: [], issues: [])
    public static func parse(_ raw: Any?) -> SourcePreferenceList   // applica la tabella D4
}
```

`parse` riceve il risultato di `JSONSerialization.jsonObject(with:options:[.fragmentsAllowed])`. Errori come enum di dominio tipati, secondo la convenzione del repo (`SourceMigrationError`, `JSExtensionError`).

**Verify**: aggiungi in `Tests/YumeCoreTests/SourcePreferenceTests.swift` (vedi Test plan, test 1-4) e `swift test --filter SourcePreferenceTests` → verde.

### Step 2: `SourcePreferenceStore` (lettura/scrittura tipizzata, validazione, reset)

Nello stesso file:

```swift
public final class SourcePreferenceStore: @unchecked Sendable {   // UserDefaults è thread-safe
    private let userDefaults: UserDefaults
    public init(userDefaults: UserDefaults = .standard)
    static func storageKey(source: String, key: String) -> String   // "yume.ext.\(source).\(key)" — formato esistente
    public func value(for d: SourcePreferenceDescriptor, source: String) -> SourcePreferenceValue
    @discardableResult public func set(_ v: SourcePreferenceValue, for d: SourcePreferenceDescriptor, source: String) -> Bool
    public func reset(_ ds: [SourcePreferenceDescriptor], source: String)
    // bridge JS
    func scriptValue(source: String, key: String, descriptor: SourcePreferenceDescriptor?) -> Any?
    func scriptString(source: String, key: String, descriptor: SourcePreferenceDescriptor?) -> String?
    func setScriptString(_ value: String, source: String, key: String)
}
```

Regole:

- `value(for:source:)`: legge `userDefaults.object(forKey:)`; list → `String` presente in `values`, altrimenti default; multiSelect → `[String]` filtrata sugli elementi di `values` (ordine di `values`), altrimenti default (un array vuoto salvato è **valido** e diverso dal default); text → `String`; toggle → `Bool` (un `NSNumber` 0/1 è accettato), altrimenti default (D5).
- `set` valida e normalizza: list deve essere in `values` (altrimenti `false`, nessuna scrittura); multiSelect → ordine di `values`, senza duplicati, elementi sconosciuti scartati; text scritto così com'è (nessun trim: l'HTTP layer già scarta lo User-Agent vuoto); kind/valore incongruenti → `false`.
- `reset` rimuove solo le chiavi dei descrittori passati (D3).
- `scriptValue`: con descrittore → `value(for:…).scriptValue` (mai `nil`); senza descrittore → `object(forKey:)` grezzo (D5).
- `scriptString`: con descrittore → il valore risolto solo se `.string`, altrimenti `nil` (D10); senza → `userDefaults.string(forKey:)`.
- `setScriptString`: `userDefaults.set(value, forKey: storageKey(...))` (D9).

**Verify**: `swift test --filter SourcePreferenceTests` → verde (test 5-8).

### Step 3: cut-over del runtime

In `JSExtensionRuntime.swift`:

1. `init(installedExtension:scriptSource:session:preferences: SourcePreferenceStore = SourcePreferenceStore())`; salva `let preferences`. I call site esistenti (`ExtensionRepositoryService.swift:169`, i test) compilano senza modifiche.
2. Elimina `preferenceDefaults` e `extractPreferenceDefaults` (cut-over pulito: nessun alias). Aggiungi `public private(set) var preferenceList: SourcePreferenceList = .empty` e `private var descriptorsByKey: [String: SourcePreferenceDescriptor]`, valorizzati nell'`initializeContext` al posto delle righe 116-132 con `SourcePreferenceList.parse(JSON.parse(risultato))`. Se `JSONSerialization` fallisce o il JSON non è un array → `SourcePreferenceList(descriptors: [], issues: [.notAnArray])`; se `getSourcePreferences` non esiste/lancia (la stringa `"[]"` del `catch`) → `.empty` senza issue.
3. `registerPreferencesBridge`: `getPref` → `preferences.scriptValue(source:key:descriptor:)` se non `nil`, poi il fallback JS esistente (`fallback.toObject()`), poi `""` (ordine e `""` finale invariati); `getPrefStr` → `scriptString(...) ?? defaultVal`; `setPrefStr` → `setScriptString`. Nessun riferimento residuo a `UserDefaults.standard` nel runtime. I blocchi catturano `[weak self]` e leggono `descriptorsByKey` come oggi leggevano `preferenceDefaults`.

**Verify**: `swift test --filter JSRuntimeTests` → verde (il test esistente `custom_ua` con `editTextPreference: { value }` e senza `title` deve passare), poi `swift test --filter SourcePreferenceTests` (test 9-12) → verde. `grep -rn "preferenceDefaults\|extractPreferenceDefaults\|UserDefaults.standard" Sources/YumeCore/Runtime/` → nessun match.

### Step 4: API di `YumeStore` e invalidazione (D6)

In `YumeStore.swift`:

- `public let sourcePreferences: SourcePreferenceStore`; init param `sourcePreferences: SourcePreferenceStore? = nil` → `sourcePreferences ?? SourcePreferenceStore()` (stesso schema di `library:`/`readingProgress:`).
- `runtime(for:)` passa `preferences: sourcePreferences`.
- `public func sourcePreferenceList(for sourceKey: String) throws -> SourcePreferenceList { try runtime(for: sourceKey).preferenceList }`.
- `public func setSourcePreference(_ value: SourcePreferenceValue, for descriptor: SourcePreferenceDescriptor, source sourceKey: String)`: `guard sourcePreferences.set(...) else { return }` poi `sourcePreferencesDidChange(sourceKey)`.
- `public func resetSourcePreferences(_ descriptors: [SourcePreferenceDescriptor], source sourceKey: String)`: `sourcePreferences.reset(...)` + `sourcePreferencesDidChange`.
- `private func sourcePreferencesDidChange(_ key: String) { invalidateHeaderCache(for: key); runtimeCache.removeValue(forKey: key) }`.

**Verify**: `swift test --filter SourcePreferenceTests` (test 13-14) e `swift test --filter ExtensionCatalogTests` → verdi; `swift build --product Yume` → exit 0.

### GATE A (punto di decisione)

Gate A: `swift test --filter SourcePreferenceTests && swift test --filter JSRuntimeTests && swift test --filter ExtensionCatalogTests` → exit 0 e nessun test fallito. Se il bridge perde tipo o isolamento per fonte, fermarsi prima della UI.

### Step 5: foglio SwiftUI (`SourcePreferencesSheet.swift`) e pulsante

Crea `SourcePreferencesButton` (`let store: YumeStore`, `let ext: InstalledExtension`, `@State list: SourcePreferenceList?`, `@State presenting`) con `.task(id: ext.version) { list = try? store.sourcePreferenceList(for: ext.uniqueKey) }`: se la lista non ha descrittori non rende nulla; altrimenti un `Button` con `Label(L10n.text("Preferences"), systemImage: "slider.horizontal.3").labelStyle(.iconOnly)`, `.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)`, `.help(L10n.text("Preferences for \(ext.name)"))`, che apre `.sheet(isPresented:)`.

Crea `SourcePreferencesSheet` sul modello di `CatalogsSheet`:

- Intestazione: `Text(ext.name)` `.font(.title3.weight(.semibold))`, sotto `L10n.text("Source preferences")` in `.callout`/secondary.
- `Form { ForEach(list.descriptors) { row($0) } }` con `.formStyle(.grouped)`; frame del form `minHeight: 160, maxHeight: 440`, sheet `.frame(width: 460)`.
- `@State var values: [String: SourcePreferenceValue]` inizializzato da `store.sourcePreferences.value(for:source:)` all'apertura; ogni modifica aggiorna `values` e chiama `store.setSourcePreference(...)` (le letture della UI restano locali: lo store non è `@Observable` per le preferenze, il foglio è l'unico writer mentre è aperto).
- Mapping dei controlli: D12. Il testo usa `@State drafts: [String: String]`, `@FocusState focusedKey: String?`, commit solo se la bozza differisce dal valore salvato (`.onSubmit`, `.onChange(of: focusedKey) { old, _ in … }`, `.onDisappear`).
- Se `list.issues` non è vuoto, una riga `.caption` secondary: `L10n.text("Some preferences declared by this source are invalid and were ignored.")` (nessun plurale).
- Footer: `Button(L10n.text("Restore defaults"))` (chiave esistente) disabilitato se tutti i `values` == `descriptor.defaultValue`, che chiama `store.resetSourcePreferences(...)` e ricarica `values`; `Spacer`; `Button(L10n.text("Done"))` (chiave esistente) `.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)`.

In `ExtensionsView.installedCard` (blocco `HStack(spacing: 6)`, `ExtensionsView.swift:193-208`, prima del pulsante "Remove" a riga 203) aggiungi `SourcePreferencesButton(store: store, ext: ext)`.

In `Sources/YumeCore/Resources/it.lproj/Localizable.strings` aggiungi, rispettando l'ordine alfabetico del file:

```
"Preferences" = "Preferenze";
"Preferences for %@" = "Preferenze di %@";
"Some preferences declared by this source are invalid and were ignored." = "Alcune preferenze dichiarate da questa fonte non sono valide e sono state ignorate.";
"Source preferences" = "Preferenze della fonte";
```

**Verify**: `swift build --product Yume` → exit 0; `for k in 'Preferences' 'Preferences for %@' 'Source preferences' 'Some preferences declared'; do grep -c "^\"$k" Sources/YumeCore/Resources/it.lproj/Localizable.strings; done` → ogni riga ≥ 1.

### Step 6: QA GUI isolato (solo dati sintetici)

Regole: **nessun dato reale**. Non copiare né aprire `~/Library/Application Support/Yume`; non usare `rsync` della libreria; il dominio `dev.yume.app` dell'utente non deve essere letto né scritto. `AGENTS.md` avverte che le `UserDefaults` possono restare condivise con l'app reale anche con `CFFIXED_USER_HOME`, e le preferenze di fonte vivono nel dominio standard: perciò la copia di QA usa **un altro bundle id**.

Prima di usare questi percorsi, eseguire `mkdir /tmp/yume-ui && mkdir /tmp/yume-pref-qa` in una shell dedicata. Se un percorso esiste già, **STOP** senza modificarlo né ripulirlo. Se `defaults read dev.yume.source-prefs-qa` ha successo, il dominio preesiste: **STOP**, non usarlo. Servire solo la fixture, su loopback, e conservare il PID del server di questa prova.
1. Bundle: `YUME_BUILD_DIR=/tmp/yume-ui ./scripts/build-app.sh --debug`, poi `mkdir -p /tmp/yume-pref-qa/home && cp -R /tmp/yume-ui/Yume.app /tmp/yume-pref-qa/Yume.app`.
2. `plutil -replace CFBundleIdentifier -string dev.yume.source-prefs-qa /tmp/yume-pref-qa/Yume.app/Contents/Info.plist`; `plutil -remove SUFeedURL …/Info.plist` (nessun updater); `codesign --force --deep --sign - /tmp/yume-pref-qa/Yume.app`. Verifica: `plutil -extract CFBundleIdentifier raw /tmp/yume-pref-qa/Yume.app/Contents/Info.plist` → `dev.yume.source-prefs-qa`. **Se non lo stampa, STOP: niente GUI QA.**
3. Adapter sintetico `/tmp/yume-pref-qa/pref-demo.js`:

```js
class DefaultExtension extends MProvider {
    getSourcePreferences() {
        return [
            { key: "quality", listPreference: { title: "Quality", summary: "Image quality", valueIndex: 1, entries: ["Original", "Medium", "Low"], entryValues: ["orig", "512", "256"] } },
            { key: "langs", multiSelectListPreference: { title: "Original languages", summary: "", entries: ["Japanese", "Korean", "Chinese"], entryValues: ["ja", "ko", "zh"], values: ["ja"] } },
            { key: "ua", editTextPreference: { title: "User agent", summary: "Sent with every request", value: "QA-Agent/1.0", dialogTitle: "User agent", dialogMessage: "" } },
            { key: "nsfw", switchPreferenceCompat: { title: "Show mature series", summary: "", value: false } },
            { key: "covers", checkBoxPreference: { title: "Load covers", summary: "", value: true } },
            { key: "broken", listPreference: { title: "Broken", entries: ["a"], entryValues: [] } }
        ];
    }
    getHeaders() { return { "User-Agent": new SharedPreferences().get("ua") }; }
    async getPopular(page) {
        const p = new SharedPreferences();
        const row = k => { const v = p.get(k); return { name: `${k} = ${typeof v}:${JSON.stringify(v)}`, link: `/${k}` }; };
        return { list: ["quality", "langs", "ua", "nsfw", "covers"].map(row), hasNextPage: false };
    }
}
```

   e `index.json` con una voce `{"name":"Pref Demo","lang":"en","version":"1.0.0","baseUrl":"https://example.invalid","sourceCodeUrl":"http://127.0.0.1:8765/pref-demo.js","sourceCodeLanguage":1,"itemType":0,"isManga":true}`. Serve la cartella con `python3 -m http.server 8765 --bind 127.0.0.1 -d /tmp/yume-pref-qa` (l'ATS dell'app ha `NSAllowsArbitraryLoads`, `scripts/build-app.sh:94-98`). Il `uniqueKey` risultante è `pref_demo_en`.
4. Seed `/tmp/yume-pref-qa/home/Library/Application Support/Yume/repositories.json` con `{"repositories":[{"name":"QA","url":"http://127.0.0.1:8765/index.json","extensionCount":0}]}` (così l'app non contatta i cataloghi pubblici).
5. Avvio: `CFFIXED_USER_HOME=/tmp/yume-pref-qa/home /tmp/yume-pref-qa/Yume.app/Contents/MacOS/Yume` (binario diretto, non `open`). Ripeti poi con `-AppleLanguages "(it)"` per le stringhe italiane.
6. Percorso e attese (screenshot a **980×620** e a finestra larga, evidenza nel tuo report):
   - Fonti → installa «Pref Demo» dai disponibili. Nella scheda installata compare il pulsante preferenze; l'help dice «Preferences for Pref Demo».
   - Il foglio mostra: menu Quality = «Medium», tre checkbox lingue con «Japanese» spuntato, campo User agent «QA-Agent/1.0», switch «Show mature series» spento, checkbox «Load covers» attivo, e la nota «Some preferences declared by this source are invalid and were ignored.» (il descrittore `broken` non deve apparire).
   - Cambia Quality → «Low», spunta «Korean», scrivi `QA-Agent/2.0` + Invio, accendi lo switch; chiudi con «Done». Seleziona «Pref Demo» in sidebar: le righe del catalogo mostrano `quality = string:"256"`, `langs = object:["ja","ko"]`, `ua = string:"QA-Agent/2.0"`, `nsfw = boolean:true`, `covers = boolean:true` (effetto sulla richiesta successiva, senza riavvio).
   - Riapri il foglio → «Restore defaults» è attivo; premilo → i controlli tornano ai default; ricarica il catalogo e verifica i valori di default (`quality = string:"512"`…).
   - Dopo il reset ripeti una modifica, chiudi e riavvia l'app: il valore modificato persiste.
   - Tastiera: Tab raggiunge tutti i controlli, ⏎ chiude con «Done», le etichette VoiceOver non sono vuote (controlla con l'ispettore accessibilità o `computer` AX).
7. Chiudi la copia QA e ferma soltanto il processo del server avviato al passo 3. Elimina solo il dominio QA creato per questa prova e sposta le sue due directory temporanee nel Cestino. Non agire sull'app installata.

**Verify**: tutte le attese del punto 6 osservate (con screenshot). Una discrepanza = difetto da correggere nello scope, non da annotare.

### Step 7: chiusura

`swift build --product Yume` → exit 0. Le modifiche dell'esecutore devono restare nei file in scope; lascia intatti eventuali cambiamenti preesistenti in entrambi i repository.

## Test plan

Nuovo file `Tests/YumeCoreTests/SourcePreferenceTests.swift`, Swift Testing, `@MainActor struct SourcePreferenceTests`. Isolamento: per ogni test `let suiteName = "yume.sourceprefs.test.\(UUID().uuidString)"; let defaults = UserDefaults(suiteName: suiteName)!; defer { defaults.removePersistentDomain(forName: suiteName) }` (modello: `LibraryStoreTests.swift:31-33`). Fixture condivisa `rawPreferences` che replica le forme reali (list `quality`, multi `langs`, text `ua`, switch `nsfw`, checkbox `covers`) usando valori neutri.

Parser (`SourcePreferenceList.parse`):
1. `parsesTheFiveDeclaredKinds` — tipo, default, ordine e stile switch/checkbox.
2. `dropsInvalidDescriptorsAndKeepsTheValidOnes` — `@Test(arguments:)` sulla tabella D4: chiave assente/vuota/non stringa, duplicata, nessun/più sotto-oggetti, entries di lunghezze diverse, `entryValues` vuoti/non stringa/duplicati → ciascuno produce **esattamente** l'issue attesa e un vicino valido sopravvive; `getSourcePreferences` che restituisce un oggetto → `.notAnArray`.
3. `normalizesDefaults` — `valueIndex: 9` → indice 0; multi `values` con elemento ignoto → filtrato; `title` mancante → `key`.
4. `acceptsTheLegacyMockDescriptor` — `{ key: "custom_ua", editTextPreference: { value: "YumeTestUA/1.0" } }` (come `JSRuntimeTests.swift:26-33`).

Store (`SourcePreferenceStore(userDefaults:)`):
5. `storesEachKindWithItsNativeType` — dopo `set`, `defaults.object(forKey: "yume.ext.demo_en.<key>")` è rispettivamente `String`, `[String]`, `String`, `Bool`, `Bool` (`CFGetTypeID(obj as CFTypeRef) == CFBooleanGetTypeID()` per i Bool); multi scritto in ordine `["ko","ja"]` viene salvato `["ja","ko"]` e senza duplicati; list non in `entryValues` → `set` torna `false` e non scrive.
6. `ignoresStoredValuesThatNoLongerMatchTheDescriptor` — list con valore fuori da `entryValues` → default; Bool con `String` salvata → default; multi con `["ja","xx"]` → `["ja"]`; multi `[]` salvato → `[]` (non il default); `scriptValue(…, descriptor: nil)` su una chiave non dichiarata → valore grezzo.
7. `sourcesDoNotShareValues` — stessi descrittori su `mangadex_it` e `mangadex_en`: `set` su `it` non cambia `en`; `reset` su `it` rimuove solo le chiavi dichiarate sotto `yume.ext.mangadex_it.` e lascia intatte `yume.ext.mangadex_it_x.quality`, `yume.ext.mangadex_en.quality`, `yume.exportFormat` e una chiave non dichiarata `yume.ext.mangadex_it.scratch`.
8. `restoreReturnsToDefaults` — dopo `reset` `object(forKey:)` è `nil` e `value(for:)` == `defaultValue` per tutte.

Runtime (adapter mock con le 5 preferenze; `getPopular` restituisce righe `name: \`${typeof v}:${Array.isArray(v)}:${JSON.stringify(v)}\``, `link: "/k"`; `JSExtensionRuntime(installedExtension:scriptSource:preferences:)`):
9. `scriptSeesTypedDefaultsAndValues` — default: `string:false:"512"`, `object:true:["ja"]`, `string:false:"QA-Agent/1.0"`, `boolean:false:false`, `boolean:true:true`; dopo `set` tipizzati le righe cambiano con gli stessi `typeof` (in particolare `boolean`, **non** `number`/`string`) e un multi vuoto è `object:true:[]`.
10. `preferenceWritesApplyToTheNextRequestOnTheSameRuntime` — **stessa istanza** di runtime: `getPopular` → default, `store.set`, `getPopular` → nuovo valore, senza ricostruzione.
11. `getStringFollowsTheDeclaredType` — su chiavi Bool/multi `getString("nsfw", "fb")` → `"fb"`; su text/list → valore risolto (D10); `setString("scratch","a")` poi `get("scratch")` → `"a"`, e un secondo runtime con `uniqueKey` diverso non lo vede.
12. `invalidDescriptorDoesNotBreakTheRuntime` — adapter con un `listPreference` senza `entryValues` e un descrittore valido: il runtime si crea, `preferenceList.descriptors.map(\.key)` contiene solo il valido, `preferenceList.issues == [.invalidEntries("broken")]`, le chiamate `getPopular` funzionano.

`YumeStore` (modello: `ExtensionCatalogTests.swift:11-40`: `ExtensionRepositoryService(baseDirectory:)`, script scritto in `service.scriptURL(for:)`, `service.saveInstalledExtensions([...])`, `YumeStore(repositoryService:downloadManager:readingProgress:library:metadataCache:sourcePreferences:)` con directory temporanea e suite `UserDefaults`):
13. `changingAPreferenceRefreshesHeadersAndRuntime` — `getHeaders` dell'adapter → `{"User-Agent": new SharedPreferences().get("ua")}`; `await store.cachedHeaders(for:)` → `QA-Agent/1.0` (ora in cache); `store.setSourcePreference(.string("Custom/2"), for: ua, source: key)`; `await store.cachedHeaders(for:)` → `Custom/2` (**fallisce oggi** per la cache da 30 min) e `try store.runtime(for: key) !== runtimeBefore`.
14. `sourceWithoutPreferencesHasAnEmptyList` — adapter senza `getSourcePreferences`: `try store.sourcePreferenceList(for:)` == `.empty`, nessun throw; `setSourcePreference` con un valore non valido per il descrittore non cambia né l'header cache né il runtime.

**Verify**: `swift test --filter SourcePreferenceTests` → tutti verdi (14 funzioni `@Test`, di cui la 2 parametrizzata).

## Done criteria

Tutti devono valere:

- [ ] `swift build --product Yume` esce con 0
- [ ] `swift test --filter SourcePreferenceTests` verde, con i test 1-14 presenti
- [ ] `swift test --filter JSRuntimeTests` e `swift test --filter ExtensionCatalogTests` verdi
- [ ] `grep -rn "preferenceDefaults\|extractPreferenceDefaults\|UserDefaults.standard" Sources/YumeCore/Runtime/` → nessun match
- [ ] `grep -rn '"yume\.ext' Sources/` → esattamente 1 match (il letterale in `SourcePreferenceStore.storageKey`)
- [ ] Le 4 chiavi nuove sono in `it.lproj/Localizable.strings` (comando del Passo 5)
- [ ] Il QA GUI del Passo 6 è completato con screenshot a 980×620 e a finestra larga, in inglese e in italiano, e gli artefatti sono nel Cestino
- [ ] `git -C ../yume-sources status --short` vuoto; `git status --short` elenca solo file in scope
- [ ] Riga di `plans/README.md` aggiornata (se applicabile)

## STOP conditions

Fermati e riporta (non improvvisare) se:

- Il codice nei punti di "Current state" non coincide con gli estratti (drift dal commit `ec176c8`).
- Il test 9 mostra `typeof` diverso da `boolean` per i Bool: prova **una sola** correzione (restituire dal blocco un `JSValue` costruito con `JSValue(bool:in: JSContext.current())` per i `.bool`); se non basta, STOP.
- Il test esistente `JSRuntimeTests.testDOMBridgeStringHelpersAndMockExtensionExecution` fallisce dopo il cut-over e due tentativi ragionevoli non lo sistemano.
- Un passo richiede di modificare un file out-of-scope (in particolare qualunque cosa in `../yume-sources`).
- Non puoi garantire l'isolamento del dominio `UserDefaults` della copia di QA (il bundle id non risulta riscritto): non eseguire il QA GUI.
- Il pulsante solo-icona non entra nella scheda a 980×620 senza troncare nome o badge e una correzione dentro `ExtensionsView.installedCard` non basta.
- Emerge che `YumeStore.sourcePreferenceList` debba creare runtime per tutte le fonti all'apertura di "Fonti" per funzionare (D11 presuppone il caricamento lazy per scheda).

## Maintenance notes

- **Adapter MangaDex, fuori scope**: `cover_quality` è dichiarata ma mai letta (`mangadex.js:215` è l'unica occorrenza; `getCover` 195-200). Dopo questo piano l'utente vedrà un controllo «Cover quality» senza effetto: va aperto un follow-up in `yume-sources` (adapter + bump di versione nel manifest, come da `README` di Yume Library). Decisione per il maintainer.
- **Cache dei dettagli (D7)**: se un adapter dichiarerà una preferenza che cambia `getDetail`/lista capitoli, serve l'invalidazione per fonte: oggi `MetadataDiskCache` salva per hash SHA-256 di `mangaId` (`fileURL(for:)`) e non conosce la fonte; andrebbe aggiunto un indice per fonte o un campo `sourceKey` nell'envelope (con `decodeIfPresent` per i file vecchi).
- **Formato chiave**: derivare `uniqueKey` diversamente in `RemoteExtensionManifest.uniqueKey` orfanizzerebbe tutti i valori `yume.ext.*`. Qualunque modifica va accompagnata da una migrazione.
- **Orfani**: i valori di fonti rimosse restano in `UserDefaults` (D8); se diventa un problema, aggiungere la pulizia in `removeExtension` previa decisione di prodotto.
- **Segreti**: i valori sono in chiaro in `UserDefaults` (non Keychain). Un futuro adapter che chieda token/password dovrà prima avere un tipo preferenza dedicato; non loggare mai i valori delle preferenze.
- **Nuovi tipi Mangayomi**: un tipo di descrittore sconosciuto viene scartato con `.unknownKind`; aggiungere il tipo nel parser, nello store e nel foglio insieme.
- **Descrittori dinamici**: `getSourcePreferences()` è valutato una volta per runtime (all'init). Descrittori che dipendono da altre preferenze non sono supportati; D6 ricostruisce il runtime a ogni scrittura, quindi in pratica verrebbero ri-valutati alla richiesta successiva, ma il foglio aperto non si aggiorna.
- **In review**: controllare (a) che il formato della chiave non sia cambiato, (b) che il test 13 fallisca se si rimuove `invalidateHeaderCache`, (c) che nessun test scriva su `UserDefaults.standard`, (d) l'assenza di `try?` dove un errore deve arrivare alla UI.
- **Rinviato esplicitamente**: reset per singola preferenza, import/export, ricarica automatica del catalogo mentre il foglio è aperto (la selezione in sidebar ricarica già al ritorno sulla fonte: `handleSelectionChange`, `YumeStore.swift:711-720`), tab "Fonti" in Impostazioni.
