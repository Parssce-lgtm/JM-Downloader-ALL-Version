package app.jmdownloader.android

import org.json.JSONArray
import org.json.JSONObject

// Swift Codable encodes Date as seconds since 2001-01-01, and page indexes start at zero.
data class PortableVisit(val page: Int?, val date: Double, val notes: Map<Int, String>, val monthlySeconds: Map<String,Long> = emptyMap()) {
    fun json() = JSONObject().apply {
        if (page != null) put("visit", JSONObject().put("page", page).put("date", date))
        if(monthlySeconds.isNotEmpty())put("monthlySeconds",JSONObject(monthlySeconds))
        put("bookmarks", JSONObject().apply { notes.forEach { (k,v) -> put(k.toString(), v) } })
    }
}

data class TransferExtras(
    val authors: Map<String, Set<String>> = emptyMap(),
    val collections: Map<String, Set<String>> = emptyMap(),
    val reading: Map<String, PortableVisit> = emptyMap(),
    val rememberPage: Boolean = false
) {
    fun json() = JSONObject().put("authors", JSONObject(authors.mapValues { JSONArray(it.value) }))
        .put("collections", JSONObject(collections.mapValues { JSONArray(it.value) }))
        .put("reading", JSONObject(reading.mapValues { it.value.json() })).put("rememberPage", rememberPage)

    // A renamed file can still carry its original platform ID. Index once per snapshot.
    internal val byComic by lazy {
        val names=mutableMapOf<Pair<Platform,String>,String>()
        for((name,entry) in reading) {
            val identity=pdfIdentity(name,"") ?: continue
            val previous=names[identity]
            if(previous==null || reading.getValue(previous).date<entry.date)names[identity]=name
        }
        names
    }
    fun initial(pdf: LocalPDF): Int {
        if (!rememberPage) return 0
        val row=visit(pdf)
        return (row?.page ?: 0).coerceIn(0, (pdf.pages-1).coerceAtLeast(0))
    }

    fun visited(key: String, page: Int, seconds:Long=0): TransferExtras {
        val old=reading[key]
        val month=java.time.YearMonth.now().toString()
        val times=old?.monthlySeconds.orEmpty()
        val updated=if(seconds<=0)times else times+(month to ((times[month]?:0L)+seconds.coerceAtMost(86400)).coerceAtMost(31L*86400))
        val current = PortableVisit(page, System.currentTimeMillis() / 1000.0 - 978307200, old?.notes.orEmpty(),updated)
        return copy(reading = reading + (key to current))
    }

    companion object {
        fun parse(o: JSONObject): TransferExtras {
            val rows = o.getJSONObject("reading")
            val reading = rows.keys().asSequence().associateWith { name ->
                require(name.endsWith(".pdf", true) && '/' !in name && '\\' !in name)
                val entry = rows.getJSONObject(name)
                val visit = entry.optJSONObject("visit")
                val notes = entry.getJSONObject("bookmarks")
                val page = visit?.getInt("page")
                require(page == null || page >= 0)
                val times=entry.optJSONObject("monthlySeconds")?:JSONObject()
                PortableVisit(page, visit?.getDouble("date") ?: 0.0, notes.keys().asSequence().associate {
                    it.toInt().also { index -> require(index >= 0) } to (notes.get(it) as String)
                }, times.keys().asSequence().associateWith { month->times.getLong(month).coerceIn(0,31L*86400) })
            }
            fun sets(field: String): Map<String, Set<String>> {
                val objects = o.optJSONObject(field) ?: return emptyMap()
                return objects.keys().asSequence().associateWith { objects.getJSONArray(it).strings().toSet() }
            }
            return TransferExtras(sets("authors"), sets("collections"), reading, o.optBoolean("rememberPage"))
        }
    }
}

object LibraryTransfer {
    const val limit = 16 * 1024 * 1024
    private fun Platform.wire() = if (this == Platform.JM) "jmcomic" else "picacg"
    private fun convert(key: String, toWire: Boolean): String {
        val platform = when (key.substringBefore(':')) {
            "JM", "jmcomic" -> Platform.JM
            "PICA", "picacg" -> Platform.PICA
            else -> return key
        }
        return (if (toWire) platform.wire() else platform.name) + ":" + key.substringAfter(':')
    }

    fun encode(state: AppState): String {
        val p = state.settings
        val options = JSONObject().put("brightness", p.brightness).put("appearance", p.appearance)
            .put("thumbnails", p.thumbnails).put("categorized", p.pdfCategories)
            .put("tagBlacklist", p.tagBlacklist).put("titleBlacklist", p.titleBlacklist)
            .put("language", p.language).put("rememberPage", state.transfer.rememberPage)
            .put("concurrency", p.concurrency).put("hideCompleted", p.hideCompleted).put("hideDeleted", p.hideDeleted)
            .put("favoritesCategorized", p.favoritesCategorized).put("recommendationsCategorized", p.recommendationsCategorized)
        val hidden=state.shelf.privateKeys.flatMap { name->
            val identity=pdfIdentity(name,"")
            listOfNotNull(name,"file:$name",identity?.let{ it.first.name+":"+it.second })
        }.toSet()
        val safe=state.transfer.copy(authors=emptyMap(),reading=state.transfer.reading.filterKeys{it !in hidden && !it.startsWith("online-")},
            collections=state.transfer.collections.mapValues{(_,keys)->(keys-hidden).map{convert(it,true)}.toSet()})
        return safe.json().removeLocalFields().put("format", "JM-Library").put("version", 1)
            .put("platform", p.platform.wire()).put("options", options)
            .put("authors", JSONArray(state.transfer.authors[state.owner].orEmpty()))
            .put("blocked", JSONArray(state.blacklistedKeys.map { convert(it, true) }))
            .put("pinned", JSONArray((state.favoritePDFs + state.pinnedPDFs - hidden).map { key ->
                val pair = if (':' !in key) pdfIdentity(key, "") else null
                if (pair != null) pair.first.wire() + ":" + pair.second
                else if (':' !in key) "file:$key" else convert(key, true)
            }))
            .toString().also { require(it.toByteArray().size <= limit) }
    }

    private fun JSONObject.removeLocalFields() = apply { remove("authors"); remove("rememberPage") }

    fun merge(state: AppState, text: String, applyOptions:Boolean=true): AppState {
        require(text.toByteArray().size <= limit)
        val o = JSONObject(text)
        require(o.getString("format") == "JM-Library" && o.getInt("version") == 1) { "备份格式无效" }
        require(o.getString("platform") == state.settings.platform.wire()) { "请先切换到备份对应的平台" }
        val options = o.getJSONObject("options")
        val authors = o.getJSONArray("authors").strings().toSet()
        val blocked = o.getJSONArray("blocked").strings().map { convert(it, false) }
        val library = state.library
        require((authors.isEmpty() && blocked.isEmpty()) || library != null) { "请先登录对应账号" }
        val incoming = TransferExtras.parse(o)
        val old = state.transfer
        val reading = old.reading.toMutableMap()
        for ((key, value) in incoming.reading) {
            val current = reading[key]
            val latest = if (current?.page == null || (value.page != null && value.date > current.date)) value else current
            val times=current?.monthlySeconds.orEmpty().toMutableMap()
            value.monthlySeconds.forEach{(month,sec)->times[month]=maxOf(times[month]?:0L,sec)}
            reading[key] = latest.copy(notes = value.notes + current?.notes.orEmpty(),monthlySeconds=times)
        }
        val groups = old.collections.toMutableMap()
        incoming.collections.forEach { (k,v) -> groups[k] = groups[k].orEmpty() + v.map{convert(it,false)} }
        val settings = state.settings.copy(
            language=options.optString("language",state.settings.language),hideCompleted=options.optBoolean("hideCompleted"), hideDeleted=options.optBoolean("hideDeleted",true),
            brightness = options.getInt("brightness").also { require(it in 1..3) },
            concurrency = options.getInt("concurrency").also { require(it in 1..12) },
            thumbnails = options.getBoolean("thumbnails"), pdfCategories = options.getBoolean("categorized"),
            appearance = options.getString("appearance"), tagBlacklist = options.getString("tagBlacklist"),
            titleBlacklist = options.getString("titleBlacklist"), favoritesCategorized = options.getBoolean("favoritesCategorized"),
            recommendationsCategorized = options.getBoolean("recommendationsCategorized"))
        return state.copy(settings = if(applyOptions)settings else state.settings,
            favoritePDFs = state.favoritePDFs + o.getJSONArray("pinned").strings().map { convert(it, false) },
            libraries = if (library == null) state.libraries else state.libraries + (state.owner to library.copy(disliked = library.disliked + blocked)),
            transfer = TransferExtras(old.authors + (state.owner to (old.authors[state.owner].orEmpty() + authors)),
                groups, reading, if(applyOptions)options.getBoolean("rememberPage") else old.rememberPage))
    }
}
