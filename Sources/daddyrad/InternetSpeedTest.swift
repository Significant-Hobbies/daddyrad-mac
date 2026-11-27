import Foundation
import Combine

@MainActor final class InternetSpeedTest: ObservableObject {
    private static let intro = "Measure download and upload over Wi-Fi. Uses internet data."
    @Published private(set) var status = intro
    @Published private(set) var running = false
    private var process: Process?

    func reset() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        running = false
        status = Self.intro
    }

    func start(_ interface: String) {
        guard !running else { return }
        let job = Process()
        let pipe = Pipe()
        job.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        job.arguments = ["-I", interface, "-M", "20", "-c"]
        job.standardOutput = pipe
        job.standardError = FileHandle.nullDevice
        do { try job.run() } catch {
            status = "macOS could not start the speed test."
            return
        }
        process = job
        running = true
        status = "Measuring download and upload…"
        Task {
            let result = await Task.detached(priority: .utility) {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                job.waitUntilExit()
                struct Result: Decodable {
                    let dl_throughput: Double
                    let ul_throughput: Double
                }
                guard job.terminationStatus == 0, let value = try? JSONDecoder().decode(Result.self, from: data),
                      value.dl_throughput > 0, value.ul_throughput > 0 else { return nil as String? }
                let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
                let down = (value.dl_throughput / 1e6).formatted(format)
                let up = (value.ul_throughput / 1e6).formatted(format)
                return "↓ \(down) Mbps download   ·   ↑ \(up) Mbps upload"
            }.value
            guard process === job else { return }
            process = nil
            running = false
            status = result ?? "Test incomplete. Check your connection and try again."
        }
    }
}
