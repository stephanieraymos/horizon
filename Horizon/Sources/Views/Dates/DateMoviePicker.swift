import SwiftUI

/// Small TMDB poster with a film placeholder.
struct MoviePoster: View {
    let urlString: String?
    let width: CGFloat

    var body: some View {
        CachedRemoteImage(url: urlString.flatMap(URL.init(string:))) {
            ZStack {
                Color.secondary.opacity(0.18)
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .scaledToFill()
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Searchable picker over the whole Popcorn movie library.
struct DateMoviePicker: View {
    @Binding var selection: UUID?

    @Environment(DateMoviesStore.self) private var movies
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var matches: [DateMovie] {
        guard let q = query.nilIfBlank else { return movies.library }
        return movies.library.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        let sections = DateMovie.pickerSections(matches)
        NavigationStack {
            List {
                if selection != nil {
                    Section {
                        Button("Remove movie", role: .destructive) {
                            selection = nil
                            dismiss()
                        }
                    }
                }
                if let error = movies.error {
                    Section {
                        Text(error).foregroundStyle(.secondary)
                        Button("Try again") { Task { await movies.loadLibrary() } }
                    }
                }
                section("In theaters & opening soon", sections.inTheaters)
                section("Want to watch", sections.wanted)
                section("Everything else", sections.rest)
            }
            .overlay {
                if matches.isEmpty && movies.error == nil {
                    if movies.isLoading {
                        ProgressView()
                    } else if query.nilIfBlank != nil {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ContentUnavailableView("No movies in Popcorn yet", systemImage: "film")
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search movies")
            .navigationTitle("Movie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.horizonToolbarLabel() }
            }
        }
        // The date form is permanently in edit mode; this list must not be.
        .environment(\.editMode, .constant(.inactive))
        .task { await movies.loadLibrary() }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [DateMovie]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { movie in
                    Button {
                        selection = movie.id
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            MoviePoster(urlString: movie.posterURL, width: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(movie.title)
                                if let year = movie.year {
                                    Text(String(year)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if movie.id == selection { Image(systemName: "checkmark") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
