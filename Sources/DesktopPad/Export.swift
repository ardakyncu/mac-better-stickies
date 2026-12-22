import AppKit

/// Saves every note as a plain Markdown file that any other app can open.
enum Export {
    struct Result { var folder: URL, notes = 0, missingImages = 0 }

    /// Makes a new folder inside `place` and never writes over anything. When something fails, the new folder is removed again.
    static func write(_ notes: [Note], images: URL, into place: URL, now: Date = Date()) throws -> Result {
        let files = FileManager.default, c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now), day = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        var folder = place.appendingPathComponent("Desktop Pad \(day)", isDirectory: true), n = 1
        while files.fileExists(atPath: folder.path) { n += 1; folder = place.appendingPathComponent("Desktop Pad \(day) \(n)", isDirectory: true) }
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            var out = Result(folder: folder), used = Set<String>(), pictures = Set<String>()
            for note in notes where note.hasContent && note.deleted == nil {
                let isArchived = note.archived != nil, part = isArchived ? "Archive" : ""
                if isArchived { try files.createDirectory(at: folder.appendingPathComponent(part), withIntermediateDirectories: true) }
                // Mac disks treat "Trip" and "trip" as the same name.
                let title = fileTitle(note.title); var name = title, i = 1
                while !used.insert("\(part)/\(name)".folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)).inserted { i += 1; name = "\(title) \(i)" }
                var body = note.body
                for image in Markdown.images(in: body) {
                    pictures.insert(image)
                    if isArchived { body = body.replacingOccurrences(of: "](images/\(image))", with: "](../images/\(image))") }
                }
                let file = folder.appendingPathComponent(part).appendingPathComponent(name + ".md")
                try Data((body.hasSuffix("\n") ? body : body + "\n").utf8).write(to: file, options: .withoutOverwriting)
                try files.setAttributes([.creationDate: note.created, .modificationDate: note.edited], ofItemAtPath: file.path)
                out.notes += 1
            }
            for image in pictures {
                let from = images.appendingPathComponent(image), to = folder.appendingPathComponent("images")
                guard files.fileExists(atPath: from.path) else { out.missingImages += 1; continue }
                try files.createDirectory(at: to, withIntermediateDirectories: true)
                try files.copyItem(at: from, to: to.appendingPathComponent(image))
            }
            return out
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    /// The title without anything that is not allowed in a file name.
    static func fileTitle(_ title: String) -> String {
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)).joined(separator: " ")
            .split(separator: " ").joined(separator: " ").drop { $0 == "." || $0 == "~" }
        // A name may take 255 bytes, and some letters need several.
        var short = String(safe.prefix(50))
        while short.utf8.count > 180 { short.removeLast() }
        short = short.trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? "Note" : short
    }
}

extension AppModel {
    /// Asks where to, then exports.
    func chooseExport() {
        guard book.notes.values.contains(where: \.hasContent) else { return tell("There are no notes to export yet", "") }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "Choose where to put the folder with your notes."; panel.prompt = "Export"
        NSApp.activate()
        panel.begin { [weak self] answer in
            NSApp.deactivate()
            if answer == .OK, let place = panel.url { self?.export(into: place) { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
        }
    }
    func export(into place: URL, then: @escaping (URL) -> Void = { _ in }) {
        let notes = book.notes.values.sorted { ($0.created, $0.id) < ($1.created, $1.id) }, images = imageFolder
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Export.write(notes, images: images, into: place) }
            DispatchQueue.main.async { [weak self] in
                switch result {
                case .success(let done):
                    // A message with Undo stays. Finder shows the result anyway.
                    if self?.canUndoToast == false { self?.say(done.notes == 1 ? "1 note exported" : "\(done.notes) notes exported") }
                    then(done.folder)
                    if done.missingImages > 0 { self?.tell("Your notes were exported, but \(done.missingImages == 1 ? "1 image is" : "\(done.missingImages) images are") missing", "They could not be found on this Mac.") }
                case .failure(let error): self?.tell("The notes could not be exported", "\(error.localizedDescription) Nothing was left behind.")
                }
            }
        }
    }
    private func tell(_ title: String, _ text: String) {
        if PadPanel.isQuiet { return say(title) }
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = text
        NSApp.activate(); alert.runModal(); NSApp.deactivate()
    }
}
