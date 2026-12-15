import Foundation

public struct AgentFrame: Equatable, Sendable {
    public var type: UInt8
    public var payload: Data

    public init(type: UInt8, payload: Data) {
        self.type = type
        self.payload = payload
    }

    public static let failure = AgentFrame(type: AgentMessageType.failure, payload: Data())
}

public enum AgentMessageType {
    public static let failure: UInt8 = 5
    public static let success: UInt8 = 6
    public static let requestIdentities: UInt8 = 11
    public static let identitiesAnswer: UInt8 = 12
    public static let signRequest: UInt8 = 13
    public static let signResponse: UInt8 = 14
    public static let extension_: UInt8 = 27
}

public enum WireError: Error, Equatable {
    case frameTooLarge(Int)
    case truncated
    case emptyFrame
}

public enum Wire {
    public static let maxFrameLength = 262_144

    public static func encode(_ frame: AgentFrame) -> Data {
        var w = SSHWriter()
        w.writeUInt32(UInt32(frame.payload.count + 1))
        w.writeByte(frame.type)
        var out = w.data
        out.append(frame.payload)
        return out
    }

    /// Returns nil while the buffer holds an incomplete frame; removes consumed bytes on success.
    public static func decode(from buffer: inout Data) throws -> AgentFrame? {
        guard buffer.count >= 4 else { return nil }
        let start = buffer.startIndex
        var length = 0
        for i in 0..<4 { length = (length << 8) | Int(buffer[start + i]) }
        if length > maxFrameLength { throw WireError.frameTooLarge(length) }
        if length == 0 { throw WireError.emptyFrame }
        guard buffer.count >= 4 + length else { return nil }
        let type = buffer[start + 4]
        let payload = Data(buffer[(start + 5)..<(start + 4 + length)])
        buffer = Data(buffer[(start + 4 + length)...])
        return AgentFrame(type: type, payload: payload)
    }
}

public struct SSHReader {
    private let data: Data
    private var offset: Int

    public init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var isAtEnd: Bool { offset >= data.endIndex }

    public mutating func readByte() throws -> UInt8 {
        guard offset < data.endIndex else { throw WireError.truncated }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func readUInt32() throws -> UInt32 {
        guard data.endIndex - offset >= 4 else { throw WireError.truncated }
        var value: UInt32 = 0
        for _ in 0..<4 { value = (value << 8) | UInt32(data[offset]); offset += 1 }
        return value
    }

    public mutating func readUInt64() throws -> UInt64 {
        UInt64(try readUInt32()) << 32 | UInt64(try readUInt32())
    }

    public mutating func readString() throws -> Data {
        let length = Int(try readUInt32())
        guard data.endIndex - offset >= length else { throw WireError.truncated }
        defer { offset += length }
        return Data(data[offset..<(offset + length)])
    }

    public mutating func readBool() throws -> Bool {
        try readByte() != 0
    }
}

public struct SSHWriter {
    public private(set) var data = Data()

    public init() {}

    public mutating func writeByte(_ value: UInt8) {
        data.append(value)
    }

    public mutating func writeUInt32(_ value: UInt32) {
        for shift in stride(from: 24, through: 0, by: -8) {
            data.append(UInt8((value >> UInt32(shift)) & 0xff))
        }
    }

    public mutating func writeString(_ value: Data) {
        writeUInt32(UInt32(value.count))
        data.append(value)
    }

    public mutating func writeBool(_ value: Bool) {
        data.append(value ? 1 : 0)
    }
}
