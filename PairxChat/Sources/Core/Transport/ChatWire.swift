import Foundation
import SwiftProtobuf

/// The chat's binary frames, subprotocol `pairx.chat.v1+proto` (5 and 8).
///
/// For now a frame crosses as the JSON the gateway's JSON protocol has, so everything above the transport stays as it
/// is: a request of `ChatProtocol.encode` goes out as `ClientFrame`, and a `ServerFrame` becomes the JSON frame
/// `ChatProtocol.decode` reads. Areas move to the generated types one by one; the bridge goes with the JSON protocol.
enum ChatWire {
    static let subprotocol = "pairx.chat.v1+proto"

    /// A request of `ChatProtocol.encode` as `ClientFrame` bytes. A field the schema does not know is an error: the
    /// server would never see it.
    static func clientFrame(fromJSON data: Data) throws -> Data {
        guard var body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = body.removeValue(forKey: "op") as? String else { throw ChatError.transport(Strings.Error.badRequest) }
        let id = body.removeValue(forKey: "id") ?? 0
        let wrapped = try JSONSerialization.data(withJSONObject: ["id": id, op: body])
        guard let frame = try? Pairx_Chat_V1_ClientFrame(jsonUTF8Data: wrapped), frame.op != nil else {
            throw ChatError.transport(Strings.Error.protocolMismatch)
        }
        return try frame.serializedData()
    }

    /// `ServerFrame` bytes as the frame the JSON protocol would have brought.
    static func serverFrame(fromBinary data: Data) throws -> ServerFrame {
        let frame = try Pairx_Chat_V1_ServerFrame(serializedBytes: data)
        return try ChatProtocol.decode(String(decoding: try gatewayJSON(frame), as: UTF8.self))
    }

    /// The JSON frame of the gateway's JSON protocol: `{type, …}`, or `{id, ok, data | code, message}`.
    static func gatewayJSON(_ frame: Pairx_Chat_V1_ServerFrame) throws -> Data {
        var options = JSONEncodingOptions()
        options.preserveProtoFieldNames = true
        let json = try frame.jsonUTF8Data(options: options)
        guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let filled = GatewayShape.shared.fill(object, type: "pairx.chat.v1.ServerFrame") as? [String: Any],
              let (kind, value) = filled.first, var body = value as? [String: Any] else {
            throw ChatError.transport(Strings.Error.badChatResponse)
        }
        let envelope: [String: Any]
        if kind == "response" {
            let id = body.removeValue(forKey: "id") ?? 0
            if let error = body.removeValue(forKey: "error") as? [String: Any] {
                envelope = ["id": id, "ok": false, "code": error["code"] ?? 0, "message": error["message"] ?? "", "reason": error["reason"] ?? NSNull()]
            } else if let (_, data) = body.first {
                envelope = ["id": id, "ok": true, "data": data]
            } else {
                throw ChatError.transport(Strings.Error.badChatResponse)
            }
        } else {
            body["type"] = kind
            envelope = body
        }
        return try JSONSerialization.data(withJSONObject: envelope)
    }
}

/// What the gateway's JSON says that proto3 JSON leaves out, read from the schema (`PairxChatSchema`): defaults of
/// fields without presence, `null` for an unset message (`pinned`, `reply_preview`), `[]` and `{}` for empty lists
/// and maps. An unset optional value and an unset member of a oneof stay out, as the gateway writes them.
final class GatewayShape: Sendable {
    static let shared = GatewayShape(descriptorSet: PairxChatSchema.descriptorSet)
    private enum Kind: Sendable {
        case scalar(default: SendableJSON)
        case message(String)
        case structure
    }
    private struct Field: Sendable {
        let name: String
        let kind: Kind
        let repeated: Bool
        let map: Bool
        /// Proto3 `optional` or a member of a real oneof: absent when unset.
        let optional: Bool
    }
    /// A JSON default that is `Sendable`.
    private enum SendableJSON: Sendable {
        case bool, string, number, int64
        var value: Any {
            switch self {
            case .bool: return false
            case .string: return ""
            case .number: return 0
            case .int64: return "0"
            }
        }
    }

    private let messages: [String: [Field]]

    init(descriptorSet: Data) {
        var messages: [String: [Field]] = [:]
        let set = (try? Google_Protobuf_FileDescriptorSet(serializedBytes: descriptorSet)) ?? Google_Protobuf_FileDescriptorSet()
        var mapEntries = Set<String>()
        for file in set.file {
            for message in file.messageType {
                for nested in message.nestedType where nested.options.mapEntry {
                    mapEntries.insert(".\(file.package).\(message.name).\(nested.name)")
                }
            }
        }
        for file in set.file {
            func add(_ message: Google_Protobuf_DescriptorProto, prefix: String) {
                let name = "\(prefix).\(message.name)"
                messages[name] = message.field.map { field in
                    let kind: Kind
                    switch field.type {
                    case .message:
                        kind = field.typeName == ".google.protobuf.Struct" ? .structure : .message(String(field.typeName.dropFirst()))
                    case .bool: kind = .scalar(default: .bool)
                    case .string, .bytes: kind = .scalar(default: .string)
                    case .int64, .uint64, .sint64, .fixed64, .sfixed64: kind = .scalar(default: .int64)
                    default: kind = .scalar(default: .number)
                    }
                    let repeated = field.label == .repeated
                    return Field(name: field.name, kind: kind, repeated: repeated, map: repeated && mapEntries.contains(field.typeName),
                                 optional: field.proto3Optional || field.hasOneofIndex)
                }
                message.nestedType.forEach { add($0, prefix: name) }
            }
            file.messageType.forEach { add($0, prefix: file.package) }
        }
        self.messages = messages
    }

    func fill(_ value: Any, type: String) -> Any {
        guard var object = value as? [String: Any], let fields = messages[type] else { return value }
        for field in fields {
            let present = object[field.name].map { !($0 is NSNull) } ?? false
            if field.map {
                if !present { object[field.name] = [String: Any]() }
            } else if field.repeated {
                if present, case .message(let inner) = field.kind, let items = object[field.name] as? [Any] {
                    object[field.name] = items.map { fill($0, type: inner) }
                } else if !present {
                    // The gateway leaves some empty lists out or writes null (`mentions`, a service's `users`,
                    // `message_ids`); the app reads all of them as `?? []`.
                    object[field.name] = [Any]()
                }
            } else if present {
                if case .message(let inner) = field.kind { object[field.name] = fill(object[field.name]!, type: inner) }
            } else if field.optional {
                object.removeValue(forKey: field.name)
            } else {
                switch field.kind {
                case .scalar(let value): object[field.name] = value.value
                case .message, .structure: object[field.name] = NSNull()
                }
            }
        }
        return object
    }
}
