import Foundation
#if canImport(Vision)
import Vision
import ImageIO

/// Reads on-screen text (credits) from frames with the text recognition of the Vision framework.
public enum CreditReader {
    /// All distinct text lines found in the frames. Runs on all cores.
    public static func lines(in frames: [URL]) async -> [String] {
        await read(frames).lines
    }

    /// The lines plus how many frames could not be read at all and the first error, for the timing report.
    public struct Result: Sendable {
        public var lines: [String]
        public var failedFrames: Int
        public var firstError: String?
    }

    public static func read(_ frames: [URL]) async -> Result {
        await Task.detached(priority: .userInitiated) {
            let box = Box()
            DispatchQueue.concurrentPerform(iterations: frames.count) { index in
                func recognize(_ makeHandler: () -> VNImageRequestHandler) -> ([String], Error?) {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = false
                    do { try makeHandler().perform([request]) } catch { return ([], error) }
                    let found = (request.results ?? []).compactMap { $0.topCandidates(1).first }
                        .filter { $0.confidence >= 0.4 }.map(\.string)
                    return (found, nil)
                }
                var (found, error) = recognize { VNImageRequestHandler(url: frames[index], options: [:]) }
                // The handler could not read the file itself: decode the image and hand Vision the pixels.
                if error != nil, let source = CGImageSourceCreateWithURL(frames[index] as CFURL, nil),
                   let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    (found, error) = recognize { VNImageRequestHandler(cgImage: image, options: [:]) }
                }
                box.lock.lock()
                box.lines.formUnion(found)
                if let error {
                    box.failed += 1
                    if box.firstError == nil { box.firstError = error.localizedDescription }
                }
                box.lock.unlock()
            }
            return Result(lines: box.lines.sorted(), failedFrames: box.failed, firstError: box.firstError)
        }.value
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var lines = Set<String>()
        var failed = 0
        var firstError: String?
    }
}
#endif
