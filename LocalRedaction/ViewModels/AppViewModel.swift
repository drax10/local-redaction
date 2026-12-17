import AppKit
import SwiftUI

@MainActor
final class AppViewModel: ObservableObject {
    @Published var state: AppState = .upload
    @Published var candidates: [RedactionCandidate] = [] {
        didSet {
            didCopy = false
            if !persistSuppressed {
                refreshRedactionOutput()
                schedulePersist()
            }
        }
    }
    @Published var originalText = ""
    @Published private(set) var redactedPreview = "" {
        didSet {
            if redactedPreview != oldValue { updateSearchMatches() }
        }
    }
    @Published private(set) var tagsByID: [UUID: String] = [:]
    @Published var processingStatus = "Preparando…"
    @Published var processingProgress: Double = 0
    @Published var sourceFileName = ""
    @Published var errorMessage: String?
    @Published var didCopy = false
    @Published var isImporterPresented = false
    @Published var selectedPreviewText = ""
    @Published var focusedCandidateID: RedactionCandidate.ID?
    @Published var highlightPulse = 0
    @Published var cachedDocuments: [CachedDocumentSummary] = []
    @Published var selectedDocumentID: CachedDocumentSummary.ID? {
        didSet {
            guard selectedDocumentID != oldValue else { return }
            if let selectedDocumentID {
                if !sidebarSelection.contains(selectedDocumentID) {
                    sidebarSelection = [selectedDocumentID]
                }
            } else {
                sidebarSelection = []
            }
        }
    }
    /// Rows highlighted in the sidebar (⌘-click / ⇧-click for several).
    @Published var sidebarSelection: Set<CachedDocumentSummary.ID> = [] {
        didSet {
            if sidebarSelection != oldValue { didCopySelection = false }
        }
    }
    @Published var didCopySelection = false
    /// Click-only multi-select: rows show checkboxes and a click toggles them.
    @Published var isSidebarSelecting = false
    @Published var sidebarSearch = ""
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    @Published var inFlightID: UUID?
    @Published var inFlightFileName = ""
    @Published var duplicatePrompt: DuplicateScanPrompt?
    @Published var placeholderRules: [CustomPlaceholderRule] = []
    @Published var nameTagStyle: NameTagStyle = NameTagStyle(
        rawValue: UserDefaults.standard.string(forKey: NameTagStyle.defaultsKey) ?? ""
    ) ?? .numbered {
        didSet {
            guard nameTagStyle != oldValue else { return }
            UserDefaults.standard.set(nameTagStyle.rawValue, forKey: NameTagStyle.defaultsKey)
            refreshRedactionOutput()
        }
    }
    /// Text typed in the document search field above the preview.
    @Published var documentSearch = "" {
        didSet {
            guard documentSearch != oldValue else { return }
            currentSearchMatch = 0
            updateSearchMatches()
        }
    }
    @Published private(set) var searchMatches: [NSRange] = []
    @Published var currentSearchMatch = 0
    @Published var searchFocusRequest = 0
    @Published var isSearchExpanded = false
    /// Row whose etiqueta is being edited in the sheet.
    @Published var editingTagCandidateID: RedactionCandidate.ID?

    var selectedCount: Int {
        candidates.filter(\.isSelected).count
    }

    var navigationTitle: String {
        switch state {
        case .upload: "Redacción Local"
        case .processing: "Analizando"
        case .reviewing, .completed:
            sourceFileName.isEmpty ? "Revisión" : redactedSourceFileName
        }
    }

    /// The open document's file name with its selected findings swapped for tags.
    var redactedSourceFileName: String {
        RedactionEngine.redactTitle(sourceFileName, candidates: candidates, tags: tagsByID)
    }

    var canOpenDocument: Bool {
        true
    }

    var canStartOver: Bool {
        state == .reviewing || state == .completed || state == .processing || inFlightID != nil
    }

    var canRedactSelection: Bool {
        let snippet = selectedPreviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        return RedactionSelection.isRedactable(snippet)
            && !TextSpanLocator.nsRanges(of: snippet, in: originalText).isEmpty
    }

    var canCopyRedactedText: Bool {
        (state == .reviewing || state == .completed) && !originalText.isEmpty
    }

    var filteredDocuments: [CachedDocumentSummary] {
        sidebarDocuments.filter { $0.matches(sidebarSearch) }
    }

    var sidebarDocuments: [CachedDocumentSummary] {
        var items = cachedDocuments
        if let inFlightID, !items.contains(where: { $0.id == inFlightID }) {
            items.insert(inFlightPlaceholder(id: inFlightID), at: 0)
        }
        return items
    }

    func isProcessingDocument(_ id: UUID) -> Bool {
        inFlightID == id
    }

    /// Text to find in the redacted preview for the focused table row.
    var focusedPreviewNeedle: String {
        guard let id = focusedCandidateID,
              let candidate = candidates.first(where: { $0.id == id }) else {
            return ""
        }
        return candidate.isSelected ? (tagsByID[candidate.id] ?? tag(for: candidate)) : candidate.originalText
    }

    // MARK: Document search

    func focusDocumentSearch() {
        isSearchExpanded = true
        searchFocusRequest += 1
    }

    func closeDocumentSearch() {
        documentSearch = ""
        isSearchExpanded = false
    }

    var usesNameInitials: Bool {
        get { nameTagStyle == .initials }
        set { nameTagStyle = newValue ? .initials : .numbered }
    }

    func nextSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        currentSearchMatch = (currentSearchMatch + 1) % searchMatches.count
    }

    func previousSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        currentSearchMatch = (currentSearchMatch - 1 + searchMatches.count) % searchMatches.count
    }

    func clearDocumentSearch() {
        documentSearch = ""
    }

    /// Case- and accent-insensitive, so "hernandez" finds "HERNÁNDEZ".
    private func updateSearchMatches() {
        let query = documentSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            if !searchMatches.isEmpty { searchMatches = [] }
            return
        }
        let haystack = redactedPreview as NSString
        var ranges: [NSRange] = []
        var searchRange = NSRange(location: 0, length: haystack.length)
        while searchRange.length > 0 {
            let found = haystack.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                range: searchRange,
                locale: Locale(identifier: "es_MX")
            )
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found)
            let next = found.location + found.length
            searchRange = NSRange(location: next, length: haystack.length - next)
        }
        searchMatches = ranges
        if currentSearchMatch >= ranges.count {
            currentSearchMatch = max(0, ranges.count - 1)
        }
    }

    func pulsePreviewHighlight() {
        highlightPulse += 1
    }

    private let extractionService = PIIExtractionService()
    private let cacheStore = DocumentCacheStore.shared
    private let placeholderStore = CustomPlaceholderStore.shared
    private var processingTask: Task<Void, Never>?
    private var persistTask: Task<Void, Never>?
    private var placeholderPersistTask: Task<Void, Never>?
    private var persistSuppressed = false
    private var currentFileHash = ""
    private var redactionIndex = RedactionIndex()

    init() {
        ScanNotificationService.shared.onOpenDocument = { [weak self] id in
            self?.selectCachedDocument(id: id)
        }
        Task { await loadPersistedState() }
    }

    func presentOpenPanel() {
        isImporterPresented = true
    }

    func process(url: URL) {
        guard DocumentTextExtractor.isSupported(url: url) else {
            errorMessage = DocumentExtractionError.unsupportedFileType(
                url.pathExtension.isEmpty ? "desconocido" : url.pathExtension
            ).localizedDescription
            return
        }
        duplicatePrompt = nil
        processingTask?.cancel()
        ScanNotificationService.shared.requestAccessIfNeeded()
        processingTask = Task { await processFile(at: url, replacingID: nil) }
    }

    func openExistingInsteadOfRescan() {
        guard let prompt = duplicatePrompt else { return }
        duplicatePrompt = nil
        processingTask = Task { await openCachedDocument(id: prompt.existing.id) }
    }

    func rescanExistingDocument() {
        guard let prompt = duplicatePrompt else { return }
        duplicatePrompt = nil
        processingTask?.cancel()
        ScanNotificationService.shared.requestAccessIfNeeded()
        processingTask = Task { await processFile(at: prompt.url, replacingID: prompt.existing.id) }
    }

    func dismissDuplicatePrompt() {
        duplicatePrompt = nil
    }

    func cancelProcessing() {
        processingTask?.cancel()
        processingTask = nil
    }

    func showDropZone() {
        selectedDocumentID = nil
        persistSuppressed = true
        state = .upload
        candidates = []
        originalText = ""
        redactedPreview = ""
        tagsByID = [:]
        redactionIndex = RedactionIndex()
        sourceFileName = inFlightFileName
        didCopy = false
        errorMessage = nil
        selectedPreviewText = ""
        focusedCandidateID = nil
        highlightPulse = 0
        persistSuppressed = false
        if inFlightID == nil {
            processingStatus = "Preparando…"
            processingProgress = 0
            sourceFileName = ""
            currentFileHash = ""
        }
    }

    func processFile(at url: URL, replacingID: UUID?) async {
        let jobID = replacingID ?? UUID()
        beginInFlight(id: jobID, fileName: url.lastPathComponent)

        processingStatus = "Comprobando el archivo…"
        do {
            let hash = try await DocumentTextExtractor.fileFingerprint(from: url)
            try Task.checkCancellation()
            currentFileHash = hash

            if replacingID == nil, let existing = cachedDocuments.first(where: { $0.fileHash == hash }) {
                guard inFlightID == jobID else { return }
                let wasWatching = selectedDocumentID == jobID
                clearInFlight()
                duplicatePrompt = DuplicateScanPrompt(url: url, existing: existing)
                if wasWatching {
                    showDropZone()
                }
                return
            }

            let fileName = url.lastPathComponent
            let text = try await DocumentTextExtractor.extract(from: url) { progress, status in
                await self.applyProgress(progress, status: status, jobID: jobID)
            }
            try Task.checkCancellation()
            guard inFlightID == jobID else { return }

            var extracted = try await extractionService.extract(from: text) { progress, status in
                await self.applyProgress(progress, status: status, jobID: jobID)
            }
            try Task.checkCancellation()
            guard inFlightID == jobID else { return }

            applyProgress(1.0, status: "Revisando el nombre del archivo…", jobID: jobID)
            extracted += try await extractionService.extractFromFileName(fileName, existing: extracted)
            try Task.checkCancellation()
            guard inFlightID == jobID else { return }

            await saveFinishedDocument(
                id: jobID,
                fileName: fileName,
                hash: hash,
                text: text,
                candidates: extracted
            )

            guard inFlightID == jobID else { return }
            let stillSelected = selectedDocumentID == jobID
            clearInFlight()

            if stillSelected {
                persistSuppressed = true
                sourceFileName = fileName
                originalText = text
                currentFileHash = hash
                candidates = extracted
                focusedCandidateID = nil
                selectedPreviewText = ""
                persistSuppressed = false
                refreshRedactionOutput()
                selectedDocumentID = jobID
                state = .reviewing
            }

            ScanNotificationService.shared.notifyScanFinished(
                id: jobID,
                fileName: fileName,
                findingCount: extracted.count,
                userIsWatching: stillSelected
            )
        } catch is CancellationError {
            guard inFlightID == jobID else { return }
            let wasWatching = selectedDocumentID == jobID
            clearInFlight()
            if wasWatching {
                showDropZone()
            }
        } catch {
            guard inFlightID == jobID else { return }
            let wasWatching = selectedDocumentID == jobID
            clearInFlight()
            if wasWatching {
                errorMessage = error.localizedDescription
                showDropZone()
            }
        }
    }

    func openCachedDocument(id: UUID) async {
        guard let record = await cacheStore.loadRecord(id: id) else { return }
        persistTask?.cancel()
        persistSuppressed = true
        selectedDocumentID = record.summary.id
        sourceFileName = record.summary.fileName
        originalText = record.originalText
        currentFileHash = record.summary.fileHash
        candidates = record.candidates
        focusedCandidateID = nil
        selectedPreviewText = ""
        didCopy = false
        errorMessage = nil
        persistSuppressed = false
        refreshRedactionOutput()
        state = .reviewing
    }

    func selectCachedDocument(id: UUID?) {
        guard let id else { return }
        if id == inFlightID {
            selectedDocumentID = id
            sourceFileName = inFlightFileName
            state = .processing
            return
        }
        guard id != selectedDocumentID || state != .reviewing else { return }
        Task { await openCachedDocument(id: id) }
    }

    func deleteCachedDocument(id: UUID) {
        if id == inFlightID {
            cancelProcessing()
            return
        }
        Task {
            persistTask?.cancel()
            try? await cacheStore.delete(id: id)
            cachedDocuments.removeAll { $0.id == id }
            if selectedDocumentID == id {
                showDropZone()
            }
        }
    }

    func addRedaction(fromSelectedText snippet: String) {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RedactionSelection.isRedactable(trimmed) else { return }
        guard let firstRange = TextSpanLocator.nsRanges(of: trimmed, in: originalText).first,
              let stringRange = Range(firstRange, in: originalText) else { return }

        selectedPreviewText = ""

        let exact = String(originalText[stringRange])
        let normalized = TextSpanLocator.normalized(exact)

        if let existingIndex = candidates.firstIndex(where: {
            TextSpanLocator.normalized($0.originalText) == normalized
        }) {
            candidates[existingIndex].isSelected = true
            return
        }

        let guessedType = ClassificationService.classifyDeterministic(trimmed)
        let candidate = RedactionCandidate(originalText: exact, type: guessedType)
        candidates.insert(candidate, at: insertionIndex(for: exact))

        Task {
            let refined = await ClassificationService.classify(trimmed)
            guard let index = candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
            if candidates[index].type == guessedType {
                candidates[index].type = refined
            }
        }
    }

    func redactSelectedText() {
        addRedaction(fromSelectedText: selectedPreviewText)
    }

    private func insertionIndex(for snippet: String) -> Int {
        guard let snippetRange = TextSpanLocator.nsRanges(of: snippet, in: originalText).first else {
            return candidates.count
        }

        for (index, candidate) in candidates.enumerated() {
            if let candidateRange = TextSpanLocator.nsRanges(of: candidate.originalText, in: originalText).first,
               candidateRange.location > snippetRange.location {
                return index
            }
        }
        return candidates.count
    }

    func tag(for candidate: RedactionCandidate) -> String {
        tagsByID[candidate.id] ?? "[\(candidate.type.tagLabel) -]"
    }

    func hasCustomPlaceholder(for candidate: RedactionCandidate) -> Bool {
        placeholderLookup[TextSpanLocator.normalized(candidate.originalText)] != nil
    }

    func placeholderBinding(for candidate: RedactionCandidate) -> Binding<String> {
        Binding(
            get: { self.tagsByID[candidate.id] ?? self.tag(for: candidate) },
            set: { self.setCustomPlaceholder(for: candidate, proposed: $0) }
        )
    }

    func setCustomPlaceholder(for candidate: RedactionCandidate, proposed: String) {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = TextSpanLocator.normalized(candidate.originalText)
        guard !key.isEmpty else { return }

        let defaultTag = defaultNumberedTag(for: candidate)
        if trimmed.isEmpty || trimmed == defaultTag {
            clearCustomPlaceholder(for: candidate)
            return
        }

        if let index = placeholderRules.firstIndex(where: { $0.normalizedKey == key }) {
            guard placeholderRules[index].placeholder != trimmed else { return }
            placeholderRules[index].placeholder = trimmed
            placeholderRules[index].originalText = candidate.originalText
        } else {
            placeholderRules.append(
                CustomPlaceholderRule(originalText: candidate.originalText, placeholder: trimmed)
            )
        }
        refreshRedactionOutput()
        schedulePlaceholderPersist()
    }

    /// Ready-made etiquetas offered in the edit sheet.
    func suggestedTags(for candidate: RedactionCandidate) -> [String] {
        var suggestions = [defaultNumberedTag(for: candidate)]
        if candidate.type == .name {
            if let initials = NameTagStyle.initials.initials(for: candidate.originalText) {
                suggestions.append(initials)
                suggestions.append("[\(initials)]")
            }
        }
        var seen = Set<String>()
        return suggestions.filter { seen.insert($0).inserted }
    }

    func clearCustomPlaceholder(for candidate: RedactionCandidate) {
        let key = TextSpanLocator.normalized(candidate.originalText)
        let count = placeholderRules.count
        placeholderRules.removeAll { $0.normalizedKey == key }
        guard placeholderRules.count != count else { return }
        refreshRedactionOutput()
        schedulePlaceholderPersist()
    }

    func copyToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(redactedPreview, forType: .string)
        didCopy = true
    }

    /// Selected sidebar documents that can be copied, in sidebar order.
    var copyableSidebarSelection: [CachedDocumentSummary] {
        cachedDocuments.filter { sidebarSelection.contains($0.id) && $0.id != inFlightID }
    }

    func beginSidebarSelection() {
        sidebarSelection = []
        isSidebarSelecting = true
    }

    func endSidebarSelection() {
        isSidebarSelecting = false
        sidebarSelection = selectedDocumentID.map { [$0] } ?? []
    }

    func toggleSidebarSelection(_ id: UUID) {
        guard id != inFlightID else { return }
        if sidebarSelection.contains(id) {
            sidebarSelection.remove(id)
        } else {
            sidebarSelection.insert(id)
        }
    }

    /// Whether every copyable document in the (filtered) sidebar is checked.
    var allSidebarDocumentsSelected: Bool {
        let ids = filteredDocuments.map(\.id).filter { $0 != inFlightID }
        return !ids.isEmpty && ids.allSatisfy(sidebarSelection.contains)
    }

    func toggleSelectAllSidebarDocuments() {
        let ids = filteredDocuments.map(\.id).filter { $0 != inFlightID }
        if allSidebarDocumentsSelected {
            sidebarSelection.subtract(ids)
        } else {
            sidebarSelection.formUnion(ids)
        }
    }

    /// Copies the redacted text of every selected sidebar document at once.
    func copySelectedDocuments() async {
        let documents = copyableSidebarSelection
        guard !documents.isEmpty else { return }
        let lookup = placeholderLookup
        let style = nameTagStyle
        var sections: [String] = []
        for document in documents {
            let text: String
            let title: String
            if document.id == selectedDocumentID, state == .reviewing || state == .completed {
                text = redactedPreview
                title = redactedSourceFileName
            } else {
                guard let record = await cacheStore.loadRecord(id: document.id) else { continue }
                let tags = RedactionEngine.numberedTags(
                    for: record.candidates,
                    customPlaceholders: lookup,
                    nameStyle: style
                )
                text = Self.redactedText(for: record, tags: tags)
                title = RedactionEngine.redactTitle(document.fileName, candidates: record.candidates, tags: tags)
            }
            sections.append("# \(title)\n\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard !sections.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sections.joined(separator: "\n\n\n"), forType: .string)
        didCopySelection = true
    }

    private static func redactedText(for record: CachedDocumentRecord, tags: [UUID: String]) -> String {
        var index = RedactionIndex()
        index.synchronize(token: record.summary.id.uuidString, text: record.originalText, candidates: record.candidates)
        return index.apply(
            text: record.originalText,
            tags: tags,
            selectedIDs: Set(record.candidates.filter(\.isSelected).map(\.id))
        )
    }

    func startOver() {
        showDropZone()
    }

    func selectAll(_ selected: Bool) {
        setSelected(selected, type: nil)
    }

    /// Categories present in the current document, in a stable order.
    var presentTypes: [PIIType] {
        let present = Set(candidates.map(\.type))
        return PIIType.allCases.filter { present.contains($0) }
    }

    func count(of type: PIIType?) -> (selected: Int, total: Int) {
        var selected = 0
        var total = 0
        for candidate in candidates where type == nil || candidate.type == type {
            total += 1
            if candidate.isSelected { selected += 1 }
        }
        return (selected, total)
    }

    /// Selects or clears every finding, or only those of one category.
    /// Writes the array once so the preview is rebuilt a single time.
    func setSelected(_ selected: Bool, type: PIIType?) {
        var updated = candidates
        var changed = false
        for index in updated.indices where type == nil || updated[index].type == type {
            if updated[index].isSelected != selected {
                updated[index].isSelected = selected
                changed = true
            }
        }
        if changed {
            candidates = updated
        }
    }

    func setSelected(_ selected: Bool, ids: Set<RedactionCandidate.ID>) {
        var updated = candidates
        var changed = false
        for index in updated.indices where ids.contains(updated[index].id) && updated[index].isSelected != selected {
            updated[index].isSelected = selected
            changed = true
        }
        if changed {
            candidates = updated
        }
    }

    /// Two bindings — "any selected" and "all selected" — so a SwiftUI
    /// `Toggle(sources:)` shows a mixed (–) state when only some are included.
    func selectionSources(for type: PIIType?) -> [Binding<Bool>] {
        let any = Binding<Bool>(
            get: { self.count(of: type).selected > 0 },
            set: { self.setSelected($0, type: type) }
        )
        let all = Binding<Bool>(
            get: {
                let counts = self.count(of: type)
                return counts.total > 0 && counts.selected == counts.total
            },
            set: { self.setSelected($0, type: type) }
        )
        return [any, all]
    }

    private func applyProgress(_ progress: Double, status: String, jobID: UUID? = nil) {
        if let jobID, inFlightID != jobID { return }
        processingProgress = progress
        processingStatus = status
    }

    private var placeholderLookup: [String: String] {
        var map: [String: String] = [:]
        for rule in placeholderRules {
            map[rule.normalizedKey] = rule.placeholder
        }
        return map
    }

    private func defaultNumberedTag(for candidate: RedactionCandidate) -> String {
        let key = TextSpanLocator.normalized(candidate.originalText)
        var without = placeholderLookup
        without.removeValue(forKey: key)
        let tags = RedactionEngine.numberedTags(
            for: candidates,
            customPlaceholders: without,
            nameStyle: nameTagStyle
        )
        return tags[candidate.id] ?? "[\(candidate.type.tagLabel) -]"
    }

    private func refreshRedactionOutput() {
        let token = "\(selectedDocumentID?.uuidString ?? sourceFileName)|\((originalText as NSString).length)"
        redactionIndex.synchronize(token: token, text: originalText, candidates: candidates)
        tagsByID = RedactionEngine.numberedTags(
            for: candidates,
            customPlaceholders: placeholderLookup,
            nameStyle: nameTagStyle
        )
        redactedPreview = redactionIndex.apply(
            text: originalText,
            tags: tagsByID,
            selectedIDs: Set(candidates.filter(\.isSelected).map(\.id))
        )
    }

    private func loadPersistedState() async {
        placeholderRules = await placeholderStore.load()
        cachedDocuments = await cacheStore.loadSummaries()
        if state == .reviewing || state == .completed {
            refreshRedactionOutput()
        }
    }

    private func schedulePlaceholderPersist() {
        placeholderPersistTask?.cancel()
        placeholderPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            let rules = self.placeholderRules
            try? await self.placeholderStore.save(rules)
        }
    }

    private func schedulePersist() {
        guard !persistSuppressed, selectedDocumentID != nil, state == .reviewing || state == .completed else {
            return
        }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self?.persistCurrentDocument(immediate: true)
        }
    }

    private func beginInFlight(id: UUID, fileName: String) {
        inFlightID = id
        inFlightFileName = fileName
        selectedDocumentID = id
        sourceFileName = fileName
        processingProgress = 0.04
        processingStatus = "Leyendo el documento…"
        state = .processing
        didCopy = false
        errorMessage = nil
        focusedCandidateID = nil
        selectedPreviewText = ""
        persistSuppressed = true
        candidates = []
        originalText = ""
        redactedPreview = ""
        tagsByID = [:]
        redactionIndex = RedactionIndex()
        persistSuppressed = false
    }

    private func clearInFlight() {
        inFlightID = nil
        inFlightFileName = ""
    }

    private func inFlightPlaceholder(id: UUID) -> CachedDocumentSummary {
        CachedDocumentSummary(
            id: id,
            fileName: inFlightFileName,
            fileHash: currentFileHash,
            processedAt: Date(),
            updatedAt: Date(),
            candidateCount: 0,
            searchPreview: inFlightFileName.lowercased()
        )
    }

    private func saveFinishedDocument(
        id: UUID,
        fileName: String,
        hash: String,
        text: String,
        candidates: [RedactionCandidate]
    ) async {
        let now = Date()
        let existing = cachedDocuments.first(where: { $0.id == id })
        let summary = CachedDocumentSummary(
            id: id,
            fileName: fileName,
            fileHash: hash,
            processedAt: existing?.processedAt ?? now,
            updatedAt: now,
            candidateCount: candidates.count,
            searchPreview: Self.searchPreview(fileName: fileName, text: text)
        )
        let record = CachedDocumentRecord(
            summary: summary,
            originalText: text,
            candidates: candidates
        )
        do {
            try await cacheStore.save(record)
            if let index = cachedDocuments.firstIndex(where: { $0.id == id }) {
                cachedDocuments[index] = summary
            } else {
                cachedDocuments.insert(summary, at: 0)
            }
            cachedDocuments.sort { $0.updatedAt > $1.updatedAt }
        } catch {
            if selectedDocumentID == id {
                errorMessage = "No se pudo guardar el documento en el historial."
            }
        }
    }

    private func persistCurrentDocument(immediate: Bool) async {
        guard !originalText.isEmpty, !sourceFileName.isEmpty else { return }
        guard let id = selectedDocumentID ?? inFlightID else { return }
        await saveFinishedDocument(
            id: id,
            fileName: sourceFileName,
            hash: currentFileHash,
            text: originalText,
            candidates: candidates
        )
        if selectedDocumentID == nil {
            selectedDocumentID = id
        }
    }

    private static func searchPreview(fileName: String, text: String) -> String {
        fileName.lowercased() + "\n" + text.prefix(2_000).lowercased()
    }
}

#if DEBUG
extension AppViewModel {
    static func preview(state: AppState) -> AppViewModel {
        let viewModel = AppViewModel()
        viewModel.persistSuppressed = true
        viewModel.state = state
        viewModel.sourceFileName = "contrato-ejemplo.txt"
        viewModel.originalText = SampleDocument.contrato
        viewModel.processingStatus = "Analizando nombres y domicilios…"
        viewModel.processingProgress = 0.62
        viewModel.candidates = [
            RedactionCandidate(originalText: "Juan Carlos Hernández López", type: .name),
            RedactionCandidate(originalText: "HEHL850315AB1", type: .rfc),
            RedactionCandidate(originalText: "HELJ850315HDFRRN09", type: .curp),
            RedactionCandidate(originalText: "Calle Morelos 123", type: .address),
            RedactionCandidate(originalText: "+52 55 1234 5678", type: .phone),
            RedactionCandidate(originalText: "juan.hernandez@correo.com", type: .email),
            RedactionCandidate(originalText: "012180001234567897", type: .clabe)
        ]
        let summary = CachedDocumentSummary(
            id: UUID(),
            fileName: "contrato-ejemplo.txt",
            fileHash: "preview",
            processedAt: Date(),
            updatedAt: Date(),
            candidateCount: viewModel.candidates.count,
            searchPreview: "contrato-ejemplo.txt"
        )
        viewModel.cachedDocuments = [summary]
        viewModel.selectedDocumentID = summary.id
        if state == .processing {
            viewModel.inFlightID = summary.id
            viewModel.inFlightFileName = summary.fileName
        }
        viewModel.placeholderRules = [
            CustomPlaceholderRule(originalText: "Juan Carlos Hernández López", placeholder: "JCHL")
        ]
        viewModel.persistSuppressed = false
        viewModel.refreshRedactionOutput()
        return viewModel
    }
}

enum SampleDocument {
    static let contrato = """
    CONTRATO DE PRESTACIÓN DE SERVICIOS PROFESIONALES

    En la Ciudad de México, a 18 de septiembre de 2026, comparecen:

    Por una parte, el C. Juan Carlos Hernández López, por su propio derecho, con RFC HEHL850315AB1 y CURP HELJ850315HDFRRN09, con domicilio en Calle Morelos 123, Colonia Centro, Ciudad de México, C.P. 06000.

    Teléfono: +52 55 1234 5678
    Correo electrónico: juan.hernandez@correo.com
    CLABE interbancaria: 012180001234567897
    """
}
#endif
