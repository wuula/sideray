import AppKit
import Combine
import SwiftUI

// NOTE: in this SDK `@State` is a macro whose plugin ships only with Xcode (not the Command Line Tools),
// so views here keep local state in small ObservableObjects via `@StateObject` (a plain property wrapper).

/// A single piece of view-local state.
@MainActor
final class Local<T>: ObservableObject {
    @Published var v: T
    init(_ v: T) { self.v = v }
}

@MainActor
final class RecorderState: ObservableObject {
    @Published var recording = false
    @Published var hint: String?
    var monitor: Any?
}

/// Click, then press the new shortcut. Esc cancels. Needs at least one of ⌃⌥⌘ (or an F-key).
struct HotkeyRecorder: View {
    @Binding var combo: String
    var suspend: (Bool) -> Void
    @StateObject private var st = RecorderState()

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(st.recording ? L10n.s("请按下新的快捷键…", "Press new shortcut…") : KeyCombo.display(combo)) {
                st.recording ? stop() : start()
            }
            .buttonStyle(.bordered)
            .font(.system(.body, design: .rounded).weight(.medium))
            .help(L10n.s("点一下再按下想要的组合键；Esc 取消", "Click then press your desired shortcut; Esc to cancel"))
            if let hint = st.hint { Text(hint).font(.caption).foregroundStyle(.orange) }
        }
        .onDisappear { stop() }
    }

    private func start() {
        st.hint = nil
        st.recording = true
        suspend(true)
        st.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { handle(e) }
            return nil
        }
    }

    private func handle(_ e: NSEvent) {
        let mods = e.modifierFlags.intersection([.control, .option, .command, .shift])
        if e.keyCode == 53 && mods.isEmpty { stop(); return }    // plain Esc cancels
        let isFKey = (122...135).contains(e.keyCode) || [96, 97, 98, 99, 100, 101, 103, 109, 111].contains(e.keyCode)
        guard !mods.intersection([.control, .option, .command]).isEmpty || isFKey else {
            st.hint = L10n.s("至少要带 ⌃、⌥ 或 ⌘", "Include at least one of ⌃, ⌥, or ⌘"); return
        }
        guard let s = KeyCombo.string(keyCode: e.keyCode, modifiers: mods), KeyCombo.parse(s) != nil else {
            st.hint = L10n.s("这个键不支持", "Key not supported"); return
        }
        combo = s
        stop()
    }

    private func stop() {
        if let m = st.monitor { NSEvent.removeMonitor(m) }
        st.monitor = nil
        if st.recording { suspend(false) }
        st.recording = false
    }
}

/// A list of apps (bundle IDs) with icons; add from running apps or by bundle ID.
struct AppListEditor: View {
    @Binding var bundleIDs: [String]
    var emptyText: String? = nil
    @StateObject private var manual = Local("")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if bundleIDs.isEmpty {
                Text(emptyText ?? L10n.s("（空）", "(Empty)")).foregroundStyle(.secondary)
            }
            ForEach(bundleIDs, id: \.self) { id in
                let info = SettingsModel.appInfo(id)
                HStack {
                    if let icon = SettingsModel.icon(id) {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "app.dashed").frame(width: 18, height: 18)
                    }
                    Text(info.name)
                    if info.name != id { Text(id).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button { bundleIDs.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                Menu(L10n.s("从正在运行的 App 添加", "Add from Running Apps")) {
                    let candidates = SettingsModel.runningApps().filter { !bundleIDs.contains($0.bundleID) }
                    if candidates.isEmpty { Text(L10n.s("没有可添加的", "None available")) }
                    ForEach(candidates) { app in
                        Button(app.name) { bundleIDs.append(app.bundleID) }
                    }
                }
                .fixedSize()
                TextField("", text: $manual.v, prompt: Text(L10n.s("或输入 Bundle ID，例如 com.tencent.xinWeChat", "Or enter Bundle ID, e.g. com.apple.Notes"))).labelsHidden()
                    .onSubmit(addManual)
                Button(L10n.s("添加", "Add"), action: addManual).disabled(manual.v.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func addManual() {
        let id = manual.v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !bundleIDs.contains(id) else { return }
        bundleIDs.append(id)
        manual.v = ""
    }
}

/// Editable list of short strings (domains, keywords).
struct StringListEditor: View {
    @Binding var items: [String]
    var placeholder: String
    var emptyText: String? = nil
    @StateObject private var draft = Local("")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty { Text(emptyText ?? L10n.s("（空）", "(Empty)")).foregroundStyle(.secondary) }
            ForEach(items, id: \.self) { item in
                HStack {
                    Text(item).textSelection(.enabled)
                    Spacer()
                    Button { items.removeAll { $0 == item } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("", text: $draft.v, prompt: Text(placeholder)).labelsHidden().onSubmit(add)
                Button(L10n.s("添加", "Add"), action: add).disabled(draft.v.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func add() {
        let t = draft.v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !items.contains(t) else { return }
        items.append(t)
        draft.v = ""
    }
}

/// Seconds as a number field + stepper, with an optional "0 = …" meaning.
struct SecondsField: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 1
    var unit: String? = nil
    var zeroMeans: String?

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("", value: $value, format: .number.precision(.fractionLength(0...1)))
                    .frame(width: 64)
                    .multilineTextAlignment(.trailing)
                Stepper("", value: $value, in: range, step: step).labelsHidden()
                Text(unit ?? L10n.s("秒", "s")).foregroundStyle(.secondary)
                if let zeroMeans, value == 0 { Text(zeroMeans).font(.caption).foregroundStyle(.secondary) }
            }
            .onChange(of: value) { _, v in
                let clamped = min(range.upperBound, max(range.lowerBound, v))
                if clamped != v { value = clamped }
            }
        }
    }
}

/// JSON object editor for pass-through request fields (validated before it's applied).
struct JSONObjectField: View {
    @Binding var value: [String: JSONValue]?
    @StateObject private var text = Local("")
    @StateObject private var error = Local<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("", text: $text.v, prompt: Text(L10n.s("例如 {\"reasoning_effort\":\"none\"}", "e.g. {\"reasoning_effort\":\"none\"}")), axis: .vertical).labelsHidden()
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
                .onSubmit(apply)
            HStack {
                if let e = error.v { Text(e).font(.caption).foregroundStyle(.red) }
                Spacer()
                Button(L10n.s("应用", "Apply"), action: apply).controlSize(.small).disabled(text.v == Self.render(value))
            }
        }
        .onAppear { text.v = Self.render(value) }
        .onChange(of: value) { _, v in if error.v == nil { text.v = Self.render(v) } }
    }

    private func apply() {
        let t = text.v.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { value = nil; error.v = nil; return }
        if let parsed = try? JSONDecoder().decode([String: JSONValue].self, from: Data(t.utf8)) {
            value = parsed
            error.v = nil
        } else {
            error.v = L10n.s("不是合法的 JSON 对象", "Not a valid JSON object")
        }
    }

    static func render(_ v: [String: JSONValue]?) -> String {
        guard let v, !v.isEmpty else { return "" }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
