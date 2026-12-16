package app.jmdownloader.android

internal val transferPhases = setOf(Phase.PREPARING, Phase.DOWNLOADING, Phase.EXPORTING)

internal data class DownloadNotice(
    val title: String = "准备下载",
    val cover: String = "",
    val phase: Phase = Phase.QUEUED,
    val percent: Int = 0,
    val total: Int = 0,
)

internal class DownloadBatch(previous: Set<String> = emptySet()) {
    private val members = previous.toMutableSet()
    private val startOrder = mutableMapOf<String, Long>()
    private var nextOrder = 0L

    fun include(ids: Collection<String>) = members.addAll(ids)
    fun ids() = members.toSet()
    fun started(id: String) { startOrder[id] = nextOrder++ }

    fun notice(jobs: List<DownloadTask>, eligible: Set<String>): DownloadNotice? {
        if (members.isEmpty()) return null
        val batch = jobs.filter { it.id in members }
        val candidates = batch.filter { it.id in eligible }
        val focus = candidates.filter { it.phase in transferPhases }
            .minByOrNull { startOrder[it.id] ?: Long.MAX_VALUE }
            ?: candidates.filter { it.phase == Phase.QUEUED }.minByOrNull { it.created }
        if (focus == null) {
            val saved = batch.size == members.size && batch.all { it.phase == Phase.COMPLETED && it.output.isNotBlank() }
            return if (saved) DownloadNotice("下载完成", phase = Phase.COMPLETED, percent = 100, total = members.size) else null
        }

        val units = batch.sumOf { task ->
            val count = task.pages.size
            when {
                task.phase == Phase.COMPLETED && task.output.isNotBlank() -> 1000L
                count == 0 -> 0L
                else -> 700L * task.done.size.coerceIn(0, count) / count +
                    299L * task.rendered.coerceIn(0, count) / count
            }
        }
        val percent = (units / (members.size * 10L)).toInt().coerceIn(0, 99)
        return DownloadNotice(focus.comic.title, focus.comic.cover, focus.phase, percent, members.size)
    }
}
