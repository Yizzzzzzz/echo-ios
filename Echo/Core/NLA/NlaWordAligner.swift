import ExecuTorch
import Foundation

extension NlaWorker {
    func align(_ source: NlaSource, audio: NlaAudio, storage: NlaStorage,
                      progress: @escaping NlaProgress) async throws -> String {
        try Task.checkCancellation()
        progress("正在校验模型与发音表…")
        try storage.verify()
        var logits = try await inferAudio(audio, model: storage.file(.model), progress: progress)
        try Task.checkCancellation()
        progress("正在生成逐字歌词…")
        let table = try NlaPronunciation(Data(contentsOf: storage.file(.pronunciation)))
        return try NlaCTC.yrc(logits: &logits, lines: source.lines, table: table)
    }

    // 整曲 PCM 和 Module 仅在此阶段持有，退出后再加载 NPR1 和构建 CTC 回溯表。
    private func inferAudio(_ audio: NlaAudio, model: URL, progress: @escaping NlaProgress) async throws -> [Float] {
        let pcm = try await audio.samples(progress: progress)
        try Task.checkCancellation()
        progress("正在加载对齐模型…")
        return try autoreleasepool { try infer(pcm, model: model, progress: progress) }
    }

    /// 一个任务独占一个非线程安全的 Module，串行 forward，逐块拷出有效帧。
    private func infer(_ pcm: NlaPCM, model: URL, progress: NlaProgress) throws -> [Float] {
        let module = Module(filePath: model.path)
        do { try module.load("forward") }
        catch { throw NlaError("加载 ExecuTorch 模型失败，\(error.localizedDescription)") }
        let frontend = NlaMelFrontend()
        let chunks = NlaSpec.chunks(samples: pcm.count)
        let expected = (pcm.count + 319) / 320 * NlaSpec.symbols
        var logits = [Float]()
        logits.reserveCapacity(expected)
        for (i, range) in chunks.enumerated() {
            try Task.checkCancellation()
            progress("正在推理逐字时间（\(i + 1)/\(chunks.count)）…")
            try autoreleasepool {
                let chunk = pcm.window(range, paddedTo: NlaSpec.chunk)
                let features = try frontend.compute(chunk)
                let input = Tensor<Float>(features, shape: [1, 80, 2000])
                let output: Tensor<Float> = try module.forward(input)
                guard output.shape == [1, 1000, 127], output.dimensionOrder == [0, 1, 2] else {
                    throw NlaError("模型输出形状或维序异常")
                }
                let values = output.scalars()
                guard values.count == 1000 * NlaSpec.symbols, values.allSatisfy(\.isFinite) else {
                    throw NlaError("模型输出长度或数值异常")
                }
                let keep = NlaSpec.frames(range, total: pcm.count)
                logits.append(contentsOf: values[(keep.lowerBound * NlaSpec.symbols)..<(keep.upperBound * NlaSpec.symbols)])
            }
        }
        guard logits.count == expected else { throw NlaError("分块推理帧数不匹配") }
        return logits
    }
}
