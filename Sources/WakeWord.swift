import Foundation

// Picovoice Porcupine: an on-device detector trained on the exact phrase "Hey Wilco", far more
// reliable than looking for the phrase in general speech-to-text. Loaded at runtime (dlopen) so
// Wingsuit builds and runs without it; active only when PICOVOICE_ACCESS_KEY and a keyword file exist.
final class WakeWord {
    private typealias Init = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32,
                                             UnsafePointer<UnsafePointer<CChar>?>, UnsafePointer<Float>, UnsafeMutablePointer<OpaquePointer?>) -> Int32
    private typealias Process = @convention(c) (OpaquePointer, UnsafePointer<Int16>, UnsafeMutablePointer<Int32>) -> Int32
    private typealias FrameLength = @convention(c) () -> Int32
    private typealias Delete = @convention(c) (OpaquePointer) -> Void
    private typealias StatusString = @convention(c) (Int32) -> UnsafePointer<CChar>

    private var handle: OpaquePointer?
    private var process: Process?
    private var delete: Delete?
    private var frame = 512
    private var pending: [Int16] = []
    var onDetected: () -> Void = {}

    // Where a downloaded "Hey Wilco" keyword file (.ppn for macOS) may live.
    static var keywordPath: String? {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wingsuit")
        let candidates: [String?] = [Bundle.main.path(forResource: "hey-wilco", ofType: "ppn"), support.appendingPathComponent("hey-wilco.ppn").path]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) }
    }

    // Returns nil when Porcupine isn't set up, or an explanation if it failed to start.
    func start() -> String? {
        guard let key = envValue("PICOVOICE_ACCESS_KEY"), let keyword = WakeWord.keywordPath else { return nil }
        guard let lib = Bundle.main.privateFrameworksPath.map({ "\($0)/libpv_porcupine.dylib" }),
              let model = Bundle.main.path(forResource: "porcupine_params", ofType: "pv"),
              let dl = dlopen(lib, RTLD_NOW) else { return "Porcupine library missing from the app bundle." }
        func sym<T>(_ name: String, _: T.Type) -> T? { dlsym(dl, name).map { unsafeBitCast($0, to: T.self) } }
        guard let initFn = sym("pv_porcupine_init", Init.self), let proc = sym("pv_porcupine_process", Process.self),
              let len = sym("pv_porcupine_frame_length", FrameLength.self), let del = sym("pv_porcupine_delete", Delete.self) else {
            return "Porcupine library is incomplete."
        }
        var object: OpaquePointer?
        var sensitivity: Float = 0.6
        let status: Int32 = keyword.withCString { kw in
            var paths: [UnsafePointer<CChar>?] = [kw]
            return initFn(key, model, "best", 1, &paths, &sensitivity, &object)
        }
        guard status == 0, let object else {
            let msg = sym("pv_status_to_string", StatusString.self).map { String(cString: $0(status)) } ?? "status \(status)"
            return "Porcupine didn't start: \(msg). Check PICOVOICE_ACCESS_KEY and that the keyword file is the macOS one."
        }
        handle = object
        process = proc
        delete = del
        frame = Int(len())
        return "ok"
    }

    var active: Bool { handle != nil }

    // 16 kHz, 16-bit mono samples (the same audio the speech analyzer receives).
    func feed(_ samples: UnsafeBufferPointer<Int16>) {
        guard let handle, let process else { return }
        pending.append(contentsOf: samples)
        var index: Int32 = -1
        while pending.count >= frame {
            pending.withUnsafeBufferPointer { buf in _ = process(handle, buf.baseAddress!, &index) }
            pending.removeFirst(frame)
            if index >= 0 {
                index = -1
                DispatchQueue.main.async { self.onDetected() }
            }
        }
    }

    deinit { if let handle, let delete { delete(handle) } }
}
