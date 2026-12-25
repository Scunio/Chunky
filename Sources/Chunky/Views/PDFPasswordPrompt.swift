import SwiftUI

/// Shown by the reader in place of a protected PDF.
struct PDFPasswordPrompt: View {
    let url: URL
    let textColor: Color
    /// A password was saved: try opening again.
    let unlock: () -> Void

    @State private var password = ""
    @State private var problem: LocalizedStringKey?
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.largeTitle)
                .foregroundColor(textColor)
            Text("Questo PDF è protetto da password.")
                .foregroundColor(textColor)
                .multilineTextAlignment(.center)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($isFieldFocused)
                .onSubmit(submit)
                #if !os(tvOS)
                .textFieldStyle(.roundedBorder)
                #endif
                .frame(maxWidth: 420)
                .accessibilityIdentifier("pdf.password")
            if let problem {
                Text(problem)
                    .foregroundColor(.red)
            }
            Button("Apri", action: submit)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("pdf.unlock")
        }
        // Clear of the arrows the reader keeps at the sides.
        .padding(.horizontal, 56)
        #if os(tvOS)
        // The reader's default focus is its pager, which isn't there yet: without this nothing
        // is selected and the remote can't reach the field.
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { isFieldFocused = true } }
        #endif
    }

    /// Saved only once it's known to open the file.
    private func submit() {
        guard !password.isEmpty else { return }
        guard PDFPasswords.opens(url, with: password) else {
            problem = "Password errata."
            password = ""
            return
        }
        guard PDFPasswords.save(password, for: url) else {
            problem = "Impossibile salvare la password."
            return
        }
        unlock()
    }
}

extension ComicEntity {
    /// A protected PDF has no cover until its password is known.
    func fillMissingCover() {
        guard coverImageDataInline == nil, let context = managedObjectContext else { return }
        let (url, format, id) = (fileURL, format, objectID)
        DispatchQueue.global(qos: .utility).async {
            guard let analysis = LibraryViewModel.analyzeComic(at: url, format: format), let cover = analysis.coverData
            else { return }
            context.perform {
                guard let comic = try? context.existingObject(with: id) as? ComicEntity else { return }
                CoverThumbnailCache.invalidate(for: comic)
                comic.coverImageDataInline = cover
                comic.pageCount = Int32(analysis.pageCount)
                try? context.save()
            }
        }
    }
}
