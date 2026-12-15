#if os(macOS)
import BoidCore
import SwiftUI

struct ChangeReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: Session
    @State private var review: GitReview?
    @State private var failed = false
    @State private var generation = 0
    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Review Changes").font(.title2.weight(.semibold))
                Text(verbatim: session.title).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                IconButton(title: "Refresh", icon: "arrow.clockwise") { generation += 1 }
                IconButton(title: "Close", icon: "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Uncommitted changes in this folder, including edits by others. New files are listed by name.")
                .font(.callout).foregroundStyle(Theme.muted)
            Group {
                if let review, review.files.isEmpty {
                    ContentUnavailableView("No local changes", systemImage: "checkmark.circle")
                } else if let review {
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: review.files).textSelection(.enabled).fontWeight(.medium)
                            ForEach(Array(review.patch.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                                Text(verbatim: line)
                                    .foregroundStyle(line.hasPrefix("+") ? Theme.green : line.hasPrefix("-") ? Theme.red : Theme.ink)
                                    .textSelection(.enabled)
                            }
                            if review.truncated { Text("Preview truncated").foregroundStyle(Theme.gold) }
                        }
                        .font(.system(size: 12, design: .monospaced)).padding(16)
                    }
                } else if failed {
                    ContentUnavailableView("Git changes unavailable", systemImage: "folder.badge.questionmark")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                TextField("Leave feedback for the agent…", text: $feedback, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).padding(10)
                    .background(Theme.paper, in: RoundedRectangle(cornerRadius: 8))
                Button("Add to Draft") {
                    let original = model.sessionDrafts[session.id] ?? ""
                    model.sessionDrafts[session.id] = original + (original.isEmpty ? "" : "\n") + feedback
                    dismiss()
                }
                .buttonStyle(PrimaryButton())
                .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).frame(width: 740, height: 530).background(Theme.canvas)
        .task(id: generation) {
            failed = false
            review = nil
            let path = session.workdir
            let snapshot = await Task.detached { try? GitReview.load(in: path) }.value
            if !Task.isCancelled {
                review = snapshot
                failed = snapshot == nil
            }
        }
    }
}
#endif
