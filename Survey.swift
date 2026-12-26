import Combine
import SwiftUI
import CoreWLAN
import CoreLocation
import UniformTypeIdentifiers

struct Radio: Identifiable {
    let ssid: String?
    let id, band: String
    var bandColor: Color {
        switch band {
        case "2.4": return .blue
        case "5": return .orange
        case "6": return .purple
        default: return .secondary
        }
    }
    var isHidden: Bool { ssid?.isEmpty != false }
    func matchesVisibility(hideHidden: Bool, namedOnly: Bool, names: [String:String]) -> Bool {
        (!hideHidden || !isHidden) && (!namedOnly || names[id]?.isEmpty == false)
    }
    var name: String { isHidden ? "Hidden" : (ssid ?? "") }
    let channel, signal, noise: Int
    var info = ChannelInfo()
    var snr: String { noise < 0 && signal > noise ? "\(signal-noise)" : "—" }
    var color: Color { signal >= -60 ? .green : signal >= -70 ? .orange : .red }
}
struct SignalStats {
    private(set) var ranges = [String:ClosedRange<Int>]()

    mutating func record(_ radios: [Radio]) {
        for radio in radios {
            let old = ranges[radio.id]
            let low = min(old?.lowerBound ?? radio.signal, radio.signal)
            let high = max(old?.upperBound ?? radio.signal, radio.signal)
            ranges[radio.id] = low...high
        }
    }

    mutating func reset() { ranges.removeAll() }
}
struct Frame {
    let time: Date
    let radios: [Radio]
    let connected: String?
    var supported: [String:Set<Int>] = [:]
}
struct Snapshot {
    let label: String
    let frame: Frame
}
func csv(_ records: [Snapshot], names: [String:String]) -> String {
    func quote(_ s: String) -> String {
        let safe = "=+-@".contains(s.trimmingCharacters(in: .whitespacesAndNewlines).first ?? " ") ? "'" + s : s
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    let iso = ISO8601DateFormatter()
    var result = "Spot,UTC,SSID,BSSID,Device name,Band GHz,Channel,RSSI dBm,Noise dBm,Connected,Width MHz,AP busy percent\r\n"
    for record in records {
        for r in record.frame.radios {
            let fields = [quote(record.label),iso.string(from: record.frame.time),quote(r.name),quote(r.id),quote(names[r.id] ?? ""),r.band,String(r.channel),String(r.signal),r.noise < 0 ? String(r.noise) : "",record.frame.connected == r.id ? "yes" : ""]
            let details = [r.info.width > 0 ? String(r.info.width) : "", r.info.utilization.map { String($0) } ?? ""]
            result += (fields + details).joined(separator:",") + "\r\n"
        }
    }
    return result
}
enum ScanError: LocalizedError {
    case unavailable, redacted, empty
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Turn on Wi-Fi and check that a wireless interface is available."
        case .redacted: return "macOS hid the radio addresses. Allow Location Services for WiFi Survey, then reopen the app."
        case .empty: return "No radios detected. Move closer to an access point and scan again."
        }
    }
}
func scan() throws -> Frame {
    guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else { throw ScanError.unavailable }
    let networks = try wifi.scanForNetworks(withSSID: nil)
    var found = [String:Radio]()
    for n in networks {
        guard let id = n.bssid?.uppercased(), !id.isEmpty, id != "00:00:00:00:00:00", id != "02:00:00:00:00:00" else { continue }
        let c = n.wlanChannel
        let band = bandName(c)
        let width = [1:20,2:40,3:80,4:160][c?.channelWidth.rawValue ?? 0] ?? 0
        found[id] = Radio(ssid:n.ssid, id:id, band:band, channel:c?.channelNumber ?? 0, signal:n.rssiValue, noise:n.noiseMeasurement, info:ChannelInfo(width:width, elements:n.informationElementData))
    }
    if found.isEmpty { throw networks.isEmpty ? ScanError.empty : ScanError.redacted }
    var supported = [String:Set<Int>]()
    for channel in wifi.supportedWLANChannels() ?? [] {
        supported[bandName(channel),default:[]].insert(channel.channelNumber)
    }
    return Frame(time:Date(), radios:found.values.sorted { $0.signal > $1.signal }, connected:wifi.bssid()?.uppercased(), supported:supported)
}

final class Monitor: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let location = CLLocationManager()
    @Published var status = CLAuthorizationStatus.notDetermined
    @Published var history = [Frame]()
    @Published var stats = SignalStats()
    @Published var busy = false
    @Published var live = true
    @Published var showChannels = false
    @Published var channelBand = "2.4"
    @Published var spotIndex = -1
    @Published var error = ""
    @Published var snapshots = [Snapshot]()
    @Published var names = UserDefaults.standard.dictionary(forKey:"RadioNames") as? [String:String] ?? [:]
    private(set) var colorSlots = [String:Int]()
    private func updateColors() {
        let saved = UserDefaults.standard.dictionary(forKey:"DeviceColorSlots") as? [String:Int] ?? [:]
        colorSlots = deviceColorSlots(names, keeping:saved)
        if saved != colorSlots { UserDefaults.standard.set(colorSlots, forKey:"DeviceColorSlots") }
    }
    @Published var editing: Radio?
    @Published var draft = ""
    func saveName(_ id: String) {
        let name = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        names[id] = name.isEmpty ? nil : name
        UserDefaults.standard.set(names,forKey:"RadioNames")
        updateColors()
        editing = nil
    }
    @Published var pins = [String]()
    @Published var query = ""
    @Published var band = "All"
    @Published var namedOnly = UserDefaults.standard.bool(forKey:"NamedDevicesOnly") {
        didSet { UserDefaults.standard.set(namedOnly,forKey:"NamedDevicesOnly") }
    }
    @Published var hideHidden = UserDefaults.standard.bool(forKey:"HideHiddenNetworks") {
        didSet { UserDefaults.standard.set(hideHidden,forKey:"HideHiddenNetworks") }
    }
    @Published var label = ""
    @Published var lastSpot = ""
    var allowed: Bool { status == .authorizedAlways }
    override init() {
        super.init()
        updateColors()
        location.delegate = self
        status = location.authorizationStatus
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        if allowed && live { refresh() }
    }
    func authorize() {
        if status == .notDetermined { location.requestWhenInUseAuthorization() }
        else { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!) }
    }
    func refresh() {
        guard allowed, !busy else { return }
        busy = true
        DispatchQueue.global(qos:.utility).async {
            let result = Result { try scan() }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let frame):
                    self.error = ""
                    self.stats.record(frame.radios)
                    self.history.append(frame)
                    self.history.removeAll { frame.time.timeIntervalSince($0.time) > 300 }
                case .failure(let e): self.error = e.localizedDescription
                }
            }
        }
    }
    func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "WiFi Survey.csv"
        if panel.runModal() == .OK, let url = panel.url {
            do { try csv(snapshots, names:names).write(to:url, atomically:true, encoding:.utf8) }
            catch { NSAlert(error:error).runModal() }
        }
    }
}

let palette: [Color] = [.cyan,.orange,.purple,.green,.pink,.indigo]
struct Trace: View {
    let history: [Frame]
    let ids: [String]
    var body: some View {
        Canvas { context,size in
            guard let end = history.last?.time else { return }
            let width = size.width - 54, height = size.height - 18
            func y(_ db: Int) -> CGFloat { 9 + height * min(1,max(0,CGFloat(-db-30)/60)) }
            for db in stride(from:-30,through:-90,by:-15) {
                let p = CGPoint(x:40,y:y(db))
                context.draw(Text("\(db)").font(.caption.monospacedDigit()).foregroundColor(.secondary),at:CGPoint(x:30,y:p.y),anchor:.trailing)
                var line = Path()
                line.move(to:p)
                line.addLine(to:CGPoint(x:40+width,y:p.y))
                context.stroke(line,with:.color(db == -60 ? .green.opacity(0.55) : .secondary.opacity(0.2)),style:StrokeStyle(dash:[4,4]))
            }
            for (index,id) in ids.enumerated() {
                let ink = GraphicsContext.Shading.color(palette[index])
                var previous: Date?
                var line = Path()
                for frame in history {
                    guard let radio = frame.radios.first(where:{$0.id == id}) else { previous = nil; continue }
                    let p = CGPoint(x:40 + width * (1-frame.time.distance(to:end)/300),y:y(radio.signal))
                    if let prev = previous, prev.distance(to:frame.time) < 25 { line.addLine(to:p) }
                    else { line.move(to:p) }
                    context.fill(Path(ellipseIn:CGRect(x:p.x-2,y:p.y-2,width:4,height:4)),with:ink)
                    previous = frame.time
                }
                context.stroke(line,with:ink,lineWidth:2)
            }
        }.frame(height:145)
    }
}

// Group by saved name independently of the currently visible scan and pin order.
func deviceColorSlots(_ names: [String:String], keeping previous: [String:Int]) -> [String:Int] {
    let keys = Set(names.values.map { $0.lowercased() })
    var slots = previous.filter { keys.contains($0.key) }
    var used = Set(slots.values)
    var next = 0
    for key in keys.sorted() where slots[key] == nil {
        while used.contains(next) { next += 1 }
        slots[key] = next
        used.insert(next)
    }
    return slots
}

struct Dashboard: View {
    @Environment(\.colorScheme) private var colorScheme
    private func deviceColor(_ id: String) -> Color {
        guard let name = monitor.names[id], let slot = monitor.colorSlots[name.lowercased()] else { return .secondary }
        let hue = (0.61 + Double(slot) * 0.381966).truncatingRemainder(dividingBy: 1)
        return Color(hue:hue, saturation:colorScheme == .dark ? 0.51 : 0.85,
                     brightness:colorScheme == .dark ? 1 : 0.53)
    }

    @StateObject private var monitor = Monitor()
    private let tick = Timer.publish(every:10,on:.main,in:.common).autoconnect()
    var frame: Frame? { monitor.history.last }
    var rows: [Radio] {
        (frame?.radios ?? []).filter {
            $0.matchesVisibility(hideHidden:monitor.hideHidden, namedOnly:monitor.namedOnly, names:monitor.names) &&
            (monitor.band == "All" || $0.band == monitor.band) &&
            (monitor.query.isEmpty || $0.name.localizedCaseInsensitiveContains(monitor.query) || $0.id.localizedCaseInsensitiveContains(monitor.query)
             || monitor.names[$0.id]?.localizedCaseInsensitiveContains(monitor.query) == true)
        }
    }
    var ids: [String] {
        if !monitor.pins.isEmpty { return monitor.pins }
        if let connected = frame?.connected, rows.contains(where:{$0.id == connected}) { return [connected] }
        return Array(rows.prefix(1).map(\.id))
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Image(systemName:"wifi").font(.title).foregroundStyle(.teal)
                Text("WiFi Survey").font(.title2.bold())
                Spacer()
                Picker("View",selection:$monitor.showChannels) {
                    Text("Networks").tag(false)
                    Text("Channels").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:210)
                if monitor.busy { ProgressView().controlSize(.small) }
                if let frame { Text("Live scan  " + frame.time.formatted(date:.omitted,time:.standard)).foregroundStyle(.secondary) }
                Toggle("Every 10s",isOn:$monitor.live).toggleStyle(.switch).controlSize(.small)
                Button("Scan now") { monitor.refresh() }.disabled(monitor.busy || !monitor.allowed)
            }
            if !monitor.allowed {
                ContentUnavailableView {
                    Label("Allow Wi-Fi scanning",systemImage:"location")
                } description: {
                    Text("macOS requires Location Services to identify individual Wi-Fi radios. Measurements stay on this Mac.")
                } actions: {
                    Button(monitor.status == .notDetermined ? "Request access" : "Open Location Services") { monitor.authorize() }.buttonStyle(.borderedProminent)
                }
            } else {
                if !monitor.error.isEmpty { Label(monitor.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
                if monitor.showChannels {
                    ChannelView(monitor:monitor)
                } else {
                    graph
                    table
                }
                if !monitor.showChannels || monitor.spotIndex == -1 { footer }
            }
        }.padding(20).frame(minWidth:1090,minHeight:640)
        .sheet(item:$monitor.editing) { radio in
            VStack(alignment:.leading,spacing:14) {
                Text("Device name").font(.title2.bold())
                Text([radio.name, radio.band + " GHz", radio.id].joined(separator:"   ·   ")).textSelection(.enabled)
                TextField("e.g. Upstairs AirPort",text:$monitor.draft).textFieldStyle(.roundedBorder)
                Text("Saved on this Mac for this BSSID. Clear the name to remove it.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { monitor.editing = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") { monitor.saveName(radio.id) }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width:460)
        }
        .onReceive(tick) { _ in if monitor.live { monitor.refresh() } }
        .onAppear { if monitor.history.isEmpty { monitor.refresh() } }
    }
    var graph: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Signal history").font(.headline)
                Text("RSSI in dBm  ·  5 minutes").foregroundStyle(.secondary)
                Spacer()
                Text(monitor.pins.isEmpty ? "Auto selection" : "Pinned radios").foregroundStyle(.secondary)
                if !monitor.pins.isEmpty { Button("Clear pins"){ monitor.pins = [] } }
            }
            Trace(history:monitor.history,ids:ids)
            HStack {
                Text("−5 min")
                Spacer()
                ForEach(Array(ids.enumerated()),id:\.element) { index,id in
                    Button { toggle(id) } label: {
                        Label(monitor.names[id] ?? String(id.suffix(8)),systemImage:"circle.fill").lineLimit(1).foregroundStyle(palette[index])
                    }.buttonStyle(.plain).help(id)
                }
                Spacer()
                Text("Latest")
            }.font(.caption.monospaced())
        }.padding(14).background(.quaternary.opacity(0.45),in:RoundedRectangle(cornerRadius:12))
    }
    func toggle(_ id: String) {
        if monitor.pins.contains(id) { monitor.pins.removeAll{$0 == id} }
        else if monitor.pins.count < palette.count { monitor.pins.append(id) }
    }
    var table: some View {
        VStack(spacing:8) {
            HStack {
                TextField("Filter by device, network or BSSID",text:$monitor.query).textFieldStyle(.roundedBorder)
                Toggle("Hide hidden networks",isOn:$monitor.hideHidden).toggleStyle(.checkbox)
                Toggle("Named devices only",isOn:$monitor.namedOnly).toggleStyle(.checkbox)
                Picker("Band",selection:$monitor.band) {
                    ForEach(["All","2.4","5","6"],id:\.self) { Text($0 == "All" ? $0 : $0+" GHz") }
                }.labelsHidden().pickerStyle(.segmented).frame(width:250)
                Text("\(rows.count) radios").foregroundStyle(.secondary)
                Button("Reset Min/Max") { monitor.stats.reset() }
                    .disabled(monitor.stats.ranges.isEmpty)
                    .help("Clear RSSI limits for all radios. New readings start with the next scan.")
            }
            HStack {
                Text("Pin").frame(width:30)
                Text("Network").frame(maxWidth:.infinity,alignment:.leading)
                Text("Device name").frame(width:160,alignment:.leading)
                Text("BSSID").frame(width:156,alignment:.leading)
                Text("GHz").frame(width:46)
                Text("Ch").frame(width:42)
                Text("RSSI (dBm)").frame(width:130)
                Text("Min RSSI").frame(width:62).help("Weakest signal since launch or reset, in dBm")
                Text("Max RSSI").frame(width:62).help("Strongest signal since launch or reset, in dBm")
                Text("SNR (dB)").frame(width:65)
            }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal,8)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(rows) { r in
                        let range = monitor.stats.ranges[r.id]
                        HStack {
                            Button { toggle(r.id) } label: {
                                Image(systemName:monitor.pins.contains(r.id) ? "pin.fill" : "pin")
                                    .foregroundStyle(ids.firstIndex(of:r.id).map { palette[$0] } ?? Color.secondary)
                            }.buttonStyle(.plain).frame(width:30).help("Pin up to six radios")
                                .disabled(monitor.pins.count >= 6 && !monitor.pins.contains(r.id))
                            HStack {
                                if r.id == frame?.connected { Image(systemName:"wifi").foregroundStyle(.teal).help("Connected") }
                                Text(r.name).lineLimit(1)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Button {
                                monitor.draft = monitor.names[r.id] ?? ""
                                monitor.editing = r
                            } label: {
                                Label(monitor.names[r.id] ?? "Add name",systemImage:"pencil")
                                    .lineLimit(1).frame(width:160,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(deviceColor(r.id))
                                .help(monitor.names[r.id] ?? "Assign a name to this radio")
                            Text(r.id).font(.system(.body,design:.monospaced)).frame(width:156,alignment:.leading)
                            Text(r.band)
                                .font(.caption.bold())
                                .frame(width:38, height:19)
                                .background(r.bandColor.opacity(0.18), in: Capsule())
                                .overlay(Capsule().strokeBorder(r.bandColor, lineWidth:1))
                                .frame(width:46)
                            Text("\(r.channel)").frame(width:42)
                            HStack {
                                ProgressView(value:min(1,max(0,Double(r.signal+100)/70))).tint(r.color)
                                Text("\(r.signal)").frame(width:36)
                            }.frame(width:130)
                            Text(range.map { String($0.lowerBound) } ?? "—").frame(width:62)
                            Text(range.map { String($0.upperBound) } ?? "—").frame(width:62)
                            Text(r.snr).frame(width:65)
                        }.monospacedDigit().padding(8)
                        Divider()
                    }
                }
            }.frame(minHeight:120)
        }
    }
    var footer: some View {
        VStack(alignment:.leading,spacing:6) {
            Divider()
            HStack {
                TextField("Spot name, e.g. 3F staircase",text:$monitor.label).textFieldStyle(.roundedBorder)
                Button("Record spot") {
                    guard let frame else { return }
                    monitor.snapshots.append(Snapshot(label:monitor.label,frame:frame))
                    monitor.lastSpot = monitor.label
                    monitor.label = ""
                }.disabled(monitor.label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || frame == nil || !monitor.error.isEmpty || monitor.busy)
                Button("Export CSV (\(monitor.snapshots.count) spots)") { monitor.save() }.disabled(monitor.snapshots.isEmpty)
            }
            Text((monitor.lastSpot.isEmpty ? "" : "Recorded \(monitor.lastSpot). ") + "Records all radios from the latest scan. Export before quitting.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
@main struct SurveyApp: App {
    init() {
        if CommandLine.arguments.contains("--self-test") {
            checkChannels()
            let slots = deviceColorSlots(["AA":"Office","BB":"office","CC":"Loft"], keeping:[:])
            precondition(slots.count == 2 && slots["office"] != slots["loft"])
            let changed = deviceColorSlots(["BB":"Office","DD":"Attic"], keeping:slots)
            precondition(changed["office"] == slots["office"] && changed["loft"] == nil)
            precondition(changed["attic"] != changed["office"])
            let examples: [String?] = [nil, "", "Hidden", "Home"]
            let visible = examples.map { Radio(ssid:$0,id:"CC",band:"5",channel:36,signal:-58,noise:-93) }.filter { !$0.isHidden }
            precondition(visible.map(\.name) == ["Hidden","Home"])
            let radios = ["AA","BB"].map { Radio(ssid:"Home",id:$0,band:"5",channel:36,signal:-58,noise:-93) }
            var stats = SignalStats()
            stats.record(radios)
            for value in [-77,-42,-62] {
                stats.record([Radio(ssid:"Home",id:"AA",band:"5",channel:36,signal:value,noise:-93)])
            }
            precondition(stats.ranges["AA"] == (-77 ... -42))
            precondition(stats.ranges["BB"] == (-58 ... -58))
            stats.reset()
            precondition(stats.ranges.isEmpty)
            stats.record(radios)
            precondition(stats.ranges["AA"] == (-58 ... -58))
            let sample = radios + [Radio(ssid:nil,id:"CC",band:"5",channel:36,signal:-58,noise:-93)]
            func filtered(_ hideHidden: Bool, _ namedOnly: Bool) -> [String] {
                sample.filter { $0.matchesVisibility(hideHidden:hideHidden, namedOnly:namedOnly, names:["AA":"Office","CC":"Hall"]) }.map(\.id)
            }
            precondition(filtered(false,false) == ["AA","BB","CC"])
            precondition(filtered(true,false) == ["AA","BB"])
            precondition(filtered(false,true) == ["AA","CC"])
            precondition(filtered(true,true) == ["AA"])
            let frame = Frame(time:Date(),radios:radios,connected:"BB")
            let output = csv([Snapshot(label:"3F, \"stairs\"",frame:frame)], names:["AA":"Office"])
            precondition(output.contains("\"3F, \"\"stairs\"\"\""))
            precondition(output.contains("\"AA\",\"Office\",5,36,-58,-93,"))
            precondition(output.contains("\"BB\",\"\",5,36,-58,-93,yes"))
            precondition(radios.first?.snr == "35")
            print("Survey checks passed")
            exit(0)
        }
    }
    var body: some Scene {
        Window("WiFi Survey",id:"survey") { Dashboard() }.defaultSize(width:1190,height:750)
    }
}
