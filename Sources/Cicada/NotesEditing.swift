import Foundation

struct NoteEdit: Equatable {
    enum Target: Equatable {
        case summary
        case item(Int)
    }
    let session: String
    let target: Target
}

struct TermEdit: Equatable {
    let session: String
    let name: String
}

struct NotesEditHooks {
    let current: NoteEdit.Target?
    let open: (NoteEdit.Target?) -> Void
    let save: (NoteEdit.Target, String, String??) -> Void
}

extension MeetingNotes {
    func editing(_ target: NoteEdit.Target, text: String, owner: String?? = nil) -> MeetingNotes {
        var n = self
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func apply(_ item: inout NoteItem) {
            item.text = text
            if let owner { item.owner = owner.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        }
        switch target {
        case .summary:
            n.summary = text
        case .item(let i):
            let c = n.conclusions.count
            if i >= 0, i < c {
                if text.isEmpty { n.conclusions.remove(at: i) } else { apply(&n.conclusions[i]) }
            } else if i >= c, i - c < n.todos.count {
                if text.isEmpty { n.todos.remove(at: i - c) } else { apply(&n.todos[i - c]) }
            }
        }
        return n
    }

    func editingTerm(named original: String, name: String, note: String, heard: [String]) -> MeetingNotes {
        var n = self
        guard let i = n.terms.firstIndex(where: { $0.name == original }) else { return n }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName.isEmpty {
            n.terms.remove(at: i)
            return n
        }
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen: Set<String> = [Vocabulary.key(cleanName)]
        var cleanHeard: [String] = []
        for h in heard {
            let t = h.trimmingCharacters(in: .whitespacesAndNewlines)
            let k = Vocabulary.key(t)
            if !t.isEmpty, seen.insert(k).inserted { cleanHeard.append(t) }
        }
        if let j = n.terms.firstIndex(where: { Vocabulary.key($0.name) == Vocabulary.key(cleanName) }), j != i {
            if !cleanNote.isEmpty { n.terms[j].note = cleanNote }
            for h in cleanHeard where !n.terms[j].heard.contains(where: { Vocabulary.key($0) == Vocabulary.key(h) }) {
                n.terms[j].heard.append(h)
            }
            n.terms.remove(at: i)
        } else {
            n.terms[i] = NoteTerm(name: cleanName, note: cleanNote, heard: cleanHeard)
        }
        return n
    }
}

#if !CICADA_IOS
struct TermActions {
    let editing: String?
    let canEdit: Bool
    let open: (String?) -> Void
    let save: (_ original: String, _ name: String, _ note: String, _ heard: [String], _ replaceTranscript: Bool, _ addToVocab: Bool) -> Void
    let delete: (_ name: String) -> Void
    let matchCount: (_ from: String) -> Int
    let vocabStatus: (_ term: NoteTerm) -> Vocabulary.TermStatus
    let addToVocab: (_ term: NoteTerm) -> Void
}

extension AppModel {
    func canEditNotes(_ s: Session) -> Bool {
        s.id != store.liveID && importer.status(of: s) == nil && !(s.notes?.isEmpty ?? true)
    }

    func editHooks(_ s: Session) -> NotesEditHooks? {
        guard canEditNotes(s) else { return nil }
        return NotesEditHooks(
            current: noteEdit?.session == s.id ? noteEdit?.target : nil,
            open: { [weak self] t in self?.noteEdit = t.map { NoteEdit(session: s.id, target: $0) } },
            save: { [weak self] t, text, owner in self?.saveNote(s.id, t, text: text, owner: owner) })
    }

    func termActions(_ s: Session, allowEdit: Bool = true) -> TermActions {
        let editable = allowEdit && canEditNotes(s)
        return TermActions(
            editing: editable && termEdit?.session == s.id ? termEdit?.name : nil,
            canEdit: editable,
            open: { [weak self] name in
                guard editable else { return }
                self?.termEdit = name.map { TermEdit(session: s.id, name: $0) }
            },
            save: { [weak self] original, name, note, heard, replaceTranscript, addToVocab in
                self?.saveTerm(s.id, original: original, name: name, note: note, heard: heard,
                               replaceTranscript: replaceTranscript, addToVocab: addToVocab)
            },
            delete: { [weak self] name in self?.deleteTerm(s.id, named: name) },
            matchCount: { [weak self] from in self?.fixes.matchCount(of: from, in: s.id) ?? 0 },
            vocabStatus: { [weak self] term in self?.vocabulary.status(of: term.name, heard: term.heard) ?? .absent },
            addToVocab: { [weak self] term in self?.fixes.addTermToVocabulary(word: term.name, heard: term.heard, in: s.id) })
    }

    func saveNote(_ id: String, _ target: NoteEdit.Target, text: String, owner: String?? = nil) {
        guard let notes = store.session(id)?.notes else { return }
        var updated = notes.editing(target, text: text, owner: owner)
        updated.edited = true
        saveEditedNotes(updated, session: id)
        noteEdit = nil
        debugLog("notes edit: saved \(target) in \(id)")
    }

    func saveTerm(_ id: String, original: String, name: String, note: String, heard: [String],
                  replaceTranscript: Bool, addToVocab: Bool) {
        guard let notes = store.session(id)?.notes else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var nextHeard = heard
        if !cleanName.isEmpty, Vocabulary.key(cleanName) != Vocabulary.key(original),
           !nextHeard.contains(where: { Vocabulary.key($0) == Vocabulary.key(original) }) {
            nextHeard.insert(original, at: 0)
        }
        var updated = notes.editingTerm(named: original, name: cleanName, note: note, heard: nextHeard)
        updated.edited = true
        saveEditedNotes(updated, session: id)
        termEdit = nil
        if !cleanName.isEmpty {
            let finalHeard = updated.terms.first(where: { Vocabulary.key($0.name) == Vocabulary.key(cleanName) })?.heard ?? nextHeard
            if replaceTranscript, Vocabulary.key(cleanName) != Vocabulary.key(original) {
                fixes.replaceTerm(from: original, to: cleanName, heard: finalHeard, in: id, addToVocab: addToVocab)
            } else if addToVocab {
                fixes.addTermToVocabulary(word: cleanName, heard: finalHeard, in: id)
            }
        }
        debugLog("notes term edit: saved \(original) -> \(cleanName) in \(id)")
    }

    func deleteTerm(_ id: String, named name: String) {
        guard let notes = store.session(id)?.notes else { return }
        var updated = notes.editingTerm(named: name, name: "", note: "", heard: [])
        updated.edited = true
        saveEditedNotes(updated, session: id)
        if termEdit?.session == id && termEdit?.name == name { termEdit = nil }
        debugLog("notes term edit: deleted \(name) in \(id)")
    }
}
#endif
