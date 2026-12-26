import Foundation

/// Compact little-endian encoding for batches, used on the watch link and for raw recordings.
/// Layout: "SWB1", JSON header length (UInt32), JSON header, then 64 bytes per sample:
/// Float64 timestamp followed by 14 Float32 (attitude wxyz, rotation, acceleration, gravity, reserved).
public enum MotionCodec {
    private struct Header: Codable {
        var sessionID: UUID
        var source: SensorSource
        var sequence: Int
        var count: Int
        var wallClockOffset: TimeInterval?
        var isSimulated: Bool
    }

    private static let magic = Data("SWB1".utf8)
    private static let sampleStride = 64

    public static func encode(_ batch: MotionBatch) throws -> Data {
        let header = try JSONEncoder().encode(Header(
            sessionID: batch.sessionID, source: batch.source, sequence: batch.sequence,
            count: batch.samples.count, wallClockOffset: batch.wallClockOffset, isSimulated: batch.isSimulated))
        var data = Data(capacity: 8 + header.count + batch.samples.count * sampleStride)
        data.append(magic)
        append(UInt32(header.count), to: &data)
        data.append(header)
        for s in batch.samples {
            append(s.timestamp.bitPattern, to: &data)
            let floats = [s.attitude.w, s.attitude.x, s.attitude.y, s.attitude.z,
                          s.rotationRate.x, s.rotationRate.y, s.rotationRate.z,
                          s.userAcceleration.x, s.userAcceleration.y, s.userAcceleration.z,
                          s.gravity.x, s.gravity.y, s.gravity.z, 0]
            for f in floats { append(Float(f).bitPattern, to: &data) }
        }
        return data
    }

    public static func decode(_ data: Data) throws -> MotionBatch {
        var offset = 0
        return try decodeNext(data, offset: &offset)
    }

    /// Decodes concatenated batches. A truncated tail (interrupted write) is dropped, not fatal.
    /// With `range`, only samples inside it are decoded and batches without any are left out.
    public static func decodeAll(_ data: Data, in range: ClosedRange<TimeInterval>? = nil) -> [MotionBatch] {
        var offset = 0
        var result: [MotionBatch] = []
        while offset < data.count, let batch = try? decodeNext(data, offset: &offset, range: range) {
            if range == nil || !batch.samples.isEmpty { result.append(batch) }
        }
        return result
    }

    private static func decodeNext(_ data: Data, offset: inout Int, range: ClosedRange<TimeInterval>? = nil) throws -> MotionBatch {
        let corrupt = SwingError.corruptData("The motion recording is damaged.")
        let base = data.startIndex
        guard offset + 8 <= data.count,
              data[(base + offset)..<(base + offset + 4)] == magic else { throw corrupt }
        // Compared before converting: a damaged length does not fit in Int on a 32-bit Apple Watch.
        let storedLength = read(UInt32.self, data, offset + 4)
        guard storedLength <= 65_536 else { throw corrupt }
        let headerLength = Int(storedLength)
        let headerStart = offset + 8
        guard headerStart + headerLength <= data.count else { throw corrupt }
        let header = try JSONDecoder().decode(
            Header.self, from: data.subdata(in: (base + headerStart)..<(base + headerStart + headerLength)))
        var p = headerStart + headerLength
        guard header.count >= 0, header.count <= (data.count - p) / sampleStride else { throw corrupt }
        var samples: [MotionSample] = []
        if range == nil { samples.reserveCapacity(header.count) }
        for _ in 0..<header.count {
            let t = Double(bitPattern: read(UInt64.self, data, p))
            if let range, !range.contains(t) { p += sampleStride; continue }
            func f(_ i: Int) -> Double { Double(Float(bitPattern: read(UInt32.self, data, p + 8 + i * 4))) }
            samples.append(MotionSample(
                timestamp: t,
                attitude: Quaternion(w: f(0), x: f(1), y: f(2), z: f(3)),
                rotationRate: Vector3(f(4), f(5), f(6)),
                userAcceleration: Vector3(f(7), f(8), f(9)),
                gravity: Vector3(f(10), f(11), f(12))))
            p += sampleStride
        }
        offset = p
        return MotionBatch(sessionID: header.sessionID, source: header.source, sequence: header.sequence,
                           samples: samples, wallClockOffset: header.wallClockOffset, isSimulated: header.isSimulated)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func read<T: FixedWidthInteger>(_ type: T.Type, _ data: Data, _ offset: Int) -> T {
        T(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) })
    }
}
