import Foundation
#if canImport(llama)
import llama
#else
import LlamaFramework
#endif

public enum LocalGenerator {
    public enum Failure: LocalizedError {
        case load, tooLong, inference, empty
        public var errorDescription: String? {
            switch self {
            case .load: return "Модель не открылась. Проверь файл Qwen GGUF и доступную память."
            case .tooLong: return "Текст превышает контекст. Выдели более короткий фрагмент."
            case .inference: return "Ошибка локальной генерации. Попробуй меньшую модель."
            case .empty: return "Модель не вернула текст."
            }
        }
    }
    private static let initialize: Void = { llama_backend_init() }()
    private static let lock = NSLock()

    public static func generate(model url: URL, prompt: String, temperature: Float, limit: Int,
                                gpu: Bool, update: @escaping (String) -> Void) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        try Task.checkCancellation()
        _ = initialize
        var params = llama_model_default_params()
        params.n_gpu_layers = gpu ? 99 : 0
        guard let model = llama_model_load_from_file(url.path, params) else { throw Failure.load }
        defer { llama_model_free(model) }
        guard let vocab = llama_model_get_vocab(model) else { throw Failure.load }
        guard prompt.utf8.count <= 40000 else { throw Failure.tooLong }
        var tokens = [llama_token](repeating: 0, count: 4096)
        let count = llama_tokenize(vocab, prompt, Int32(prompt.utf8.count), &tokens, 4096, false, true)
        let budget = min(768, max(32, limit))
        guard count > 0, Int(count) + budget <= 4096 else { throw Failure.tooLong }
        var cfg = llama_context_default_params()
        cfg.n_ctx = 4096
        cfg.n_batch = 256
        cfg.n_threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cfg.n_threads_batch = cfg.n_threads
        guard let context = llama_init_from_model(model, cfg) else { throw Failure.load }
        defer { llama_free(context) }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw Failure.inference }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(96, 1.12, 0, 0))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(30))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(temperature))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        try tokens.withUnsafeMutableBufferPointer { batch in
            guard let base = batch.baseAddress else { throw Failure.inference }
            for start in stride(from: 0, to: Int(count), by: 256) {
                try Task.checkCancellation()
                let length = Int32(min(256, Int(count) - start))
                guard llama_decode(context, llama_batch_get_one(base.advanced(by: start), length)) == 0 else {
                    throw Failure.inference
                }
            }
        }
        var bytes = [UInt8]()
        var generated = [llama_token]()
        var last = Date.distantPast
        for _ in 0..<budget {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            generated.append(token)
            if generated.count >= 48, generated.suffix(24).elementsEqual(generated.dropLast(24).suffix(24)) { break }
            var piece = [CChar](repeating: 0, count: 1024)
            let length = llama_token_to_piece(vocab, token, &piece, 1024, 0, false)
            guard length >= 0 else { throw Failure.inference }
            bytes.append(contentsOf: piece.prefix(Int(length)).map { UInt8(bitPattern: $0) })
            if Date().timeIntervalSince(last) > 0.12, let text = String(bytes: bytes, encoding: .utf8) {
                update(text)
                last = Date()
            }
            let status = withUnsafeMutablePointer(to: &token) { pointer in
                llama_decode(context, llama_batch_get_one(pointer, 1))
            }
            guard status == 0 else { throw Failure.inference }
        }
        let result = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw Failure.empty }
        return result
    }
}
