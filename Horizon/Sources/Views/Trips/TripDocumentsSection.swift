import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import QuickLook

/// "Documents and links" on the Notes and files tab (redesign T6): one section, two groups. The
/// documents group (`fam_trip_documents`: links, photos, PDFs; travel plans only) and the links
/// group (`tm_links`, `TripLinksSection`) stay separate tables behind one card.
struct TripDocumentsSection: View {
    let store: TripDetailStore
    let familyID: UUID
    var kind: PlanKind = .trip
    /// "Make this a booking" on a screenshot (opens the booking editor prefilled; see TripDetailView).
    var onMakeBooking: ((TripDocument) -> Void)?
    @Environment(FamilyStore.self) private var family
    @Environment(\.openURL) private var openURL

    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var viewing: TripDocument?
    @State private var previewing: TripDocument?
    @State private var deleting: TripDocument?
    /// Set by the viewer's "Make this a booking"; fired once the viewer has dismissed so two sheets never overlap.
    @State private var pendingBooking: TripDocument?
    @State private var uploading = false
    @State private var addingLink = false

    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 8)]

    private var itemCount: Int { (kind.isTravel ? store.documents.count : 0) + store.links.count }

    /// A screenshot on a plan that has no booking yet can become one.
    private func canMakeBooking(_ doc: TripDocument) -> Bool {
        onMakeBooking != nil && doc.kind == DocumentKind.screenshot.rawValue && doc.isImage
            && doc.reservationID == nil && store.reservations.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                SectionHeader(kind: .doc, title: "Documents and links",
                              meta: itemCount > 0 ? "\(itemCount) item\(itemCount == 1 ? "" : "s")" : nil)
                if uploading { ProgressView().controlSize(.small) }
                if kind.isTravel {
                    Menu {
                        Button("Add link", systemImage: "link") { addingLink = true }
                        // A plain Button, never a `PhotosPicker`, inside a Menu: choosing the
                        // picker dismissed the menu and took the picker's presentation with
                        // it, so "Photo / image" closed the menu and did nothing (2026-09-18).
                        Button("Photo / image", systemImage: "photo") { showPhotoPicker = true }
                        Button("File (PDF…)", systemImage: "doc") { showFileImporter = true }
                    } label: {
                        Label("Add document", systemImage: "plus")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .tint(DataKind.doc.color)
                    .accessibilityLabel("Add document")
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                // Travel Documents are trip-only: passports, boarding passes.
                if kind.isTravel { documentsGroup }
                TripLinksSection(store: store, kind: kind)
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .horizonCard()
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in Task { await handlePhoto(item) } }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.pdf, .image, .plainText, .item],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { Task { await handleFile(url) } }
        }
        // Above the shell when the plan is (`opensSheetsAboveShell`): a fold keeps them (horizon#9).
        .foldSafeSheet(item: $viewing, onDismiss: {
            if let doc = pendingBooking { pendingBooking = nil; onMakeBooking?(doc) }
        }) { doc in
            DocumentViewer(doc: doc, canMakeBooking: canMakeBooking(doc)) { pendingBooking = doc }
        }
        .foldSafeSheet(item: $previewing) { FilePreviewSheet(doc: $0) }
        .foldSafeSheet(isPresented: $addingLink) {
            AddLinkSheet { url, title in
                await store.addLink(familyID: familyID, url: url, title: title,
                                    createdBy: family.currentMember?.id)
            }
        }
        .confirmDelete(item: $deleting,
                       title: { "Delete \($0.displayName)?" },
                       message: { $0.storagePath != nil ? "The file is removed from the trip too." : nil },
                       action: { doc in Task { await store.deleteDocument(doc) } })
    }

    private var documentsGroup: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Documents").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            if store.documents.isEmpty {
                Text("Add links, photos, booking confirmations, tickets, or passports.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(store.documents) { doc in
                        // One gesture: a plain Button, with the menu on long press.
                        Button { open(doc) } label: { DocumentThumb(doc: doc) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(doc.displayName)
                            .contextMenu {
                                if let url = doc.linkURL {
                                    Link(destination: url) { Label("Open link", systemImage: "safari") }
                                }
                                if canMakeBooking(doc) {
                                    Button("Make this a booking", systemImage: "ticket") { onMakeBooking?(doc) }
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = doc }
                            }
                    }
                }
            }
        }
    }

    private func open(_ doc: TripDocument) {
        if let url = doc.linkURL { openURL(url) }
        else if doc.isImage { viewing = doc }
        // PDFs and other files used to do nothing on tap (T-90); they open a Quick Look preview.
        else if doc.storagePath != nil { previewing = doc }
    }

    private func handlePhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        uploading = true; defer { uploading = false; photoItem = nil }
        // Downscale + re-encode first: the raw picker bytes are full-res HEIC, which
        // we were storing under a .jpg name and image/jpeg content type (wrong type
        // on the object, and megabytes of Storage egress on every thumbnail load).
        guard let data = await item.loadUploadJPEG() else {
            ActionErrors.shared.report("Couldn't read that photo. If it's stored in iCloud, open it in Photos once, then try again.")
            return
        }
        let name = "photo-\(Int(Date().timeIntervalSince1970)).jpg"
        await store.addDocument(familyID: familyID, data: data, fileName: name,
                                contentType: "image/jpeg", kind: .screenshot,
                                createdBy: family.currentMember?.id)
    }

    private func handleFile(_ url: URL) async {
        uploading = true; defer { uploading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let raw: Data
        do { raw = try Data(contentsOf: url) } catch {
            ActionErrors.shared.report("read that file", error)
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        var data = raw
        var fileName = url.lastPathComponent
        var contentType = type?.preferredMIMEType ?? "application/octet-stream"
        // A photo from Files goes up downscaled, like the photo pickers' (horizon#2).
        if type?.conforms(to: .image) ?? false, let image = ImageDownscale.prepared(raw) {
            data = image.data
            fileName = url.deletingPathExtension().lastPathComponent + "." + image.fileExtension
            contentType = image.contentType
        }
        let kind: DocumentKind = (type?.conforms(to: .pdf) ?? false) ? .pdf : .other
        await store.addDocument(familyID: familyID, data: data, fileName: fileName,
                                contentType: contentType, kind: kind, createdBy: family.currentMember?.id)
    }
}

private struct DocumentThumb: View {
    let doc: TripDocument

    var body: some View {
        VStack(spacing: 4) {
            if doc.isImage {
                CachedStorageImage(path: doc.storagePath) {
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Color.systemFill6)
                        .overlay { ProgressView() }
                }
                .aspectRatio(1, contentMode: .fill)
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(DataKind.doc.tint)
                    .frame(width: 92, height: 92)
                    .overlay {
                        Image(systemName: doc.isLink ? "link" : (DocumentKind(rawValue: doc.kind)?.systemImage ?? "doc"))
                            .font(.title).foregroundStyle(DataKind.doc.color)
                    }
            }
            Text(doc.displayName)
                .font(.footnote).foregroundStyle(.secondary).lineLimit(2).frame(width: 92)
        }
        .contentShape(Rectangle())
    }
}

/// Add a link resource — URL required, pretty name optional.
private struct AddLinkSheet: View {
    /// Returns false on failure (already reported), and the sheet stays open.
    let onAdd: (_ url: String, _ title: String?) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var title = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Link") {
                    TextField("https://…", text: $url)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if !targetEnvironment(macCatalyst)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                }
                Section {
                    TextField("Name (optional)", text: $title)
                } footer: {
                    Text(title.trimmingCharacters(in: .whitespaces).isEmpty && !url.isEmpty
                         ? "Will show as “\(prettyURLText(url))”."
                         : "Leave blank to show a tidy version of the link.")
                }
            }
            .navigationTitle("Add Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", systemImage: "checkmark") { Task { if await onAdd(url, title.nilIfBlank) { dismiss() } } }.horizonToolbarLabel()
                        .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

private struct DocumentViewer: View {
    let doc: TripDocument
    var canMakeBooking = false
    /// Called before the viewer dismisses itself; the caller opens the booking editor once it is gone.
    var makeBooking: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CachedStorageImage(path: doc.storagePath) {
                ProgressView()
            }
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(doc.title ?? "Document")
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() }
                if canMakeBooking {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Make this a booking", systemImage: "ticket") { makeBooking(); dismiss() }.horizonToolbarLabel()
                    }
                }
            }
        }
    }
}

/// A PDF or other file in Quick Look: fetched through a signed URL into a temp file, removed on close.
private struct FilePreviewSheet: View {
    let doc: TripDocument
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading

    private enum Phase { case loading, ready(URL), failed }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ready(let url):
                    QuickLookPreview(url: url).ignoresSafeArea(edges: .bottom)
                case .failed:
                    VStack(spacing: Theme.Spacing.s) {
                        Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("Couldn't open this file.").font(.subheadline)
                        Button("Try again") { phase = .loading; Task { await load() } }
                            .buttonStyle(HorizonPrimaryButtonStyle())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(doc.displayName)
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() } }
        }
        .task { await load() }
        .onDisappear {
            if case .ready(let url) = phase { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
    }

    private func load() async {
        guard let path = doc.storagePath else { phase = .failed; return }
        do {
            let signed = try await StorageService.signedURL(path: path)
            let (data, _) = try await URLSession.shared.data(from: signed)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Quick Look picks the viewer from the extension: keep the stored one if the name has none.
            var name = doc.fileName?.nilIfBlank ?? "document"
            if (name as NSString).pathExtension.isEmpty {
                let ext = (path as NSString).pathExtension
                if !ext.isEmpty { name += "." + ext }
            }
            let file = dir.appendingPathComponent(name)
            try data.write(to: file)
            phase = .ready(file)
        } catch {
            if !Task.isCancelled { ActionErrors.shared.report("open that file", error); phase = .failed }
        }
    }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
