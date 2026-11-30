package com.inkpage.reader

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.File
import java.util.Locale

/**
 * 本地漫畫的作品資料夾（ADR 0052）：使用者用系統的資料夾授權（Storage
 * Access Framework）選了一個資料夾，App 沒有儲存權限、讀不到它的路徑，
 * 這裡經 ContentResolver 把裡面的漫畫檔複製到 App 自己的資料夾，Dart 那邊
 * 再照一般檔案匯入。只複製兩層：作品資料夾裡的 CBZ／ZIP 與圖，以及每個
 * 子資料夾（一話）裡的圖（沒有副檔名的也算，照檔頭認）；更深的資料夾、
 * 其他檔案、隱藏檔都不複製。
 */
object ComicFolderCopy {
    private val archiveExtensions = setOf("cbz", "zip")
    private val imageExtensions = setOf(
        "jpg", "jpeg", "png", "webp", "gif", "bmp", "avif", "heif", "heic", "jxl",
    )

    /** 樹狀授權 [tree] 的資料夾名稱；拿不到或空白時用「本地漫畫」。 */
    fun nameOf(resolver: ContentResolver, tree: Uri): String {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
        resolver.query(uri, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val name = cursor.getString(0)
                    if (!name.isNullOrBlank()) return name
                }
            }
        return "本地漫畫"
    }

    /**
     * 把 [tree] 裡的漫畫檔複製到 [target]（不存在時建立），每複製完一個檔呼叫
     * [onProgress]（第幾個、共幾個）。
     */
    fun copy(
        resolver: ContentResolver,
        tree: Uri,
        target: File,
        onProgress: (Int, Int) -> Unit,
    ) {
        val files = mutableListOf<Pair<String, File>>()
        collect(resolver, tree, DocumentsContract.getTreeDocumentId(tree), target, 0, files)
        for ((index, entry) in files.withIndex()) {
            val (documentId, file) = entry
            file.parentFile?.mkdirs()
            val uri = DocumentsContract.buildDocumentUriUsingTree(tree, documentId)
            val partial = File(file.path + ".part")
            resolver.openInputStream(uri)?.use { input ->
                partial.outputStream().use { output -> input.copyTo(output) }
            } ?: throw IllegalStateException("讀不到 ${file.name}")
            if (!partial.renameTo(file)) throw IllegalStateException("存不進 ${file.name}")
            onProgress(index + 1, files.size)
        }
    }

    private fun collect(
        resolver: ContentResolver,
        tree: Uri,
        documentId: String,
        dir: File,
        depth: Int,
        out: MutableList<Pair<String, File>>,
    ) {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, documentId)
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
        )
        // 換掉符號後同名的兩個（例如「第1話:開場」與「第1話_開場」）各放各的，
        // 不然兩話的圖併進同一個資料夾、變成一話。
        val used = mutableSetOf<String>()
        resolver.query(children, columns, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getString(0)
                val name = cursor.getString(1) ?: continue
                val mime = cursor.getString(2)
                if (name.startsWith(".")) continue
                val isDir = mime == Document.MIME_TYPE_DIR
                val file = File(dir, uniqueName(safeName(name), isDir, used))
                if (isDir) {
                    if (depth == 0) collect(resolver, tree, id, file, depth + 1, out)
                    continue
                }
                val extension = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
                // 沒有副檔名的也複製：可能是圖，Dart 那邊照檔頭認（同 Mihon），
                // 不是圖的不會進漫畫。
                val wanted = extension in imageExtensions || extension.isEmpty() ||
                    (depth == 0 && extension in archiveExtensions)
                if (wanted) out.add(id to file)
            }
        }
    }

    /**
     * [name] 在同一層還沒用過就用它，用過了接「 (2)」「 (3)」：檔案接在副檔名
     * 前，資料夾（[isDir]）接在最後。
     */
    private fun uniqueName(name: String, isDir: Boolean, used: MutableSet<String>): String {
        val base = if (isDir) name else name.substringBeforeLast('.', name)
        val extension = name.substring(base.length)
        var candidate = name
        var copy = 2
        while (!used.add(candidate)) {
            candidate = "$base ($copy)$extension"
            copy++
        }
        return candidate
    }

    private fun safeName(name: String): String {
        val safe = name.replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001f\\u007f]"), "_")
        if (safe.isBlank() || safe == "." || safe == "..") return "_"
        return safe
    }
}
