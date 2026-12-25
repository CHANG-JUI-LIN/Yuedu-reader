import Foundation

extension ReaderAISourceIdentity {
    func presentationAdapter(prepared: AIBookContentAdapter?, identity: Self?) -> AIBookContentAdapter {
        guard let prepared, prepared.chunkBookID == bookID, identity == self else {
            return .pending(bookID: bookID)
        }
        return prepared
    }
}
