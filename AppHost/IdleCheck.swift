import AppKit
import QuickRingCore
import WebKit

/// Optional diagnostic for the hidden test panel. CPU and footprint below are deliberately
/// host-only, not a combined measurement for WebContent, Networking or GPU helpers.
enum IdleCheck {
    private static func sample() -> (Double, Double) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return (
            seconds(usage.ru_utime) + seconds(usage.ru_stime),
            result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        )
    }
    static func run(_ web: WKWebView, completion: @escaping (Result<String, Error>) -> Void) {
        let instrument = #"""
            motion.chooseMode("orbit")
            window._idleCounter = 0
            const original = CanvasRenderingContext2D.prototype.clearRect
            CanvasRenderingContext2D.prototype.clearRect = function(...args) {
              if(this.canvas.classList.contains("iris")) window._idleCounter++
              return original.apply(this,args)
            }
            motion.foldState(true)
            """#
        web.callAsyncJavaScript(instrument, arguments: [:], in: nil, in: .page) { result in
            if case .failure(let e) = result {
                completion(.failure(e))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                let (cpu0, size0) = sample()
                let start = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                    let (cpu1, size1) = sample()
                    let delta = ProcessInfo.processInfo.systemUptime - start
                    web.evaluateJavaScript("window._idleCounter") { n, error in
                        guard let draws = n as? Int, draws == 0 else {
                            completion(.failure(error ?? RingError("CHECK", "收起后画布仍在绘制。")))
                            return
                        }
                        let note = String(
                            format:
                                "Hidden native test panel %.1f s: %d draws, host-only CPU %.3f%%, footprint %.2f -> %.2f MiB (WebKit helpers excluded).",
                            delta, draws, (cpu1 - cpu0) * 100 / delta, size0, size1)
                        completion(.success(note))
                    }
                }
            }
        }
    }
}
