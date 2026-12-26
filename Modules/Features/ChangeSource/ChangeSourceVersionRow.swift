import SwiftUI

/// Another version of the work in 換源's list: a copy kept beside the book, or one found in a library
/// or a module.
struct ChangeSourceVersionRow: View {
    /// Where the version is read from.
    let place: String
    let detail: String
    /// It is the one being switched to.
    let isOpening: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(place)
                    .foregroundStyle(DSColor.textPrimary)
                Text(detail)
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            if isOpening {
                HStack(spacing: 6) {
                    ProgressView()
                    Text(localized("正在載入目錄…"))
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            } else {
                Image(systemName: "chevron.right")
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textSecondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension ChangeSourceVersionRow {
    /// A kept version: where it is read from, and how far it was read.
    @MainActor
    init(version: ReadingBook, isOpening: Bool) {
        self.init(place: BookOriginName.of(version), detail: BookshelfAccessibility.readingStatus(for: version),
                  isOpening: isOpening)
    }

    /// A version in a library or a module: its place, and the book as that place names it.
    @MainActor
    init(found: ReaderVersionFinder.Found, isOpening: Bool) {
        let work = found.route.summary
        self.init(place: found.place, detail: ([work.title] + work.authors).joined(separator: " · "), isOpening: isOpening)
    }
}

#Preview {
    List {
        ChangeSourceVersionRow(place: "Calibre", detail: "紅樓夢 · 曹雪芹", isOpening: false)
        ChangeSourceVersionRow(place: "WebDAV", detail: "紅樓夢 · 曹雪芹", isOpening: true)
    }
}
