import Foundation
import Darwin

// MARK: - Timing & Statistics

@inline(__always)
func nowNs() -> UInt64 {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

struct Stats {
    let iterations: Int
    let minUs: Double
    let p50Us: Double
    let p95Us: Double
    let p99Us: Double
    let meanUs: Double
    let stddevUs: Double
    let checksum: UInt64

    func toDict() -> [String: Any] {
        return [
            "iterations": iterations,
            "min_us": minUs,
            "p50_us": p50Us,
            "p95_us": p95Us,
            "p99_us": p99Us,
            "mean_us": meanUs,
            "stddev_us": stddevUs,
            "checksum": String(checksum)
        ]
    }
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
    return sorted[idx]
}

func measure(warmup: Int, iterations: Int, _ body: () -> UInt64) -> Stats {
    var sink: UInt64 = 0
    for _ in 0..<warmup {
        sink &+= body()
    }
    var samples = [Double]()
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        let t0 = nowNs()
        sink &+= body()
        let t1 = nowNs()
        samples.append(Double(t1 - t0) / 1000.0)
    }
    let sorted = samples.sorted()
    let mean = samples.reduce(0, +) / Double(samples.count)
    let variance = samples.reduce(0.0) { acc, v in
        let d = v - mean
        return acc + d * d
    } / Double(max(1, samples.count - 1))
    return Stats(
        iterations: iterations,
        minUs: sorted.first ?? 0,
        p50Us: percentile(sorted, 0.50),
        p95Us: percentile(sorted, 0.95),
        p99Us: percentile(sorted, 0.99),
        meanUs: mean,
        stddevUs: sqrt(variance),
        checksum: sink
    )
}

// MARK: - Deterministic Synthetic Data (identical LCG algorithm used in Blood)

struct Lcg {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

func makeSyntheticPair(taskCount: Int, seed: UInt64) -> (Reading, Reading) {
    var rng = Lcg(state: seed)
    var s1 = SystemStats()
    s1.total = 64 * 1024 * 1024 * 1024
    s1.used = 42 * 1024 * 1024 * 1024
    s1.wired = 8 * 1024 * 1024 * 1024
    s1.compressed = 6 * 1024 * 1024 * 1024
    s1.busy = 1_000_000
    s1.kernel = 300_000
    s1.idle = 4_000_000
    s1.swap = 512 * 1024 * 1024
    s1.freeDisk = 120_000_000_000
    s1.diskSize = 1_000_000_000_000
    s1.battery = 85

    var s2 = s1
    s2.busy += 450
    s2.kernel += 120
    s2.idle += 1350

    var r1 = Reading(time: 100.0, system: s1)
    var r2 = Reading(time: 103.0, system: s2)
    r1.visible = taskCount + 40
    r2.visible = taskCount + 40
    r1.tasks.reserveCapacity(taskCount)
    r2.tasks.reserveCapacity(taskCount)

    let namePool = [
        "WindowServer", "Safari", "Xcode", "clang", "swift-frontend",
        "Google Chrome Helper", "Slack", "Finder", "kernel_task", "mds_stores",
        "Dock", "loginwindow", "Terminal", "python3", "node", "rust-analyzer"
    ]

    for i in 0..<taskCount {
        let pid = Int32(100 + i)
        let birth = UInt64(10_000 + (i % 97))
        let id = Identity(pid: pid, birth: birth)
        let name = "\(namePool[i % namePool.count])-\(i % 23)"
        let cpu1 = (rng.next() % 1_000_000) * 1000
        let dcpu = (rng.next() % 50) * 1_000_000 // intentional ties!
        let mem = ((rng.next() % 64) + 1) * 16 * 1024 * 1024
        let rd1 = (rng.next() % 100_000) * 4096
        let wr1 = (rng.next() % 50_000) * 4096
        let drd = (i % 5 == 0) ? (rng.next() % 200) * 4096 : 0
        let dwr = (i % 7 == 0) ? (rng.next() % 100) * 4096 : 0

        r1.tasks[id] = TaskReading(name: name, cpu: cpu1, memory: mem, disk: Counts(first: rd1, second: wr1))
        r2.tasks[id] = TaskReading(name: name, cpu: cpu1 + dcpu, memory: mem, disk: Counts(first: rd1 + drd, second: wr1 + dwr))

        if i < 200 {
            let rx1 = (rng.next() % 10_000_000)
            let tx1 = (rng.next() % 5_000_000)
            let drx = (i % 4 == 0) ? (rng.next() % 500_000) : 0
            let dtx = (i % 6 == 0) ? (rng.next() % 200_000) : 0
            r1.traffic[pid] = Counts(first: rx1, second: tx1)
            r2.traffic[pid] = Counts(first: rx1 + drx, second: tx1 + dtx)
        }
    }

    for j in 0..<8 {
        let name = "en\(j)"
        let baseIn = UInt64(j + 1) * 100_000_000
        let baseOut = UInt64(j + 1) * 50_000_000
        r1.links[name] = Counts(first: baseIn, second: baseOut)
        r2.links[name] = Counts(first: baseIn + UInt64(j * 120_000), second: baseOut + UInt64(j * 45_000))
    }

    for d in 0..<4 {
        let reg = UInt64(1000 + d)
        let label = "disk\(d) · 1 TB"
        let baseR = UInt64(d + 1) * 500_000_000
        let baseW = UInt64(d + 1) * 250_000_000
        r1.devices[reg] = Device(label: label, counts: Counts(first: baseR, second: baseW))
        r2.devices[reg] = Device(label: label, counts: Counts(first: baseR + UInt64(d * 800_000), second: baseW + UInt64(d * 300_000)))
    }

    r1.trafficTime = 100.0
    r2.trafficTime = 103.0
    return (r1, r2)
}

func frameDigest(_ f: Frame) -> UInt64 {
    var h: UInt64 = 1469598103934665603
    func mix(_ v: UInt64) {
        h ^= v
        h = h &* 1099511628211
    }
    for m in Metric.allCases {
        if let v = f.values[m] {
            mix(UInt64(max(0, Int64((v * 1000.0).rounded()))))
        }
        if let rows = f.leaders[m] {
            mix(UInt64(rows.count))
            for r in rows {
                mix(UInt64(bitPattern: Int64(r.id?.pid ?? 0)))
                mix(UInt64(max(0, Int64(((r.score(m) ?? 0) * 100.0).rounded()))))
            }
        }
    }
    mix(UInt64(f.devices.count))
    mix(UInt64(f.networkTasks.count))
    return h
}

// MARK: - Golden Parity Verification

func runParityChecks() -> [String: Any] {
    var passed = 0
    var failed = 0
    var details: [String] = []

    func check(_ name: String, _ cond: Bool) {
        if cond {
            passed += 1
        } else {
            failed += 1
            details.append("FAIL: \(name)")
        }
    }

    var s = SystemStats()
    s.total = 100; s.used = 75; s.busy = 100; s.idle = 50
    let id = Identity(pid: 7, birth: 1)
    let initial = Counts(first: 100, second: 5)
    let start = TaskReading(name: "worker", cpu: 10, memory: 100, disk: initial)
    var a = Reading(time: 10, system: s, tasks: [id: start], links: ["en0": initial])
    let first = Frame(a, after: nil)
    check("warmup_memory_only", first.values == [.memory: 75])

    s.wired = 20; s.compressed = 10; s.kernel = 2; s.busy += 5; s.idle += 15
    let end = TaskReading(name: "worker", cpu: 110, memory: 200, disk: Counts(first: 1100, second: 5))
    var b = Reading(time: 12, system: s, tasks: [id: end], links: ["en0": Counts(first: 100, second: 25)])
    let result = Frame(b, after: a, tick: 0.01)
    check("basic_rates", result.values == [.memory: 75, .cpu: 25, .disk: 500, .network: 10])
    check("leader_cpu", result.leaders[.cpu]?.first?.cpu == 50)
    check("pairs", result.pairs[.network]?.1 == 10 && result.pairs[.disk]?.0 == 500)

    a.traffic = Traffic.parse("time,,bytes_in,bytes_out,\n09:00:00,example.7,100,500,\n")
    b.traffic = Traffic.parse("09:00:02,Worker, beta.7,800,600,\nbad.data,foo,bar,\n")
    a.devices[5] = Device(label: "disk0", counts: initial)
    b.devices[5] = Device(label: "disk0", counts: Counts(first: 300, second: 205))
    b.devices[6] = Device(label: "disk1", counts: initial)
    let io = Frame(b, after: a)
    check("nettop_rates", io.networkTasks.first?.rates?.0 == 350 && io.networkTasks.first?.rates?.1 == 50)
    check("devices_and_disk", io.devices.count == 1 && io.deviceTotal == 200 && io.values[.disk] == 500)
    check("layers_cpu", io.layers(.cpu, devices: false) == [15, 10])
    check("layers_memory", io.layers(.memory, devices: false) == [45, 20, 10])

    var layerSumOk = true
    for metric in Metric.allCases {
        for devices in [true, false] {
            let sum = io.layers(metric, devices: devices).reduce(0, +)
            if sum != io.value(metric, devices: devices) { layerSumOk = false }
        }
    }
    check("layers_sum_invariant", layerSumOk)

    var delayed = b
    delayed.trafficTime = 14
    check("delayed_traffic_time", Frame(delayed, after: a).taskTraffic == 200)
    delayed.traffic = [:]
    check("empty_traffic", Frame(delayed, after: a).taskTraffic == nil)
    delayed.traffic = a.traffic
    check("zero_traffic_filtered", Frame(delayed, after: a).networkTasks.isEmpty)

    check("bytes_rounding", bytes(999_600) == "1.0 MB" && bytes(9960) == "10 KB" && bytes(1024, binary: true) == "1.0 KiB")
    check("cores_format", cores(144) == "1.44" && cores(0.4) == "<0.01" && cores(nil) == "–")

    var reset = b
    reset.traffic[7] = Counts(first: 0, second: 0)
    reset.devices[5] = Device(label: "disk0", counts: Counts(first: 0, second: 0))
    check("counter_reset", Frame(reset, after: a).networkTasks.isEmpty && Frame(reset, after: a).deviceTotal == nil)

    var bReuse = b
    bReuse.tasks = [Identity(pid: 7, birth: 2): end]
    bReuse.links["en0"] = Counts(first: 0, second: 10)
    let reuse = Frame(bReuse, after: a)
    check("pid_reuse", reuse.networkTasks.isEmpty && reuse.leaders[.cpu]?.isEmpty == true && reuse.values[.disk] == nil && reuse.values[.network] == nil)

    var bGap = bReuse
    bGap.time = 25
    check("gap_limit", Frame(bGap, after: a).values == [.memory: 75])

    var history = History()
    history.inspect(7)
    check("history_empty_inspect", history.selected == nil)
    for i in 0...250 {
        history.append(Frame(a, after: nil, date: Date(timeIntervalSince1970: Double(i * 2))))
        if i == 5 { history.inspect(1) }
    }
    check("history_window_and_freeze", history.frames.count == 151 && history.selected?.date.timeIntervalSince1970 == 2)
    history.frozen = nil
    check("history_resume", history.selected?.date.timeIntervalSince1970 == 500)
    history.append(Frame(a, after: nil, date: Date(timeIntervalSince1970: 499)))
    check("history_backward_clock", history.frames.count == 1)

    var cadence = Cadence()
    var late = b
    late.time = 19
    late.thermal = .nominal
    let quiet = Frame(late, after: a)
    check("cadence_state_machine",
          cadence.delay(after: first, panelOpen: false) == 3 &&
          cadence.delay(after: quiet, panelOpen: false) == 6 &&
          cadence.delay(after: quiet, panelOpen: false) == 9 &&
          cadence.delay(after: quiet, panelOpen: true) == 3)

    // Top-20 tie-breaking stability
    var many = a
    many.tasks.removeAll()
    for pid in 1...500 {
        many.tasks[Identity(pid: Int32(pid), birth: 1)] = TaskReading(
            name: "app-\(pid % 5)", cpu: 1, memory: UInt64(pid % 7), disk: initial)
    }
    let expected = many.tasks.keys.sorted { left, right in
        if left.pid % 7 != right.pid % 7 { return left.pid % 7 > right.pid % 7 }
        if left.pid % 5 != right.pid % 5 { return left.pid % 5 < right.pid % 5 }
        return left.pid < right.pid
    }
    let ranked = Frame(many, after: nil).leaders[.memory] ?? []
    check("top20_tie_breaking", ranked.compactMap(\.id) == Array(expected.prefix(20)))

    // Timeline geometry
    let mixed = Timeline([0, 6, 12, 15, 18].map { Date(timeIntervalSince1970: Double($0)) })
    check("timeline_line_selection", mixed.selection(x: 60, width: 180, peak: nil) == 1 && mixed.selection(x: 149, width: 180, peak: 2) == 3)

    let barLayout = Timeline([0, 9, 18, 27, 33, 39, 45, 48, 51, 54, 57, 60].map { Date(timeIntervalSince1970: Double($0)) }, bars: true)
    var barOk = true
    var lastEnd = 0.0
    for i in 0..<12 {
        let bar = barLayout.bar(at: i, width: 342.0, small: false)
        if !(bar.width > 0 && bar.x >= lastEnd && bar.x + bar.width <= 342.0) { barOk = false }
        if barLayout.selection(x: bar.x + bar.width / 2, width: 342.0, peak: 1) != i { barOk = false }
        lastEnd = bar.x + bar.width
    }
    check("timeline_bars_geometry", barOk && (342.0 - lastEnd) < 1.0)

    // Cross-language golden digest on 500-task synthetic pair
    let (synA, synB) = makeSyntheticPair(taskCount: 500, seed: 42)
    let synFrame = Frame(synB, after: synA, date: Date(timeIntervalSince1970: 1000), tick: 1.0 / 24_000_000.0)
    let digest = frameDigest(synFrame)

    return [
        "passed": passed,
        "failed": failed,
        "details": details,
        "synthetic_500_digest": String(digest),
        "synthetic_500_cpu": synFrame.values[.cpu] ?? -1,
        "synthetic_500_mem": synFrame.values[.memory] ?? -1,
        "synthetic_500_disk": synFrame.values[.disk] ?? -1,
        "synthetic_500_net": synFrame.values[.network] ?? -1,
        "synthetic_500_top_cpu_pid": synFrame.leaders[.cpu]?.first?.id?.pid ?? -1,
        "synthetic_500_top_mem_pid": synFrame.leaders[.memory]?.first?.id?.pid ?? -1
    ]
}

// MARK: - Live Amdahl's Law Probe Breakdown

func runLiveBreakdown() -> [String: Any] {
    var taskBuf = [TaskStats](repeating: TaskStats(), count: 8192)
    var visible: Int32 = 0
    var lastTaskCount: Int32 = 0
    var linkBuf = [LinkStats](repeating: LinkStats(), count: 64)
    var lastLinkCount: Int32 = 0
    var devBuf = [DeviceStats](repeating: DeviceStats(), count: 64)
    var lastDevCount: Int32 = 0

    let sysStats = measure(warmup: 5, iterations: 50) {
        let s = systemStats()
        return s.busy &+ s.used
    }
    let tskStats = measure(warmup: 3, iterations: 30) {
        let n = taskStats(&taskBuf, 8192, &visible)
        lastTaskCount = n
        return UInt64(max(0, n)) &+ (n > 0 ? taskBuf[0].cpu : 0)
    }
    let lnkStats = measure(warmup: 5, iterations: 50) {
        let n = linkStats(&linkBuf, 64)
        lastLinkCount = n
        return UInt64(max(0, n)) &+ (n > 0 ? linkBuf[0].incoming : 0)
    }
    let devStats = measure(warmup: 5, iterations: 50) {
        let n = deviceStats(&devBuf, 64)
        lastDevCount = n
        return UInt64(max(0, n)) &+ (n > 0 ? devBuf[0].readBytes : 0)
    }

    let collectOnly = measure(warmup: 3, iterations: 25) {
        let r = Reading.collect()
        return UInt64(r.tasks.count) &+ r.system.busy
    }

    let rA = Reading.collect()
    var rB = Reading.collect()
    rB.time = rA.time + 3.0
    let frameLive = measure(warmup: 10, iterations: 100) {
        let f = Frame(rB, after: rA)
        return frameDigest(f)
    }

    let nettopRun = measure(warmup: 1, iterations: 5) {
        let m = Traffic.snapshot()
        return UInt64(m.count)
    }
    let nettopCount = Traffic.snapshot().count

    return [
        "probe_systemStats": sysStats.toDict(),
        "probe_taskStats": tskStats.toDict(),
        "probe_linkStats": lnkStats.toDict(),
        "probe_deviceStats": devStats.toDict(),
        "reading_collect_total": collectOnly.toDict(),
        "frame_on_live_reading": frameLive.toDict(),
        "traffic_nettop_snapshot": nettopRun.toDict(),
        "observed_counts": [
            "tasks_collected": Int(lastTaskCount),
            "tasks_visible": Int(visible),
            "links": Int(lastLinkCount),
            "devices": Int(lastDevCount),
            "nettop_processes": nettopCount
        ]
    ]
}

// MARK: - Main

@main struct BenchSwift {
    static func main() throws {
        let fixturePath = CommandLine.arguments.count > 1
            ? CommandLine.arguments[1]
            : "benchmarks/fixtures/nettop_500.csv"
        let csvText = try String(contentsOfFile: fixturePath, encoding: .utf8)

        let parity = runParityChecks()

        // 1. Traffic.parse on 500-line realistic nettop CSV
        let benchNettopParse = measure(warmup: 20, iterations: 200) {
            let parsed = Traffic.parse(csvText)
            var sum: UInt64 = UInt64(parsed.count)
            for (k, v) in parsed {
                sum &+= UInt64(k) &+ v.first &+ v.second
            }
            return sum
        }

        // 2. Frame(500 tasks)
        let (r500a, r500b) = makeSyntheticPair(taskCount: 500, seed: 42)
        let tick = 1.0 / 24_000_000.0
        let fixedDate = Date(timeIntervalSince1970: 1700000000)
        let benchFrame500 = measure(warmup: 20, iterations: 200) {
            let f = Frame(r500b, after: r500a, date: fixedDate, tick: tick)
            return frameDigest(f)
        }

        // 3. Frame(2000 tasks)
        let (r2000a, r2000b) = makeSyntheticPair(taskCount: 2000, seed: 99)
        let benchFrame2000 = measure(warmup: 10, iterations: 100) {
            let f = Frame(r2000b, after: r2000a, date: fixedDate, tick: tick)
            return frameDigest(f)
        }

        // 4. History 160-frame append + sliding eviction + inspect
        let sampleFrame = Frame(r500b, after: r500a, date: fixedDate, tick: tick)
        let prebuiltFrames: [Frame] = (0..<200).map { i in
            Frame(r500b, after: r500a, date: Date(timeIntervalSince1970: 1700000000 + Double(i * 3)), tick: tick)
        }
        _ = sampleFrame
        let benchHistory = measure(warmup: 10, iterations: 100) {
            var h = History()
            for (i, f) in prebuiltFrames.enumerated() {
                h.append(f)
                if i == 80 { h.inspect(40) }
                if i == 120 { h.frozen = nil }
            }
            return UInt64(h.frames.count) &+ UInt64(h.selected?.devices.count ?? 0)
        }

        // 5. Timeline (100 mixed-cadence frames: build + 100 bars + 100 hit-tests)
        var dates100: [Date] = []
        var t = 1700000000.0
        for i in 0..<100 {
            dates100.append(Date(timeIntervalSince1970: t))
            t += (i < 40) ? 9.0 : ((i < 70) ? 6.0 : 3.0)
        }
        let benchTimeline = measure(warmup: 50, iterations: 500) {
            let tlBars = Timeline(dates100, bars: true)
            let tlLine = Timeline(dates100, bars: false)
            var acc: UInt64 = 0
            for i in 0..<100 {
                let b = tlBars.bar(at: i, width: 342.0, small: false)
                acc &+= UInt64(max(0, Int64((b.x + b.width) * 100)))
                let x = Double(i) * 3.42
                acc &+= UInt64(tlBars.selection(x: x, width: 342.0, peak: 55))
                acc &+= UInt64(tlLine.selection(x: x, width: 342.0, peak: 55))
            }
            return acc
        }

        // 6. Format units 10,000 values
        let benchFormat = measure(warmup: 10, iterations: 50) {
            var acc: UInt64 = 0
            for i in 0..<10_000 {
                let v = Double(i) * 123_456.7
                acc &+= UInt64(bytes(v, binary: false).utf8.count)
                acc &+= UInt64(bytes(v, binary: true).utf8.count)
                acc &+= UInt64(cores(Double(i % 800) * 0.5).utf8.count)
            }
            return acc
        }

        // 7. Live Amdahl breakdown
        let live = runLiveBreakdown()

        // Physical footprint of benchmark process
        var rinfo = rusage_info_v4()
        let rinfoSize = withUnsafeMutablePointer(to: &rinfo) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
            }
        }
        let physFootprint = rinfoSize == 0 ? rinfo.ri_phys_footprint : 0

        let out: [String: Any] = [
            "implementation": "swift",
            "parity": parity,
            "microbenchmarks": [
                "traffic_parse_500": benchNettopParse.toDict(),
                "frame_500_tasks": benchFrame500.toDict(),
                "frame_2000_tasks": benchFrame2000.toDict(),
                "history_200_appends": benchHistory.toDict(),
                "timeline_100_bars_and_hit": benchTimeline.toDict(),
                "format_units_10k": benchFormat.toDict()
            ],
            "live_breakdown": live,
            "bench_process_phys_footprint_bytes": physFootprint
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        if let str = String(data: jsonData, encoding: .utf8) {
            print(str)
        }
    }
}
