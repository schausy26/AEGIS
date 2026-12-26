import Darwin
import Foundation

struct CompletionMeasurement: Codable {
    let latencyMs: UInt64
    let generatedTokens: Int?
    let generationMs: Double?

    var tokensPerSecond: Double? {
        guard let generatedTokens, let generationMs else { return nil }
        return Double(generatedTokens) * 1_000 / generationMs
    }

    private struct Timings: Decodable {
        let predicted_n: Int
        let predicted_ms: Double
    }

    private struct Completion: Decodable {
        let timings: Timings?
    }

    init(payload: Data, latencyMs: UInt64) {
        self.latencyMs = latencyMs
        let timings = (try? JSONDecoder().decode(Completion.self, from: payload))?.timings
        if let timings, (1...96).contains(timings.predicted_n),
           timings.predicted_ms.isFinite, (1...180_000).contains(timings.predicted_ms) {
            generatedTokens = timings.predicted_n
            generationMs = timings.predicted_ms
        } else {
            generatedTokens = nil
            generationMs = nil
        }
    }

    func report(index: Int) {
        let rate = tokensPerSecond.map { String(format: "%.2f", $0) } ?? "unavailable"
        print("phase23 metric=completion index=\(index) latency_ms=\(latencyMs) raw_tokens_per_second=\(rate)")
    }
}

struct QualificationMeasurements: Codable {
    let startupMs: UInt64
    let peakPhysicalBytes: UInt64?
    let networkSamples: Int
    let completions: [CompletionMeasurement]

    static func elapsedMs(since start: UInt64) -> UInt64 {
        (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    func report() {
        let peak = peakPhysicalBytes.map(String.init) ?? "unavailable"
        print("phase23 metric=cold_ready_ms value=\(startupMs)")
        print("phase23 metric=model_lifetime_peak_physical_bytes value=\(peak)")
        print("phase23 metric=model_socket_samples_with_no_ip_sockets value=\(networkSamples)")
        for (index, completion) in completions.enumerated() {
            completion.report(index: index + 1)
        }
    }
}

#if !AEGIS_AUTH_FIXTURE
@_silgen_name("phase23_model_sample")
private func phase23ModelSample(_ pid: Int32, _ peak: UnsafeMutablePointer<UInt64>) -> Int32

struct ModelSamples {
    private(set) var peak: UInt64?
    private(set) var count = 0

    mutating func record(pid: pid_t) throws {
        var bytes: UInt64 = 0
        guard phase23ModelSample(pid, &bytes) == 0 else { throw InferenceError.invalidResponse }
        if bytes > 0 { peak = max(peak ?? 0, bytes) }
        count += 1
    }
}
#endif
