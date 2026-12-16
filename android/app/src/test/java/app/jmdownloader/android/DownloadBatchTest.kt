package app.jmdownloader.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DownloadBatchTest {
    private val pages = List(10) { Page("page-$it", "1", "$it.jpg") }
    private val first = DownloadTask(id = "first", owner = "jm", comic = Comic("1", "第一部", cover = "cover-1"),
        phase = Phase.DOWNLOADING, pages = pages, done = (0..4).toSet(), created = 5)
    private val second = first.copy(id = "second", comic = Comic("2", "第二部"), phase = Phase.EXPORTING,
        done = pages.indices.toSet(), rendered = 5, created = 1)
    private val ids = setOf(first.id, second.id)

    @Test fun focusFollowsStartOrderAndPercentIncludesAllMembers() {
        val batch = DownloadBatch(ids)
        batch.started(first.id)
        batch.started(second.id)
        val savedHistory = second.copy(id = "previous", phase = Phase.COMPLETED, output = "old.pdf")
        val notice = batch.notice(listOf(second, savedHistory, first), ids)!!
        assertEquals("第一部", notice.title)
        assertEquals("cover-1", notice.cover)
        assertEquals(59, notice.percent)
        val next = batch.notice(listOf(first.copy(phase = Phase.COMPLETED, output = "1.pdf"), second), setOf(second.id))!!
        assertEquals("第二部", next.title)
        assertEquals(Phase.EXPORTING, next.phase)
        assertEquals(92, next.percent)
    }

    @Test fun finalPageRendersAt99ThenOnlyASavedBatchReaches100() {
        val batch = DownloadBatch(setOf(second.id))
        val rendered = second.copy(rendered = 10)
        assertEquals(99, batch.notice(listOf(rendered), setOf(second.id))!!.percent)
        val saved = rendered.copy(phase = Phase.COMPLETED, output = "saved.pdf")
        assertEquals(DownloadNotice("下载完成", phase = Phase.COMPLETED, percent = 100, total = 1),
            batch.notice(listOf(saved), emptySet()))
        assertNull(batch.notice(listOf(saved.copy(output = "")), emptySet()))
        assertNull(batch.notice(listOf(saved.copy(phase = Phase.FAILED)), emptySet()))
        assertNull(batch.notice(listOf(saved.copy(phase = Phase.PAUSED)), emptySet()))
        batch.include(listOf(first.id))
        assertNull(batch.notice(listOf(saved), emptySet()))
    }
}
