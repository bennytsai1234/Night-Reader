final class Sentence {
  let text = "同一句"
}

let session = SpeechSession()
let first = Sentence()
let second = Sentence()
var replies: [Int] = []
func record(_ result: Any?) { replies.append(result as! Int) }

session.begin(first, waiting: record)
session.begin(second, waiting: record)
precondition(replies == [0])
precondition(!session.accepts(first) && session.accepts(second))
precondition(!session.finish(first, success: true))
precondition(!session.finish(first, success: false))
precondition(replies == [0])
session.resume(record) { true }
precondition(session.finish(second, success: true))
precondition(!session.finish(second, success: true))
precondition(replies == [0, 1, 1])

session.begin(first, waiting: record)
session.stop()
session.stop()
precondition(!session.accepts(first))
precondition(!session.finish(first, success: true))
session.begin(second, waiting: record)
precondition(session.finish(second, success: false))
session.begin(first, waiting: nil)
precondition(session.finish(first, success: true))
precondition(replies == [0, 1, 1, 0, 0])
print("SpeechSession passed")

session.begin(first, waiting: record)
session.resume(record) { session.finish(first, success: true) }
precondition(Array(replies.suffix(2)) == [1, 1])

enum Failure: Error { case write }
var closed = 0
session.begin(first, waiting: record, closeFile: { closed += 1 })
session.begin(second, waiting: record, closeFile: { closed += 1 })
precondition(session.write(first) { fatalError("stale write") } == nil)
precondition(closed == 1)
precondition(!session.finish(second, success: true))
precondition(session.write(second) { throw Failure.write } == false)
precondition(closed == 2)
precondition(session.write(second) { fatalError("already failed") } == nil)
precondition(session.finish(second, success: false, file: true))
precondition(Array(replies.suffix(2)) == [0, 0])

session.begin(first, waiting: record, closeFile: { closed += 1 })
precondition(session.write(first) { false } == nil)
precondition(session.write(first) { true } == true)
precondition(closed == 3)
precondition(session.finish(first, success: true, file: true))
precondition(replies.last == 1)
print("File callbacks passed")

session.begin(first, waiting: record)
session.resume(record) { false }
precondition(replies.last == 0 && session.accepts(first))
precondition(session.finish(first, success: true))
precondition(Array(replies.suffix(2)) == [0, 1])

session.begin(first, waiting: record, closeFile: { closed += 1 })
session.stop()
precondition(session.write(first) { fatalError("stopped write") } == nil)
precondition(closed == 4 && replies.last == 0)
print("Cancellation passed")

session.begin(first, waiting: record, closeFile: { closed += 1 })
precondition(session.write(first) { true } == false)
precondition(session.finish(first, success: false, file: true))
precondition(closed == 5 && replies.last == 0)
print("Empty audio rejected")
