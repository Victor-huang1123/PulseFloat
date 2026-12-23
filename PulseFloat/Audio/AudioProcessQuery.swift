import Foundation
import PulseFloatCore

/// 在背景查詢正在出聲的程序，結果送回主執行緒。
/// `AudioProcessList` 每個程序都要跟 coreaudiod 來回一次，全部約十幾毫秒，在主執行緒上跑會讓畫面掉格。
@MainActor
final class AudioProcessQuery {
    private let queue = DispatchQueue(label: "com.victorhuang.PulseFloat.audio-processes", qos: .userInitiated)
    private let onResult: @MainActor ([AudioProcessList.Process]) -> Void
    private var schedule = CoalescedQuery()

    init(onResult: @escaping @MainActor ([AudioProcessList.Process]) -> Void) {
        self.onResult = onResult
    }

    /// 要求查一次；已有查詢在跑時，完成後會再查一次。
    func request() {
        guard let generation = schedule.begin() else { return }
        queue.async { [weak self] in
            let processes = AudioProcessList.outputtingProcesses()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finish(processes, generation: generation) }
            }
        }
    }

    /// 進行中的查詢作廢，不再回報。
    func invalidate() {
        schedule.invalidate()
    }

    private func finish(_ processes: [AudioProcessList.Process], generation: Int) {
        let completion = schedule.finish(generation)
        if completion.runAgain { request() }
        if completion.isCurrent { onResult(processes) }
    }
}
