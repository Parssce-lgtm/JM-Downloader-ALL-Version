package app.jmdownloader.android

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import okio.FileSystem
import okio.Path.Companion.toOkioPath
import org.json.JSONArray
import org.json.JSONObject

internal class ComicSearchCache(private val directory: File) {
    data class Entry(val id: String, val label: String, val bytes: Long)
    private val mutableChanges = kotlinx.coroutines.flow.MutableStateFlow(0L)
    val changes: kotlinx.coroutines.flow.StateFlow<Long> get() = mutableChanges
    @Volatile var revision = 0L
        private set

    private fun file(owner: String, query: Query): File {
        val terms = when (query) {
            is Query.Text -> listOf("text", TextMatch.normalize(query.value))
            is Query.Tags -> listOf("tags") + query.values.map(TextMatch::normalize).distinct().sorted()
        }
        val id = ProtocolCrypto.digest("SHA-256", JSONArray(listOf(owner) + terms).toString().toByteArray())
        return File(directory, "$id.json")
    }

    @Synchronized fun load(owner: String, query: Query, label: String): SearchState? {
        val file = file(owner, query)
        if (!file.isFile) return null
        return runCatching {
            val data = JSONObject(file.readText())
            val page = data.getInt("page")
            require(page > 0)
            SearchState(label, data.getJSONArray("comics").objects().map(::readComic), page,
                data.getBoolean("more"), emptyBatches = data.optInt("emptyBatches"))
        }.getOrNull()
    }

    @Synchronized fun save(owner: String, query: Query, state: SearchState, expectedRevision: Long) {
        if (expectedRevision != revision) return
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("无法创建搜索缓存目录")
        val target = file(owner, query)
        val temporary = File(directory, target.name + ".tmp")
        val data = JSONObject().put("label", state.query.trim()).put("page", state.page)
            .put("more", state.more).put("emptyBatches", state.emptyBatches)
            .put("comics", JSONArray(state.results.map(::comicJson)))
        try {
            FileOutputStream(temporary).use { stream ->
                stream.write(data.toString().toByteArray())
                stream.fd.sync()
            }
            FileSystem.SYSTEM.atomicMove(temporary.toOkioPath(), target.toOkioPath())
            mutableChanges.value++
        } finally { temporary.delete() }
    }

    @Synchronized fun entries(): List<Entry> = directory.listFiles().orEmpty()
        .filter { it.extension == "json" }.mapNotNull { file ->
            runCatching { Entry(file.nameWithoutExtension, JSONObject(file.readText()).getString("label"), file.length()) }.getOrNull()
        }.sortedWith(compareBy<Entry> { it.label }.thenBy { it.id })

    @Synchronized fun remove(id: String) {
        require(id.matches(Regex("[a-f0-9]{64}")))
        val target = File(directory, "$id.json")
        if (target.exists() && !target.delete()) throw IOException("无法删除搜索缓存")
        revision++
        mutableChanges.value++
    }
}
