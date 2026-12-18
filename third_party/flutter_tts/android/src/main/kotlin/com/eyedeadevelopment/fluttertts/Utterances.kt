package com.eyedeadevelopment.fluttertts

// 只在朗讀工作執行緒讀寫。排隊的句子各自保留文字，暫停只保留正在念的那句。
internal class Utterances {
    private class Sentence(val original: String, val text: String, val resumed: Boolean) {
        var offset = 0
    }

    private val pending = linkedMapOf<String, Sentence>()
    private var paused: Sentence? = null
    private var active: String? = null
    private var latest: String? = null

    operator fun get(id: String): String? = pending[id]?.text

    fun submit(id: String, original: String, append: Boolean, send: (String) -> Boolean): Boolean {
        val previous = paused?.takeIf { it.original == original }
        val text = previous?.let { it.text.substring(it.offset) } ?: original
        // 進度事件在同一條工作執行緒排隊，等送出回來才處理。
        if (!send(text)) return false
        if (!append) clear()
        paused = null
        pending[id] = Sentence(original, text, previous != null)
        latest = id
        return true
    }

    fun start(id: String): Boolean? {
        val sentence = pending[id] ?: return null
        active = id
        return sentence.resumed
    }

    fun progress(id: String, start: Int, end: Int): Boolean {
        val sentence = pending[id] ?: return false
        if (start < 0 || end < start || end > sentence.text.length) return false
        active = id
        sentence.offset = start
        return true
    }

    // 每句結束都釋放文字，只有最後送出的那句可通知 Dart 並放掉焦點。
    fun finish(id: String): Boolean {
        if (pending.remove(id) == null) return false
        if (active == id) active = null
        if (latest != id) return false
        flushQueue()
        return true
    }

    fun clear(pause: Boolean = false): Boolean {
        val newlyPaused = pause && pending.isNotEmpty()
        paused = if (pause) pending[active] ?: pending.values.firstOrNull() ?: paused else null
        flushQueue()
        return newlyPaused
    }

    // 靜音先清空引擎的佇列時，仍需保留暫停位置供下一句續讀。
    fun flushQueue() {
        pending.clear()
        active = null
        latest = null
    }
}
