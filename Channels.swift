import SwiftUI
import CoreWLAN

func bandName(_ c: CWChannel?) -> String {
    [1:"2.4",2:"5",3:"6"][c?.channelBand.rawValue ?? 0] ?? "?"
}

struct ChannelInfo {
    let width: Int
    var utilization: Int?
    var secondaryOffset = 0

    init(width: Int = 0, elements: Data? = nil) {
        self.width = width
        // IEEE 802.11 information elements are length-prefixed. Ignore truncated tails.
        guard let elements else { return }
        let bytes = Array(elements)
        var i = 0
        while i + 2 <= bytes.count {
            let tag = bytes[i], length = Int(bytes[i+1])
            i += 2
            guard i + length <= bytes.count else { break }
            if tag == 11 && length == 5 {
                // BSS Load reports the AP's own busy time on a scale of 0...255.
                utilization = (Int(bytes[i+2]) * 100 + 127) / 255
            }
            if tag == 61 && length >= 2 {
                switch bytes[i+1] & 3 {
                case 1: secondaryOffset = 4
                case 3: secondaryOffset = -4
                default: break
                }
            }
            i += length
        }
    }

    // Compare each possible 20 MHz channel with the advertised radio footprint.
    func overlaps(band: String, primary: Int, candidate: Int) -> Bool {
        guard primary > 0 else { return false }
        if primary == candidate { return true }
        if band == "2.4" {
            func frequency(_ ch: Int) -> Int { ch == 14 ? 2484 : 2407 + ch * 5 }
            let delta = frequency(candidate) - frequency(primary)
            if abs(delta) < 20 { return true }
            return width == 40 && secondaryOffset != 0 && abs(delta - secondaryOffset * 5) < 20
        }
        guard width >= 40 else { return false }
        if width == 40 && secondaryOffset != 0 { return candidate == primary + secondaryOffset }
        let start: Int
        switch (band, primary) {
        case ("6", 1...233) where primary != 2: start = 1
        case ("5", 36...64): start = 36
        case ("5", 100...144): start = 100
        case ("5", 149...177): start = 149
        default: return false
        }
        let span = width / 5
        return candidate >= start && (candidate-start) % 4 == 0 &&
            (candidate-start)/span == (primary-start)/span
    }
}

struct ChannelRow: Identifiable {
    let id: Int
    let nearby: [Radio]
    let primaryCount: Int
    let busy: Int?
    var strongest: Int? { nearby.map(\.signal).max() }
    var tint: Color {
        guard let strongest else { return .secondary }
        return strongest >= -60 ? .red : strongest >= -75 ? .orange : .teal
    }
}
extension Frame {
    func channelRows(_ band: String) -> [ChannelRow] {
        let group = radios.filter { $0.band == band && $0.channel > 0 }
        let channels = (supported[band] ?? []).union(group.map(\.channel))
        return channels.sorted().map { ch in
            let primary = group.filter { $0.channel == ch }
            let nearby = group.filter { $0.info.overlaps(band:band,primary:$0.channel,candidate:ch) }
            return ChannelRow(id:ch, nearby:nearby, primaryCount:primary.count,
                              busy:primary.compactMap { $0.info.utilization }.max())
        }
    }
}

struct ChannelView: View {
    @ObservedObject var monitor: Monitor
    var body: some View {
        let source = monitor.spotIndex < 0 ? monitor.history.last : monitor.snapshots[monitor.spotIndex].frame
        let rows = source?.channelRows(monitor.channelBand) ?? []
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("Band", selection:$monitor.channelBand) {
                    ForEach(["2.4","5","6"],id:\.self) { Text($0 + " GHz") }
                }.pickerStyle(.segmented).frame(width:280)
                Spacer()
                Picker("View",selection:$monitor.spotIndex) {
                    Text("Live scan").tag(-1)
                    ForEach(monitor.snapshots.indices,id:\.self) { i in
                        Text("\(i+1) · " + monitor.snapshots[i].label).tag(i)
                    }
                }.frame(width:300)
                if let source { Text(source.time.formatted(date:.omitted,time:.standard)).foregroundStyle(.secondary) }
            }
            Text("All detected radios count, including your own and those hidden by list filters. Compare the same channel at several spots.")
            Text("Busy time is the highest value reported by a router on that primary channel. A dash means no report. A blank signal bar means no overlap detected.")
                .foregroundStyle(.secondary).font(.callout)
            if source?.supported[monitor.channelBand]?.isEmpty != false {
                Text("macOS provided no channel list for this band. Only observed channels can be shown.").foregroundStyle(.orange)
            }
            HStack {
                Text("Channel").frame(width:76)
                Text("Primary").frame(width:65)
                Text("Overlap¹").frame(width:70)
                Text("Strongest signal · dBm").frame(width:245)
                Text("Busy time").frame(width:95)
                Text("Nearby radios · primary channel and width")
                Spacer()
            }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal,8)
            Divider()
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(rows) { row in
                        ChannelLine(row:row, names:monitor.names, connected:source?.connected)
                        Divider()
                    }
                }
            }.overlay {
                if rows.isEmpty { Text("No channel data for this band").foregroundStyle(.secondary) }
            }
            Text("¹ Estimated overlap includes primary radios and assumes a 20 MHz target. Unknown widths use 20 MHz. Less negative dBm means a stronger signal, not more traffic.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ChannelLine: View {
    let row: ChannelRow
    let names: [String:String]
    let connected: String?
    var body: some View {
        let labels = row.nearby.map { radio in
            let width = radio.info.width
            let name = names[radio.id] ?? radio.name
            return name + " · ch \(radio.channel)" + (width > 0 ? " (\(width) MHz)" : "")
        }
        HStack {
            HStack(spacing:4) {
                if row.nearby.contains(where: { $0.id == connected && $0.channel == row.id }) {
                    Image(systemName:"wifi").foregroundStyle(.teal).help("Connected primary channel")
                }
                Text(String(row.id)).bold()
            }.frame(width:76)
            Text(String(row.primaryCount)).frame(width:65)
            Text(String(row.nearby.count)).frame(width:70)
            HStack {
                GeometryReader { geo in
                    Capsule().fill(.quaternary)
                    if let db = row.strongest {
                        Capsule().fill(row.tint).frame(width:geo.size.width * min(1,max(0.02,CGFloat(db+100)/70)))
                    }
                }.frame(height:9)
                Text(row.strongest.map { String($0) } ?? "—").frame(width:45)
            }.frame(width:245)
            Text(row.busy.map { "\($0)%" } ?? "—").frame(width:95)
            Text(labels.joined(separator:"   •   ")).lineLimit(1).help(labels.joined(separator:"\n"))
            Spacer()
        }.monospacedDigit().padding(8)
    }
}

func checkChannels() {
    let report = ChannelInfo(width:80,elements:Data([0,1,65,11,5,0,0,128,0,0]))
    precondition(report.utilization == 50)
    precondition(ChannelInfo(elements:Data([11,5,0,0,128])).utilization == nil)
    precondition(ChannelInfo(elements:Data([11,5,0,0,0,0,0])).utilization == 0)
    let ht = ChannelInfo(width:40,elements:Data([61,2,6,3]))
    precondition(ht.overlaps(band:"2.4",primary:6,candidate:2))
    precondition(!ht.overlaps(band:"2.4",primary:6,candidate:11))
    precondition(report.overlaps(band:"6",primary:5,candidate:13))
    precondition(!report.overlaps(band:"6",primary:5,candidate:17))
    let fixture = Frame(time:Date(),radios:[
        Radio(ssid:nil,id:"AA",band:"5",channel:36,signal:-63,noise:-95,info:report),
        Radio(ssid:"Test",id:"BB",band:"5",channel:44,signal:-48,noise:-95),
        Radio(ssid:"Test",id:"CC",band:"2.4",channel:1,signal:-51,noise:-92)
    ],connected:nil,supported:["5":[36,40,44,48,52],"2.4":[1,2,6]])
    let rows = fixture.channelRows("5")
    precondition(rows.count == 5 && rows[0].busy == 50 && rows[1].busy == nil)
    precondition(rows[2].primaryCount == 1 && rows[2].nearby.count == 2 && rows[2].strongest == -48)
    precondition(rows[4].nearby.isEmpty)
    precondition(fixture.channelRows("2.4").map { $0.nearby.count } == [1,1,0])
}
