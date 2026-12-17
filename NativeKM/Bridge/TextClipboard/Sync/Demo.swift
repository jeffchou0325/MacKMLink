import SwiftUI

@MainActor final class Demo: ObservableObject {
    let pair = SimulatedPair()
    @Published var note = "開啟同步後，按任一側的按鈕模擬複製。"
    func toggle(_ enabled: Bool) {
        pair.setEnabled(enabled)
        note = enabled ? "已啟用。只同步接下來新複製的文字。" : "已暫停。兩側可以分別複製，恢復後不會補送。"
    }
    func copy(_ side: SimulatedPair.Side) {
        let mac = side == .mac
        let source = mac ? "Mac" : "Windows"
        let target = mac ? "Windows" : "Mac"
        let board = mac ? pair.mac : pair.windows
        board.copy(mac ? PlainText.fixture : ReverseFixture.text)
        switch pair.result {
        case .paused: note = "同步暫停中，只有 \(source) 的模擬剪貼簿變更。"
        case .duplicate: note = "內容相同，已略過這次傳送。"
        case .applied: note = "\(source) → \(target)　已同步一次。"
        default: note = "這次沒有同步。"
        }
    }
}

struct Panel: View {
    @StateObject private var model = Demo()
    private var pair: SimulatedPair { model.pair }
    private let sea = Color(red: 0.02, green: 0.53, blue: 0.48)

    private func board(_ side: SimulatedPair.Side) -> some View {
        let mac = side == .mac
        let name = mac ? "Mac" : "Windows"
        let accent = mac ? Color.indigo : sea
        let current = (mac ? pair.mac : pair.windows).value
        return VStack(alignment: .leading, spacing: 16) {
            Label(name, systemImage: mac ? "laptopcomputer" : "desktopcomputer")
                .font(.title3.weight(.semibold)).foregroundStyle(accent)
            Text(current ?? "尚無模擬文字")
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(current == nil ? .secondary : .primary)
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .padding(.horizontal, 12)
                .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            Button { model.copy(side) } label: {
                Label("模擬從 \(name) 複製", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).tint(accent)
        }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.secondary.opacity(0.2)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("NativeKM").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("純文字剪貼簿　·　離線模擬").foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(pair.enabled ? "同步中" : "已暫停",
                       isOn: Binding(get: { pair.enabled }, set: { model.toggle($0) }))
                    .toggleStyle(.switch).tint(sea).font(.headline)
                    .accessibilityLabel("雙向同步")
            }
            HStack(spacing: 12) {
                board(.mac)
                Image(systemName: pair.enabled ? "arrow.left.arrow.right" : "pause.circle")
                    .font(.title2).foregroundStyle(pair.enabled ? sea : Color.secondary)
                board(.windows)
            }
            HStack {
                Text(model.note).font(.callout)
                Spacer()
                Text("傳送 \(pair.sent)　去重 \(pair.duplicates)").monospacedDigit().foregroundStyle(.secondary)
            }
            Divider()
            Label("僅使用內建測試文字，不存取系統剪貼簿或 USB。", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(26).frame(width: 730)
    }
}

@main struct DemoApp: App {
    var body: some Scene {
        Window("NativeKM · 剪貼簿模擬", id: "simulation") { Panel() }
            .windowResizability(.contentSize)
            .commands { CommandGroup(replacing: .pasteboard) {} }
    }
}
