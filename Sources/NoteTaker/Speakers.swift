import Foundation
import Network

/// Who spoke when on Google Meet, as sent by the browser extension during a recording.
struct Speakers {
    struct Change: Decodable { var t: Double; var name: String; var isSelf: Bool?
        enum CodingKeys: String, CodingKey { case t, name, isSelf = "self" }
    }

    /// (start in seconds from the meeting start, speaker name or nil for silence or you)
    private var changes: [(Double, String?)] = []

    static func load(_ file: URL, since start: Date) -> Speakers {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return Speakers() }
        var speakers = Speakers()
        for line in text.split(separator: "\n") {
            guard let change = try? JSONDecoder().decode(Change.self, from: Data(line.utf8)) else { continue }
            let name = change.name.trimmingCharacters(in: .whitespaces)
            let real = !name.isEmpty && change.isSelf != true && name.range(of: Self.notAName, options: [.regularExpression, .caseInsensitive]) == nil
            speakers.changes.append((change.t / 1000 - start.timeIntervalSince1970, real ? name : nil))
        }
        speakers.changes.sort { $0.0 < $1.0 }
        return speakers
    }

    /// Meet tooltips and buttons that older extension versions sent as names ("Pin X to your main screen").
    private static let notAName = #"\b(you|your|you’re|pin|unpin|zoom|framed|video|screen|presentation)\b|[.?!]$"#

    /// Seconds each person was shown as speaking within [from, to].
    func talked(from: Double, to: Double) -> [String: Double] {
        var talked: [String: Double] = [:]
        for (i, (start, name)) in changes.enumerated() {
            guard let name else { continue }
            let end = i + 1 < changes.count ? changes[i + 1].0 : .infinity
            let overlap = min(end, to) - max(start, from)
            if overlap > 0 { talked[name, default: 0] += overlap }
        }
        return talked
    }

    /// The person Meet showed as speaking for most of [from, to].
    func speaker(from: Double, to: Double, excluding: String? = nil) -> String? {
        talked(from: from, to: to).filter { $0.key != excluding }.max { $0.value < $1.value }?.key
    }

    /// Meet does not always mark your own tile. The name shown as speaking more while your mic has speech
    /// than while the call audio has speech is you.
    func selfName(mic: [Segment], call: [Segment]) -> String? {
        func total(_ segments: [Segment]) -> [String: Double] {
            segments.reduce(into: [:]) { sum, s in talked(from: s.start, to: s.end).forEach { sum[$0.key, default: 0] += $0.value } }
        }
        let onMic = total(mic), onCall = total(call)
        return onMic.filter { $0.value > onCall[$0.key, default: 0] }.max { $0.value < $1.value }?.key
    }
}

/// Listens on 127.0.0.1:47321 only while recording; the Meet extension posts speaker changes here.
final class SpeakerServer {
    static let port: NWEndpoint.Port = 47321
    private var listener: NWListener?
    private var file: FileHandle?

    func start(writingTo url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
        let params = NWParameters.tcp
        params.acceptLocalOnly = true
        params.requiredInterfaceType = .loopback
        listener = try? NWListener(using: params, on: Self.port)
        listener?.newConnectionHandler = { [weak self] in self?.handle($0) }
        listener?.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        try? file?.close()
        file = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let body = Self.body(of: buffer) {
                if let line = String(data: body, encoding: .utf8)?.replacingOccurrences(of: "\n", with: " "),
                   (try? JSONDecoder().decode(Speakers.Change.self, from: body)) != nil {
                    self?.file?.write(Data((line + "\n").utf8))
                }
                let reply = "HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            } else if done || error != nil || buffer.count > 65536 {
                connection.cancel()
            } else {
                self?.receive(connection, buffer: buffer)
            }
        }
    }

    /// The request body once all of it has arrived, using Content-Length.
    private static func body(of request: Data) -> Data? {
        guard let split = request.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: request[..<split.lowerBound], encoding: .utf8) else { return nil }
        let length = head.split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = request[split.upperBound...]
        return body.count >= length ? Data(body.prefix(length)) : nil
    }
}
