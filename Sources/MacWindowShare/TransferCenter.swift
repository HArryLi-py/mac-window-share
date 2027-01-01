import AppKit
import Combine
import Darwin
import Foundation
import Shared

// One V2 payload per frame. Integers are big-endian. Offers carry only a
// byte count and, for files, a UTF-8 basename. Content follows acceptance.
struct TransferFrame {
    enum Kind: UInt8 {
        case text = 1, file, accept, content, cancel, complete
    }

    let kind: Kind
    let id: UInt64
    let body: Data

    init(_ kind: Kind, id: UInt64, body: Data = Data()) {
        self.kind = kind
        self.id = id
        self.body = body
    }

    var encoded: Data {
        var data = Data([kind.rawValue])
        withUnsafeBytes(of: id.bigEndian) { data.append(contentsOf: $0) }
        data.append(body)
        return data
    }

    init?(_ data: Data) {
        guard (9...MessageEnvelope.maxPayloadSize).contains(data.count),
              let tag = data.first, let kind = Kind(rawValue: tag) else { return nil }
        let length = data.count - 9
        switch kind {
        case .text: guard length == 4 else { return nil }
        case .file: guard (5...259).contains(length) else { return nil }
        case .content: guard length <= TransferOffer.fileLimit else { return nil }
        case .accept, .cancel, .complete: guard length == 0 else { return nil }
        }
        self.kind = kind
        id = data.dropFirst().prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        body = data.dropFirst(9)
    }
}

struct TransferOffer: Identifiable {
    static let textLimit = 64 * 1024
    static let fileLimit = 7 * 1024 * 1024

    // A local identity also invalidates a stale save dialog if a peer reuses a wire ID.
    let id = UUID()
    let wireID: UInt64
    let name: String?
    let size: Int

    init?(wireID: UInt64, name: String?, size: Int) {
        if let name {
            guard (0...Self.fileLimit).contains(size),
                  (1...255).contains(name.utf8.count),
                  !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
                  !name.contains(":"), name.rangeOfCharacter(from: .controlCharacters) == nil,
                  name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        } else {
            guard (1...Self.textLimit).contains(size) else { return nil }
        }
        self.wireID = wireID
        self.name = name
        self.size = size
    }

    var frame: TransferFrame {
        var body = withUnsafeBytes(of: UInt32(size).bigEndian) { Data($0) }
        if let name { body.append(contentsOf: name.utf8) }
        return TransferFrame(name == nil ? .text : .file, id: wireID, body: body)
    }

    init?(_ frame: TransferFrame) {
        let size = frame.body.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        switch frame.kind {
        case .text:
            self.init(wireID: frame.id, name: nil, size: size)
        case .file:
            guard let name = String(data: frame.body.dropFirst(4), encoding: .utf8) else { return nil }
            self.init(wireID: frame.id, name: name, size: size)
        default:
            return nil
        }
    }
}

@MainActor
final class TransferCenter: ObservableObject {
    @Published var send: ((Data) -> Void)?
    @Published private(set) var status = ""
    @Published private var state: State = .idle

    private enum State {
        case idle
        case preparing(UInt64)
        case offering(UInt64, Data)
        case sending(UInt64)
        case pending(TransferOffer)
        case receiving(TransferOffer, URL?)
        case saving(TransferOffer)

        var wireID: UInt64? {
            switch self {
            case .idle: return nil
            case .preparing(let id), .offering(let id, _), .sending(let id): return id
            case .pending(let offer), .receiving(let offer, _), .saving(let offer): return offer.wireID
            }
        }
    }

    init() {}

    var pending: TransferOffer? {
        if case .pending(let offer) = state { return offer }
        return nil
    }

    var canSend: Bool { send != nil && state.wireID == nil }

    var canCancel: Bool {
        if case .saving = state { return false }
        return state.wireID != nil
    }

    func reset() {
        state = .idle
        status = ""
    }

    func sendClipboard() {
        guard canSend else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else {
            status = "剪贴板中没有文本"
            return
        }
        offerText(text)
    }

    func offerText(_ text: String) {
        guard canSend else { return }
        guard let offer = TransferOffer(wireID: .random(in: .min ... .max), name: nil, size: text.utf8.count) else {
            status = "文本为空或超过 64 KiB"
            return
        }
        start(offer, bytes: Data(text.utf8))
    }

    func offerFiles(_ urls: [URL]) -> Bool {
        guard canSend else { return false }
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              (url.host ?? "").isEmpty || url.host == "localhost" else {
            status = "请拖入一个本地文件"
            return false
        }
        let id = UInt64.random(in: .min ... .max)
        state = .preparing(id)
        status = "正在读取文件…"
        Task {
            let bytes = await Self.readFile(url)
            guard case .preparing(let current) = state, current == id else { return }
            guard let bytes, let offer = TransferOffer(wireID: id, name: url.lastPathComponent, size: bytes.count) else {
                finish("请使用可读的普通文件（最多 7 MiB），并检查文件名")
                return
            }
            start(offer, bytes: bytes)
        }
        return true
    }

    private nonisolated static func readFile(_ url: URL) async -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Inspect the opened descriptor and cap the read even if the file grows.
        let fd = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (0...Int64(TransferOffer.fileLimit)).contains(info.st_size) else { return nil }
        do {
            let bytes = try file.read(upToCount: Int(info.st_size) + 1) ?? Data()
            return bytes.count == Int(info.st_size) ? bytes : nil
        } catch {
            return nil
        }
    }

    private func start(_ offer: TransferOffer, bytes: Data) {
        guard let send else { return reset() }
        state = .offering(offer.wireID, bytes)
        status = "等待对方接收…"
        send(offer.frame.encoded)
    }

    func accept(_ offer: TransferOffer, savingTo url: URL? = nil) {
        guard pending?.id == offer.id, let send else { return }
        if offer.name != nil {
            guard url?.isFileURL == true else { return }
        } else if url != nil {
            return
        }
        state = .receiving(offer, url)
        status = "正在接收…"
        send(TransferFrame(.accept, id: offer.wireID).encoded)
    }

    func cancel() {
        guard canCancel else { return }
        if case .preparing = state { return finish("已取消") }
        finish("已取消", reply: .cancel)
    }

    func receive(_ data: Data) {
        guard let send, let frame = TransferFrame(data) else { return }
        switch frame.kind {
        case .text, .file:
            guard let offer = TransferOffer(frame) else { return }
            guard canSend else {
                if frame.id != state.wireID {
                    send(TransferFrame(.cancel, id: frame.id).encoded)
                }
                return
            }
            state = .pending(offer)
            status = "对方请求发送"
        case .accept:
            guard case .offering(let id, let bytes) = state, id == frame.id else { return }
            state = .sending(id)
            status = "等待对方确认…"
            send(TransferFrame(.content, id: id, body: bytes).encoded)
        case .content:
            guard case .receiving(let offer, let url) = state, offer.wireID == frame.id else { return }
            guard frame.body.count == offer.size else {
                return finish("接收长度不符", reply: .cancel)
            }
            if let url {
                save(frame.body, to: url, offer: offer)
            } else {
                guard let text = String(data: frame.body, encoding: .utf8) else {
                    return finish("文本编码无效", reply: .cancel)
                }
                let board = NSPasteboard.general
                board.clearContents()
                let copied = board.setString(text, forType: .string)
                finish(copied ? "已复制到剪贴板" : "复制失败", reply: copied ? .complete : .cancel)
            }
        case .cancel:
            guard canCancel, state.wireID == frame.id else { return }
            finish("对方已取消或正忙")
        case .complete:
            guard case .sending(let id) = state, id == frame.id else { return }
            finish("对方已接收")
        }
    }

    private func save(_ data: Data, to url: URL, offer: TransferOffer) {
        state = .saving(offer)
        status = "正在保存…"
        Task {
            let saved = await Task.detached {
                do {
                    try data.write(to: url, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }.value
            guard case .saving(let current) = state, current.id == offer.id else { return }
            finish(saved ? "文件已保存" : "文件保存失败", reply: saved ? .complete : .cancel)
        }
    }

    private func finish(_ message: String, reply: TransferFrame.Kind? = nil) {
        let id = state.wireID
        state = .idle
        status = message
        if let reply, let id { send?(TransferFrame(reply, id: id).encoded) }
    }
}
