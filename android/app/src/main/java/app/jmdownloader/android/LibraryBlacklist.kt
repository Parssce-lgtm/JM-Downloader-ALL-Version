package app.jmdownloader.android

fun LocalPDF.asBlacklistComic(): Comic = comic().let { if (id.isBlank()) it.copy(id = "file:$key") else it }

val Library.blacklistedKeys: Set<String> get() = excluded.mapTo(mutableSetOf()) { it.key } + hidden + disliked
fun AppState.blacklistedKeys(owner: String): Set<String> =
    libraries[owner]?.blacklistedKeys.orEmpty() + pdfBlacklist.values.map { it.key }

val AppState.blacklistedKeys: Set<String> get() = blacklistedKeys(owner)

internal fun AppState.blacklistEntries(): List<Comic> {
    val lib = library
    val recorded = (lib?.excluded.orEmpty() + pdfBlacklist.values).associateByTo(linkedMapOf()) { it.key }
    val missing = (lib?.hidden.orEmpty() + lib?.disliked.orEmpty()) - recorded.keys
    val known = (lib?.favorites.orEmpty() + lib?.recommendations.orEmpty() + visibleJobs.map { it.comic }).associateBy { it.key }
    for (key in missing.sorted()) {
        val platform = Platform.entries.find { it.name == key.substringBefore(':') } ?: continue
        recorded[key] = known[key] ?: Comic(key.substringAfter(':'), "已加入黑名单的漫画", platform)
    }
    return recorded.values.toList()
}
