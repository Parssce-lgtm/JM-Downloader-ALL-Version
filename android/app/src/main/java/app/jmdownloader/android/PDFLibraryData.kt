package app.jmdownloader.android

import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.AtomicFile
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class LocalPDF(val file: File, val title: String, val id: String, val tags: List<String>,
    val pages: Int, val bytes: Long, val date: Long, val platform: Platform = Platform.JM,val coverIndex:Int=0) {
    val key get() = file.name
    val markKey get() = if (id.isEmpty()) "file:$key" else comic().key
    fun comic() = Comic(id, title, platform, tags = tags, verified = tags.isNotEmpty())
}

internal fun pdfIdentity(filename: String, subject: String): Pair<Platform, String>? {
    val jm = Regex("""(?i)(?:jmcomic|jm)[- _:]*([0-9]{1,20})(?![0-9])""")
    val pica = Regex("""(?i)(?:picacg|pica)[- _:]*([a-f0-9]{24})(?![a-f0-9])""")
    fun labelled(value: String): Pair<Platform, String>? {
        pica.matchEntire(value)?.let { return Platform.PICA to it.groupValues[1].lowercase() }
        jm.matchEntire(value)?.let { return Platform.JM to it.groupValues[1] }
        return null
    }
    labelled(subject.trim())?.let { return it }
    val name = filename.substringBeforeLast('.').replace('［', '[').replace('］', ']')
    val bracket = Regex("""\[([^\[\]]+)\](?:\s+(?:\d+|\(\d+\)))?$""").find(name)?.groupValues?.get(1)?.trim()
    if (bracket != null) {
        labelled(bracket)?.let { return it }
        if (bracket.matches(Regex("[a-fA-F0-9]{24}")) && bracket.any(Char::isLetter)) return Platform.PICA to bracket.lowercase()
        if (bracket.matches(Regex("[0-9]{1,20}"))) return Platform.JM to bracket
    }
    pica.matchAt(name, 0)?.let { return Platform.PICA to it.groupValues[1].lowercase() }
    jm.matchAt(name, 0)?.let { return Platform.JM to it.groupValues[1] }
    // Older Android imports accepted a platform-labelled ID inside a longer filename or subject.
    for (value in listOf(subject, name)) {
        val picaMatch = pica.find(value)
        val jmMatch = jm.find(value)
        if (picaMatch != null && (jmMatch == null || picaMatch.range.first < jmMatch.range.first))
            return Platform.PICA to picaMatch.groupValues[1].lowercase()
        if (jmMatch != null) return Platform.JM to jmMatch.groupValues[1]
    }
    return null
}

// Persist file metadata by path, modification time and size; toggling categories performs no file I/O.
@Synchronized
fun localPDFs(store: AppStore): List<LocalPDF> {
    val cache = AtomicFile(File(store.context.filesDir, "pdf-metadata.json"))
    val previous = runCatching { JSONObject(cache.openRead().bufferedReader().use { it.readText() }) }.getOrDefault(JSONObject())
    val updated = JSONObject()
    val root = store.pdfRoot.canonicalFile
    val result = root.listFiles().orEmpty().filter {
        it.isFile && it.extension.equals("pdf", true) && it.canonicalFile.parentFile == root
    }.mapNotNull { file ->
        try {
            val entry = previous.optJSONObject(file.name)
            val job = store.state.value.jobs.firstOrNull { it.output == file.path }
            val pdf = if (entry != null && entry.optInt("format") == 2 && entry.optLong("bytes") == file.length() && entry.optLong("date") == file.lastModified()) {
                LocalPDF(file, entry.getString("title"), entry.getString("id"), entry.strings("tags"),
                    entry.getInt("pages"), file.length(), file.lastModified(), Platform.valueOf(entry.optString("platform", "JM")))
            } else {
                val count = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd -> PdfRenderer(fd).use { it.pageCount } }
                PDDocument.load(file, MemoryUsageSetting.setupTempFileOnly()).use { document ->
                    val info = document.documentInformation
                    val identity = job?.comic?.let { it.platform to it.id } ?: pdfIdentity(file.name, info.subject.orEmpty())
                    LocalPDF(file, info.title?.takeIf(String::isNotBlank) ?: job?.comic?.title ?: file.nameWithoutExtension,
                        identity?.second.orEmpty(),
                        (job?.comic?.tags.orEmpty() + info.keywords.orEmpty().split(',', '，', ';', '、', '\n')
                            .map(String::trim).filter(String::isNotEmpty)).distinct(),
                        count, file.length(), file.lastModified(), identity?.first ?: Platform.JM)
                }
            }
            updated.put(file.name, JSONObject().put("format", 2).put("title", pdf.title).put("id", pdf.id).put("tags", JSONArray(pdf.tags))
                .put("pages", pdf.pages).put("bytes", pdf.bytes).put("date", pdf.date).put("platform", pdf.platform.name))
            pdf
        } catch (_: Exception) { null }
    }
    val stream = cache.startWrite()
    try { stream.write(updated.toString().toByteArray()); cache.finishWrite(stream) }
    catch (error: Exception) { cache.failWrite(stream); throw error }
    return result
}

fun localMatches(pdf: LocalPDF, query: String): Boolean {
    if (query.isBlank()) return true
    return when (val parsed = Query.parse(query)) {
        is Query.Tags -> parsed.values.all { tag -> pdf.tags.any { TextMatch.normalize(it) == TextMatch.normalize(tag) } }
        is Query.Text -> {
            val normalized = TextMatch.normalize(parsed.value)
            normalized.removePrefix("jm").trim() == pdf.id.lowercase() || TextMatch.normalize(pdf.title).contains(normalized)
        }
    }
}

data class PDFCategory(val id: String, val name: String, val files: List<LocalPDF>, val favorite: Boolean = false)

internal fun markedPDFKeys(files: List<LocalPDF>, stored: Set<String>): Set<String> =
    stored + files.filter { it.key in stored }.map { it.markKey }

fun pdfCategories(files: List<LocalPDF>, favorites: Set<String>): List<PDFCategory> {
    val marked = markedPDFKeys(files, favorites)
    val unique = files.distinctBy { it.markKey }
    val labels = mutableMapOf<String, String>()
    val candidates = mutableMapOf<String, MutableList<LocalPDF>>()
    val generic = setOf("汉化", "中文", "中国翻译", "日文", "英文", "完结", "连载", "无标签", "无", "其他", "未分类", "收藏",
        "汉化组", "中国语", "翻译", "chinese", "digital", "dl版", "无修正")
    val event = Regex("""(?:c|comiket|comic\s*market|comic1|コミケ)[\s☆★._-]*\d+[a-z]?""")
    for (pdf in unique.filterNot { it.markKey in marked }) {
        for (tag in pdf.tags.sorted().distinctBy(TextMatch::normalize)) {
            val key = TextMatch.normalize(tag)
            if (key.none(Char::isLetter) || key in generic || event.matches(key)) continue
            labels.putIfAbsent(key, tag.trim())
            candidates.getOrPut(key) { mutableListOf() }.add(pdf)
        }
    }
    val assigned = marked.toMutableSet()
    return buildList {
        add(PDFCategory("favorites", "置顶", unique.filter { it.markKey in marked }, true))
        for (key in candidates.keys.sortedWith(compareByDescending<String> { candidates.getValue(it).size }.thenBy { it })) {
            val members = candidates.getValue(key).filter { assigned.add(it.markKey) }
            if (members.isNotEmpty()) add(PDFCategory("tag:$key", labels.getValue(key), members))
        }
        val others = unique.filterNot { it.markKey in assigned }
        if (others.isNotEmpty()) add(PDFCategory("other", "未分类", others))
    }
}

internal fun AppStore.setPDFMarked(chosen: List<LocalPDF>, files: List<LocalPDF>, marked: Boolean) {
    val identities = chosen.mapTo(mutableSetOf()) { it.markKey }
    val filenames = files.filter { it.markKey in identities }.mapTo(mutableSetOf()) { it.key }
    change { state ->
        val favorites = state.favoritePDFs - filenames
        state.copy(pinnedPDFs = state.pinnedPDFs - filenames,
            favoritePDFs = if (marked) favorites + identities else favorites - identities)
    }
    persist()
}
