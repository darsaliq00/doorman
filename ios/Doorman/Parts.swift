import SwiftUI

// Parts that many pages share: rows, and one place for a page's questions,
// forms and sheets.

extension AppState {
    /// This person may change things on the router.
    var canChange: Bool { role != "viewer" }
    var isOwner: Bool { role == "owner" }
}

extension Clock {
    /// "3 Jan, 14:10"
    static func stamp(_ t: Int) -> String {
        Date(timeIntervalSince1970: Double(t)).formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
    static func span(_ from: Int, _ to: Int) -> String {
        let a = Date(timeIntervalSince1970: Double(from)), b = Date(timeIntervalSince1970: Double(to))
        return stamp(from) + " to " + (Calendar.current.isDate(a, inSameDayAs: b) ? time(to) : stamp(to))
    }
    static func length(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\((s + 30) / 60) min" }
        if s < 86400 { return "\(s / 3600) h \(s % 3600 / 60) min" }
        return "\(s / 86400) d \(s % 86400 / 3600) h"
    }
}

func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) " + (n == 1 ? one : many ?? one + "s") }

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension J {
    /// The text, or nil when it's missing, null or empty.
    var text: String? { exists && !string.isEmpty ? string : nil }
    var ints: [Int] { array.map(\.int) }
}

// MARK: - Rows

/// Opens another page.
struct LinkRow<D: View>: View {
    let title: String
    var sub: String?
    var icon: String?
    @ViewBuilder let to: () -> D

    init(_ title: String, _ sub: String? = nil, icon: String? = nil, @ViewBuilder to: @escaping () -> D) {
        self.title = title; self.sub = sub; self.icon = icon; self.to = to
    }
    var body: some View {
        NavigationLink { to() } label: {
            if let icon { Label { Text(title).subtitle(sub) } icon: { Image(systemName: icon) } } else { Text(title).subtitle(sub) }
        }
    }
}

/// Does something, or asks first.
struct TapRow: View {
    let title: String
    var sub: String?
    var danger = false
    let run: () -> Void

    init(_ title: String, _ sub: String? = nil, danger: Bool = false, run: @escaping () -> Void) {
        self.title = title; self.sub = sub; self.danger = danger; self.run = run
    }
    var body: some View {
        Button(action: run) {
            Text(title).foregroundStyle(danger ? Color.red : Color.accentColor).subtitle(sub).multilineTextAlignment(.leading)
        }
    }
}

struct SwitchRow: View {
    let title: String
    var sub: String?
    let on: Bool
    let change: (Bool) -> Void

    init(_ title: String, _ sub: String? = nil, on: Bool, change: @escaping (Bool) -> Void) {
        self.title = title; self.sub = sub; self.on = on; self.change = change
    }
    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { change($0) })) { Text(title).subtitle(sub) }
    }
}

/// A short explanation in a list.
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.footnote).foregroundStyle(.secondary) }
}

/// A row with a coloured dot in front: on, off, or a problem.
struct DotRow: View {
    let color: Color
    let title: String
    var sub: String?
    init(_ color: Color, _ title: String, _ sub: String? = nil) { self.color = color; self.title = title; self.sub = sub }
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(title).subtitle(sub)
        }
    }
}

// MARK: - Popups

struct Question {
    let title: String
    let text: String
    let button: String
    var danger = false
    /// Nothing to decide: only an OK button.
    var info = false
    let run: () -> Void
}

struct Sheet: Identifiable {
    let id = UUID()
    let view: AnyView
}

struct Option: Identifiable {
    let id = UUID()
    let title: String
    var sub: String?
    init(_ title: String, _ sub: String? = nil) { self.title = title; self.sub = sub }
}

/// The questions, forms and sheets of one page: one at a time.
@MainActor
final class Popups: ObservableObject {
    @Published var question: Question?
    @Published var sheet: Sheet?

    func ask(_ title: String, _ text: String, _ button: String, danger: Bool = false, _ run: @escaping () -> Void) {
        let q = Question(title: title, text: text, button: button, danger: danger, run: run)
        after { self.question = q }
    }
    func info(_ title: String, _ text: String) {
        let q = Question(title: title, text: text, button: "OK", info: true, run: {})
        after { self.question = q }
    }
    func open<V: View>(@ViewBuilder _ view: @escaping () -> V) {
        let s = Sheet(view: AnyView(NavigationStack { view() }))
        after { self.sheet = s }
    }
    /// A sheet that brings its own bars, such as the system's share sheet.
    func sheetOnly<V: View>(@ViewBuilder _ view: @escaping () -> V) {
        let s = Sheet(view: AnyView(view()))
        after { self.sheet = s }
    }
    func form(_ title: String, _ fields: [Field], note: String? = nil, button: String = "Save", _ save: @escaping ([String]) -> Void) {
        open { FieldsForm(title: title, note: note, button: button, fields: fields, save: save) }
    }
    func choose(_ title: String, _ options: [Option], now: Int? = nil, note: String? = nil, _ pick: @escaping (Int) -> Void) {
        open { OptionsForm(title: title, note: note, options: options, now: now, pick: pick) }
    }
    func checks(_ title: String, _ options: [Option], on: [Bool], note: String? = nil, button: String = "Save", _ save: @escaping ([Bool]) -> Void) {
        open { ChecksForm(title: title, note: note, button: button, options: options, on: on, save: save) }
    }
    func output(_ title: String, _ text: String) { open { OutputView(title: title, text: text) } }

    /// What a question's button does, once the question is gone.
    func go(_ q: Question) {
        question = nil
        Task { try? await Task.sleep(nanoseconds: 350_000_000); q.run() }
    }

    /// The open popup has to be gone before the next one can show.
    private func after(_ show: @escaping @MainActor () -> Void) {
        if sheet == nil && question == nil { show(); return }
        sheet = nil; question = nil
        Task { try? await Task.sleep(nanoseconds: 700_000_000); show() }
    }
}

private struct PopupsHost: ViewModifier {
    @ObservedObject var ui: Popups
    func body(content: Content) -> some View {
        content
            .sheet(item: $ui.sheet) { $0.view }
            .alert(ui.question?.title ?? "", isPresented: Binding(get: { ui.question != nil }, set: { if !$0 { ui.question = nil } }), presenting: ui.question) { q in
                Button(q.button, role: q.danger ? .destructive : nil) { ui.go(q) }
                if !q.info { Button("Cancel", role: .cancel) {} }
            } message: { q in Text(q.text) }
    }
}

extension View {
    func popups(_ ui: Popups) -> some View { modifier(PopupsHost(ui: ui)) }
    /// A page's title, with its popups.
    func page(_ title: String, _ ui: Popups) -> some View {
        navigationTitle(title).navigationBarTitleDisplayMode(.inline).popups(ui)
    }
}

// MARK: - Forms

struct Field {
    enum Kind { case text, number, decimal, address, secret, lines }
    let title: String
    var value: String
    var kind: Kind
    var hint: String
    /// The form can't be saved while it's empty.
    var needed: Bool
    init(_ title: String, _ value: String = "", _ kind: Kind = .text, hint: String = "", needed: Bool = false) {
        self.title = title; self.value = value; self.kind = kind; self.hint = hint; self.needed = needed
    }
}

/// One text field with its name above it.
struct FieldRow: View {
    let field: Field
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(field.title).font(.footnote).foregroundStyle(.secondary)
            input
        }
    }

    @ViewBuilder private var input: some View {
        switch field.kind {
        case .secret: SecureField(field.hint, text: $text).textContentType(.oneTimeCode)
        case .lines:
            TextEditor(text: $text).frame(minHeight: 180).font(.footnote.monospaced())
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .number: TextField(field.hint, text: $text).keyboardType(.numberPad)
        case .decimal: TextField(field.hint, text: $text).keyboardType(.decimalPad)
        case .address: TextField(field.hint, text: $text).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .text: TextField(field.hint, text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }
}

struct FieldsForm: View {
    let title: String
    let note: String?
    let button: String
    let fields: [Field]
    let save: ([String]) -> Void
    @State private var values: [String]

    init(title: String, note: String?, button: String, fields: [Field], save: @escaping ([String]) -> Void) {
        self.title = title; self.note = note; self.button = button; self.fields = fields; self.save = save
        _values = State(initialValue: fields.map(\.value))
    }

    private var ok: Bool { zip(fields, values).allSatisfy { !$0.needed || !$1.trimmed.isEmpty } }

    var body: some View {
        Form {
            Section(footer: Text(note ?? "")) {
                ForEach(fields.indices, id: \.self) { i in FieldRow(field: fields[i], text: $values[i]) }
            }
        }
        .formBar(title, ok: ok, button: button) {
            // Passwords and pasted text go as typed.
            save(zip(fields, values).map { f, v in f.kind == .secret || f.kind == .lines ? v : v.trimmed })
            return true
        }
    }
}

struct OptionsForm: View {
    let title: String
    let note: String?
    let options: [Option]
    let now: Int?
    let pick: (Int) -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        List {
            Section(footer: Text(note ?? "")) {
                ForEach(options.indices, id: \.self) { i in
                    Button { pick(i); dismiss() } label: {
                        HStack {
                            Text(options[i].title).foregroundStyle(Color.primary).subtitle(options[i].sub).multilineTextAlignment(.leading)
                            Spacer()
                            if i == now { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}

struct ChecksForm: View {
    let title: String
    let note: String?
    let button: String
    let options: [Option]
    let save: ([Bool]) -> Void
    @State private var on: [Bool]

    init(title: String, note: String?, button: String, options: [Option], on: [Bool], save: @escaping ([Bool]) -> Void) {
        self.title = title; self.note = note; self.button = button; self.options = options; self.save = save
        _on = State(initialValue: on)
    }

    var body: some View {
        Form {
            Section(footer: Text(note ?? "")) {
                ForEach(options.indices, id: \.self) { i in
                    Toggle(isOn: $on[i]) { Text(options[i].title).subtitle(options[i].sub) }
                }
            }
        }
        .formBar(title, button: button) { save(on); return true }
    }
}

/// Text from the router, to read, copy or share.
struct OutputView: View {
    let title: String
    let text: String
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ScrollView {
            Text(text).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { ShareLink(item: text) }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

/// Something the router needs a while for, with a spinner in its row.
struct SlowRow: View {
    @EnvironmentObject var app: AppState
    let title: String
    var sub: String?
    let run: () async throws -> Void
    @State private var busy = false

    init(_ title: String, _ sub: String? = nil, run: @escaping () async throws -> Void) {
        self.title = title; self.sub = sub; self.run = run
    }
    var body: some View {
        Button {
            busy = true
            Task {
                do { try await run() } catch { app.show("Failed: " + error.localizedDescription) }
                busy = false
            }
        } label: {
            HStack { Text(title).subtitle(sub).multilineTextAlignment(.leading); Spacer(); if busy { ProgressView() } }
        }.disabled(busy)
    }
}

/// Puts text in a file, for the share sheet.
func shareFile(_ name: String, _ data: Data) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let safe = name.replacingOccurrences(of: "/", with: "-")
    let u = dir.appendingPathComponent(safe.isEmpty ? "doorman.txt" : safe)
    try data.write(to: u, options: .completeFileProtection)
    return u
}

/// The system's share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
