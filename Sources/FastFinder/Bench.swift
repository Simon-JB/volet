#if BENCH
import AppKit
import FastFinderCore

/// Timings of everyday actions, up to the moment the result is drawn. Built by scripts/bench.sh only.
enum Bench {
    static func footprint() -> Double {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Double(info.phys_footprint) / 1_048_576
    }
    static func sinceStart() -> Double {
        var kp = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &kp, &size, nil, 0)
        let t = kp.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000
    }
    static func out(_ name: String, _ values: [Double], _ unit: String = "ms") {
        let s = values.sorted()
        print(String(format: "%-34@ median %8.2f  worst %8.2f %@", name as NSString, s[s.count / 2], s.last!, unit))
    }
    static func wait(_ s: Double) {
        // As in the app itself, where what a key press leaves behind is released after it.
        let end = Date().addingTimeInterval(s)
        repeat { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.05))) } } while Date() < end
    }

    static var marks: [(String, Double)] = []
    static func mark(_ s: String) { marks.append((s, sinceStart())) }

    static func run(_ b: Browser) {
        if let big = ProcessInfo.processInfo.environment["FF_SIZES"] {
            wait(1)
            let pane = b.active, t = Date(); var cpu0 = rusage(); getrusage(RUSAGE_SELF, &cpu0)
            func opening() -> Double { let t = DispatchTime.now().uptimeNanoseconds; pane.navigate(big); b.window!.displayIfNeeded(); let ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6; wait(0.1); pane.navigate(Store.home); wait(0.1); return ms }
            print(String(format: "before: memory %.1f MB, opening %.2f ms", footprint(), opening()))
            pane.navigate(big); wait(0.5)
            var during: [Double] = [], peak = 0.0
            while !FolderSizes.shared.filling.isEmpty, -t.timeIntervalSinceNow < 50 { during.append(opening()); peak = max(peak, footprint()); pane.navigate(big); wait(0.4) }
            var cpu1 = rusage(); getrusage(RUSAGE_SELF, &cpu1)
            print(String(format: "measured in %.1f s, CPU %.1f s, peak memory %.1f MB", -t.timeIntervalSinceNow, Double(cpu1.ru_utime.tv_sec + cpu1.ru_stime.tv_sec - cpu0.ru_utime.tv_sec - cpu0.ru_stime.tv_sec), peak), "still to do:", pane.unmeasured)
            if !during.isEmpty { out("opening meanwhile", during) }
            out("   of which reading sizes", (0..<15).map { _ in wait(0.1); let t = DispatchTime.now().uptimeNanoseconds; _ = FolderSizes.shared.index.sizes(in: big); return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 })
            out("opening once known", (0..<15).map { _ in opening() })
            wait(2); print(String(format: "memory after %.1f MB", footprint()))
            exit(0)
        }
        if ProcessInfo.processInfo.environment["FF_COLUMNS"] != nil { wait(1); DropCheck.columns(b) }
        if ProcessInfo.processInfo.environment["FF_DROP"] != nil { wait(1.2); DropCheck.run(b) }
        if let what = ProcessInfo.processInfo.environment["FF_LOOP"] {
            let pane = b.active, end = Date().addingTimeInterval(6)
            while Date() < end {
                pane.navigate(Paths.join(Store.home, what)); b.window!.contentView!.layoutSubtreeIfNeeded(); b.window!.displayIfNeeded(); CATransaction.flush(); wait(0.002)
                pane.navigate(Paths.join(Store.home, ".fastfinder")); wait(0.002)
            }
            exit(0)
        }
        setvbuf(stdout, nil, _IONBF, 0)
        let window = b.window!
        func time(_ body: () -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            autoreleasepool {
                body()
                window.contentView!.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        }
        _ = time {}
        if ProcessInfo.processInfo.environment["FF_FIRST"] != nil { print(String(format: "launch %.0f", sinceStart()), marks.map { String(format: "%@ %.0f", $0.0, $0.1) }) }
        if ProcessInfo.processInfo.environment["FF_FIRST"] != nil {
            wait(2.5)
            for _ in 0..<3 {
                let t0 = DispatchTime.now().uptimeNanoseconds; func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 }
                b.perform(.goTo); let a = ms(); window.contentView!.layoutSubtreeIfNeeded(); let l = ms(); window.displayIfNeeded(); let d = ms(); CATransaction.flush()
                print(String(format: "goTo: perform %.1f layout %.1f display %.1f flush %.1f", a, l - a, d - l, ms() - d)); wait(0.2); b.closePanels(); wait(0.1)
            }
            wait(0.2); b.closePanels(); wait(0.1)
            print("viewBig", time { b.perform(.viewBig) })
            exit(0)
        }
        print(String(format: "launch to first picture            %.0f ms", sinceStart()))
        print(marks.map { String(format: "   %@ %.0f", $0.0, $0.1) }.joined(separator: ","))
        wait(1.5)
        print(String(format: "memory after launch                %.1f MB", footprint()))
        let home = Store.home, pane = b.active
        for name in ["small", "n2000", "n20000"] {
            var t: [Double] = []
            for _ in 0..<7 { if ProcessInfo.processInfo.environment["FF_COLD"] != nil { Listings.shared.forget() }; t.append(time { pane.navigate(Paths.join(home, name)) }); wait(name == "n20000" ? 0.25 : 0.05); pane.navigate(home); wait(0.05) }
            out("open folder " + name, t)
        }
        pane.navigate(Paths.join(home, "n2000")); wait(0.3)
        out("move cursor", (0..<200).map { _ in time { pane.moveCursor(to: pane.cursor + 1) } })
        out("page down", (0..<40).map { _ in time { pane.moveCursor(to: pane.cursor + 25) } })
        out("go to parent", (0..<7).map { _ in pane.navigate(Paths.join(home, "small")); wait(0.05); return time { pane.goParent() } })
        pane.navigate(Paths.join(home, "n20000")); wait(0.5)
        out("filter 20,000 files, per key", ["f", "fi", "fil", "file", "file 4", "file 49"].map { f in time { pane.setFilter(f) } })
        pane.setFilter("")
        out("sort 20,000 files", [Action.sortSize, .sortModified, .sortName].map { a in time { b.perform(a) } })
        pane.navigate(home); wait(0.2)
        for a in [Action.goTo, .findFiles, .actions, .operations, .viewBig, .viewList, .newTab, .closeTab] {
            out("action: " + a.rawValue, (0..<3).map { _ in
                let t = time { b.perform(a) }
                wait(0.15)
                if [.goTo, .findFiles, .actions].contains(a) { b.closePanels() }
                wait(0.05)
                return t
            })
        }
        for _ in 0..<6 {
            let ms = time { pane.navigate(home + "/many.zip") }; print(String(format: "open zip with 50,000 files %8.2f ms", ms)); wait(0.3); pane.navigate(home); wait(0.05)
        }
        print(String(format: "memory after all of it             %.1f MB", footprint()))
        pane.navigate(home); wait(3)
        print(String(format: "memory 3 s later, back at home     %.1f MB", footprint()))
        if ProcessInfo.processInfo.environment["FF_IDLE"] != nil { wait(62); print(String(format: "memory after a minute idle           %.1f MB", footprint())) }
        if ProcessInfo.processInfo.environment["FF_HOLD"] != nil { wait(25) }
        exit(0)
    }
}
#endif
