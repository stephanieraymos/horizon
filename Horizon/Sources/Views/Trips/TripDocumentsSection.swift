import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct TripDocumentsSection: View {
    let store: TripDetailStore
    let familyID: UUID
    @Environment(FamilyStore.self) private var family

    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var viewing: TripDocument?
    @State private var uploading = false
    @State private var addingLink = false

    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Resources").font(.title3.bold())
                if uploading { ProgressView().controlSize(.small) }
                Spacer()
                Menu {
                    Button("Add link", systemImage: "link") { addingLink = true }
                    // A plain Button, never a `PhotosPicker`, inside a Menu: choosing the
                    // picker dismissed the menu and took the picker's presentation with
                    // it, so "Photo / image" closed the menu and did nothing (2026-09-18).
                    Button("Photo / image", systemImage: "photo") { showPhotoPicker = true }
                    Button("File (PDF…)", systemImage: "doc") { showFileImporter = true }
                } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                    .accessibilityLabel("Add document")
                    .tint(Theme.Colors.brand)
            }

            if store.documents.isEmpty {
                Text("Add links, photos, booking confirmations, tickets, or passports.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            } else {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(store.documents) { doc in
                        DocumentThumb(doc: doc)
                            .onTapGesture { open(doc) }
                            .contextMenu {
                                if let url = doc.linkURL {
                                    Link(destination: url) { Label("Open link", systemImage: "safari") }
                                }
                                Button("Delete", role: .destructive) { Task { await store.deleteDocument(doc) } }
                            }
                    }
                }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in Task { await handlePhoto(item) } }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.pdf, .image, .plainText, .item],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { Task { await handleFile(url) } }
        }
        // Above the shell when the plan is (`opensSheetsAboveShell`): a fold keeps them (horizon#9).
        .foldSafeSheet(item: $viewing) { DocumentViewer(doc: $0) }
        .foldSafeSheet(isPresented: $addingLink) {
            AddLinkSheet { url, title in
                await store.addLink(familyID: familyID, url: url, title: title,
                                    createdBy: family.currentMember?.id)
            }
        }
    }

    @Environment(\.openURL) private var openURL

    private func open(_ doc: TripDocument) {
        if let url = doc.linkURL { openURL(url) }
        else if doc.isImage { viewing = doc }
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
                    RoundedRectangle(cornerRadius: 10).fill(Color.systemFill6)
                        .overlay { ProgressView() }
                }
                .aspectRatio(1, contentMode: .fill)
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(doc.isLink ? Theme.Colors.brand.opacity(0.12) : Color.systemFill6)
                    .frame(width: 92, height: 92)
                    .overlay {
                        Image(systemName: doc.isLink ? "link" : (DocumentKind(rawValue: doc.kind)?.systemImage ?? "doc"))
                            .font(.title).foregroundStyle(Theme.Colors.brand)
                    }
            }
            Text(doc.displayName)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(2).frame(width: 92)
        }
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.horizonToolbarLabel() } }
        }
    }
}
