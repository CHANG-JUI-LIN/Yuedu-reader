import Foundation

// Highlights and notes made on a page's text.

extension BookStore {
    func addTextAnnotation(
        bookId: UUID,
        chapterIndex: Int,
        chapterTitle: String,
        position: CoreTextReadingPosition,
        length: Int,
        excerpt: String,
        style: AnnotationStyle = .underline,
        color: AnnotationColor = .yellow,
        note: String? = nil
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        let safeLength = max(1, length)
        let targetRange = NSRange(location: position.charOffset, length: safeLength)
        // Only what counts in the page's text: another text version's highlights, and those still in the
        // legacy engine's offsets, index other words; they neither merge nor move.
        let existingAnnotations = records[idx].bookmarksOnPages.compactMap(\.coreTextTextAnnotation)
        // 改顏色／樣式時範圍不變，舊標註會被下面的 removeExact 拿掉。新標註要接手它的身分
        // （id、筆記、建立時間、摘錄），否則「換個顏色」等於刪掉重畫一條新的。
        let replaced = existingAnnotations.first {
            $0.spineIndex == position.spineIndex && NSEqualRanges($0.range, targetRange)
        }
        let newAnnotation = CoreTextTextAnnotation(
            id: replaced?.id ?? UUID(),
            spineIndex: position.spineIndex,
            range: targetRange,
            style: style,
            color: color,
            note: note ?? replaced?.note
        )
        // 若同一範圍已有標註（改顏色/樣式時範圍不變），先移除舊的，避免新舊兩色並存。
        // 全新選取不會精確命中既有範圍，removeExact 為 no-op。
        let (cleaned, replacedIDs) = AnnotationStore.removeExact(
            spineIndex: position.spineIndex,
            range: targetRange,
            from: existingAnnotations
        )
        let annotation: CoreTextTextAnnotation
        let absorbedIDs: [UUID]
        switch AnnotationStore.merge(newAnnotation, into: cleaned).editResult {
        case .created(let created):
            annotation = created
            absorbedIDs = []
        case .updated(let updated):
            annotation = updated
            absorbedIDs = [updated.id]
        case .merged(let merged, absorbedIDs: let ids):
            annotation = merged
            absorbedIDs = ids
        }

        // 只換掉這次被取代或併入的標註，其他劃線原封不動。以前是把全書劃線整批刪掉再從範圍重建，
        // 別條的 id、建立時間、摘錄全被洗掉（見 BookStoreTextAnnotationTests）。
        let consumedIDs = Set(replacedIDs).union(absorbedIDs)
        let consumed = records[idx].bookmarks.filter { consumedIDs.contains($0.id) }
        records[idx].bookmarks.removeAll { consumedIDs.contains($0.id) }

        // 沒選到文字時呼叫端送的是頁面開頭（`currentPageExcerpt`），所以範圍沒變就沿用原本的摘錄；
        // 原本是空的（例如被舊版清掉）才用這次送來的。範圍變大時舊摘錄只涵蓋其中一段，改用這次的。
        let replacedExcerpt = replaced.flatMap { old in consumed.first { $0.id == old.id }?.excerpt } ?? ""
        let keepsReplacedExcerpt = NSEqualRanges(annotation.range, targetRange) && !replacedExcerpt.isEmpty
        records[idx].bookmarks.append(Bookmark(
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle,
            position: CoreTextReadingPosition(spineIndex: annotation.spineIndex, charOffset: annotation.startOffset),
            length: annotation.range.length,
            kind: annotation.style == .highlight ? .highlight : .underline,
            note: annotation.note ?? "",
            excerpt: keepsReplacedExcerpt ? replacedExcerpt : excerpt,
            id: annotation.id,
            date: consumed.map(\.date).min() ?? Date(),
            annotationStyle: annotation.style,
            annotationColor: annotation.color,
            textVersion: ConvertedTextVersions.shared.version(for: bookId.uuidString),
            txtIndex: TXTIndexIdentities.shared.stamp(for: bookId.uuidString),
            offsetSpace: records[idx].currentOffsetSpace
        ))
        records[idx].bookmarks = records[idx].bookmarks.sortedByStablePosition()
        saveMeta()
    }

    func removeTextAnnotation(
        bookId: UUID,
        position: CoreTextReadingPosition,
        length: Int,
        style: AnnotationStyle = .underline,
        color: AnnotationColor = .yellow
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        let range = NSRange(location: position.charOffset, length: max(1, length))
        let (_, removedIDs) = AnnotationStore.removeExact(
            spineIndex: position.spineIndex,
            range: range,
            // Only what the page draws: a highlight kept apart can share this range (FB-296).
            from: records[idx].bookmarksOnPages.compactMap(\.coreTextTextAnnotation)
        )
        guard !removedIDs.isEmpty else {
            AppLogger.cache("劃線：要刪除的範圍沒有完全相同的標註 spine=\(position.spineIndex) range=\(range)")
            return
        }
        // 只刪命中的那一條。以前會把同章其他劃線重建成空摘錄、新 id、新建立時間。
        let removedIDSet = Set(removedIDs)
        records[idx].bookmarks.removeAll { removedIDSet.contains($0.id) }
        records[idx].bookmarks = records[idx].bookmarks.sortedByStablePosition()
        saveMeta()
    }
}
