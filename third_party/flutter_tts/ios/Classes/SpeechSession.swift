import Dispatch

// 每次送出的物件代表一次朗讀或存檔。同一段文字重播時仍是不同請求。
final class SpeechSession {
  typealias Reply = (Any?) -> Void
  private var current: AnyObject?
  private var saving = false
  private let files = DispatchQueue(label: "flutter_tts.files")
  private var writer: AnyObject?
  private var wroteAudio = false
  private var close: (() -> Void)?
  private var replies: [Reply] = []

  func begin(_ sentence: AnyObject, waiting reply: Reply?, closeFile: (() -> Void)? = nil) {
    stop()
    current = sentence
    saving = closeFile != nil
    if let closeFile = closeFile {
      files.async {
        self.writer = sentence
        self.close = closeFile
      }
    }
    if let reply = reply { replies.append(reply) }
  }

  func accepts(_ sentence: AnyObject) -> Bool {
    return current === sentence
  }

  // 繼續朗讀不會建立新句，原本的等待者也要收到結果。
  func resume(_ reply: @escaping Reply, play: () -> Bool) {
    guard let sentence = current else { reply(0); return }
    replies.append(reply)
    if !play() && accepts(sentence) { replies.removeLast()(0) }
  }

  // 音訊緩衝在背景送達。換檔、寫入與關檔依序處理，不讓舊句再開啟同名檔案。
  // nil 代表還在寫或已過期，只有最後一塊或錯誤能交回結果。
  func write(_ sentence: AnyObject, buffer: () throws -> Bool) -> Bool? {
    return files.sync {
      guard writer === sentence else { return nil }
      do {
        if try !buffer() {
          wroteAudio = true
          return nil
        }
        let success = wroteAudio
        closeWriter()
        return success
      } catch {
        closeWriter()
        return false
      }
    }
  }

  private func closeWriter() {
    writer = nil
    wroteAudio = false
    close?()
    close = nil
  }

  func stop() {
    settle(0)
  }

  @discardableResult
  func finish(_ sentence: AnyObject, success: Bool, file: Bool = false) -> Bool {
    guard accepts(sentence), !success || file == saving else { return false }
    settle(success ? 1 : 0)
    return true
  }

  private func settle(_ result: Int) {
    if saving { files.async { self.closeWriter() } }
    saving = false
    current = nil
    let callbacks = replies
    replies.removeAll()
    for reply in callbacks { reply(result) }
  }
}
