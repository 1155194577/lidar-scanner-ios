import Foundation

extension PointCloudWriter {
    static func writeE57(_ points: [ScanPoint], bounds: Bounds, to file: FileHandle) throws {
        let headerSize = 48
        let sectionHeaderSize = 32
        let indexPacketSize = 32
        let dataStart = headerSize + sectionHeaderSize
        let pointsPerPacket = 4000
        let fullPackets = points.count / pointsPerPacket
        let remainder = points.count % pointsPerPacket

        // Each data packet has six bytestreams: three 32-bit floats and three 8-bit integers.
        func packetLength(_ count: Int) -> Int { (18 + count * 15 + 3) & ~3 }
        let indexStart = dataStart + fullPackets * packetLength(pointsPerPacket)
            + (remainder == 0 ? 0 : packetLength(remainder))
        let xmlStart = indexStart + indexPacketSize
        let sectionLength = xmlStart - headerSize
        var xml = Data(e57XML(count: points.count, bounds: bounds, sectionOffset: headerSize).utf8)
        xml.append(Data(repeating: 0x20, count: (4 - xml.count % 4) % 4))

        var pages = E57Pages(file: file)
        var header = Data("ASTM-E57".utf8)
        header.appendLE(UInt32(1))
        header.appendLE(UInt32(0))
        header.appendLE(UInt64(E57Pages.physicalSize(for: xmlStart + xml.count)))
        header.appendLE(UInt64(E57Pages.physicalOffset(xmlStart)))
        header.appendLE(UInt64(xml.count))
        header.appendLE(UInt64(E57Pages.physicalPageSize))
        try pages.append(header)

        var section = Data([1]) // CompressedVector section
        section.append(Data(count: 7))
        section.appendLE(UInt64(sectionLength))
        section.appendLE(UInt64(E57Pages.physicalOffset(dataStart)))
        section.appendLE(UInt64(E57Pages.physicalOffset(indexStart)))
        try pages.append(section)

        for start in stride(from: 0, to: points.count, by: pointsPerPacket) {
            try Task.checkCancellation()
            let batch = points[start..<min(start + pointsPerPacket, points.count)]
            var packet = Data([1, 0]) // Data packet, flags
            let length = packetLength(batch.count)
            packet.reserveCapacity(length)
            packet.appendLE(UInt16(length - 1))
            packet.appendLE(UInt16(6))
            for _ in 0..<3 { packet.appendLE(UInt16(batch.count * 4)) }
            for _ in 0..<3 { packet.appendLE(UInt16(batch.count)) }
            for axis in 0..<3 {
                for point in batch { packet.appendLE(point.position[axis].bitPattern) }
            }
            for channel in 0..<3 {
                for point in batch { packet.append(point.color[channel]) }
            }
            packet.append(Data(count: length - packet.count))
            try pages.append(packet)
        }

        var index = Data([0, 0]) // Index packet, flags
        index.appendLE(UInt16(indexPacketSize - 1))
        index.appendLE(UInt16(1))
        index.append(Data(count: 10)) // Level 0 and reserved bytes
        index.appendLE(UInt64(0)) // One chunk, starting at record zero
        index.appendLE(UInt64(E57Pages.physicalOffset(dataStart)))
        try pages.append(index)
        try pages.append(xml)
        try pages.finish()
    }

    private static func e57XML(count: Int, bounds: Bounds, sectionOffset: Int) -> String {
        func guid() -> String { "{\(UUID().uuidString)}" }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <e57Root type="Structure" xmlns="http://www.astm.org/COMMIT/E57/2010-e57-v1.0">
              <formatName type="String">ASTM E57 3D Imaging Data File</formatName>
              <guid type="String">\(guid())</guid>
              <versionMajor type="Integer">1</versionMajor>
              <versionMinor type="Integer">0</versionMinor>
              <data3D type="Vector" allowHeterogeneousChildren="1">
                <vectorChild type="Structure">
                  <guid type="String">\(guid())</guid>
                  <name type="String">LiDAR Scanner</name>
                  <colorLimits type="Structure">
                    <colorRedMinimum type="Integer">0</colorRedMinimum>
                    <colorRedMaximum type="Integer">255</colorRedMaximum>
                    <colorGreenMinimum type="Integer">0</colorGreenMinimum>
                    <colorGreenMaximum type="Integer">255</colorGreenMaximum>
                    <colorBlueMinimum type="Integer">0</colorBlueMinimum>
                    <colorBlueMaximum type="Integer">255</colorBlueMaximum>
                  </colorLimits>
                  <cartesianBounds type="Structure">
                    <xMinimum type="Float">\(Double(bounds.min.x))</xMinimum>
                    <xMaximum type="Float">\(Double(bounds.max.x))</xMaximum>
                    <yMinimum type="Float">\(Double(bounds.min.y))</yMinimum>
                    <yMaximum type="Float">\(Double(bounds.max.y))</yMaximum>
                    <zMinimum type="Float">\(Double(bounds.min.z))</zMinimum>
                    <zMaximum type="Float">\(Double(bounds.max.z))</zMaximum>
                  </cartesianBounds>
                  <points type="CompressedVector" fileOffset="\(sectionOffset)" recordCount="\(count)">
                    <prototype type="Structure">
                      <cartesianX type="Float" precision="single">0</cartesianX>
                      <cartesianY type="Float" precision="single">0</cartesianY>
                      <cartesianZ type="Float" precision="single">0</cartesianZ>
                      <colorRed type="Integer" minimum="0" maximum="255">0</colorRed>
                      <colorGreen type="Integer" minimum="0" maximum="255">0</colorGreen>
                      <colorBlue type="Integer" minimum="0" maximum="255">0</colorBlue>
                    </prototype>
                    <codecs type="Vector" allowHeterogeneousChildren="1"/>
                  </points>
                </vectorChild>
              </data3D>
              <images2D type="Vector" allowHeterogeneousChildren="1"/>
            </e57Root>
            """
    }
}

private struct E57Pages {
    static let physicalPageSize = 1024
    static let logicalPageSize = 1020
    let file: FileHandle
    private var page = Data()
    private var buffer = Data()

    init(file: FileHandle) {
        self.file = file
        page.reserveCapacity(Self.logicalPageSize)
        buffer.reserveCapacity(65_536)
    }

    static func physicalOffset(_ offset: Int) -> Int { offset + offset / logicalPageSize * 4 }

    static func physicalSize(for logicalLength: Int) -> Int {
        (logicalLength + logicalPageSize - 1) / logicalPageSize * physicalPageSize
    }

    mutating func append(_ data: Data) throws {
        var start = data.startIndex
        while start < data.endIndex {
            let end = min(start + Self.logicalPageSize - page.count, data.endIndex)
            page.append(contentsOf: data[start..<end])
            start = end
            if page.count == Self.logicalPageSize { try flushPage() }
        }
    }

    mutating func finish() throws {
        if !page.isEmpty {
            page.append(Data(count: Self.logicalPageSize - page.count))
            try flushPage()
        }
        try Task.checkCancellation()
        try file.write(contentsOf: buffer)
    }

    private mutating func flushPage() throws {
        var crc = UInt32.max
        for byte in page { crc = Self.crcTable[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] ^ (crc >> 8) }
        buffer.append(page)
        buffer.appendLE((~crc).byteSwapped)
        page.removeAll(keepingCapacity: true)
        if buffer.count >= 65_536 {
            try Task.checkCancellation()
            try file.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0x82F63B78) }
        return value
    }
}
