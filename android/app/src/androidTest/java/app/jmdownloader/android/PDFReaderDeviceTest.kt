package app.jmdownloader.android

import android.graphics.pdf.PdfDocument
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

class PDFReaderDeviceTest {
    @get:Rule val compose = createComposeRule()

    @Test fun mixedPageSizesStayContiguousAndOnlyHeaderDragDismisses() {
        val file = File.createTempFile("reader-layout-", ".pdf", InstrumentationRegistry.getInstrumentation().targetContext.cacheDir)
        try {
            val document = PdfDocument()
            try {
                listOf(150, 100, 350, 500).forEachIndexed { index, height ->
                    val page = document.startPage(PdfDocument.PageInfo.Builder(500, height, index + 1).create())
                    document.finishPage(page)
                }
                file.outputStream().use { document.writeTo(it) }
            } finally { document.close() }
            val dismissals = AtomicInteger()
            val pdf = LocalPDF(file, "阅读测试", "", emptyList(), 4, file.length(), file.lastModified())
            compose.setContent { MaterialTheme { PDFReaderPages(pdf, Modifier.fillMaxSize()) { dismissals.incrementAndGet() } } }
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("pdfReaderPage-1").fetchSemanticsNodes().isNotEmpty() }
            val first = compose.onNodeWithTag("pdfReaderPage-0").fetchSemanticsNode().boundsInRoot
            val second = compose.onNodeWithTag("pdfReaderPage-1").fetchSemanticsNode().boundsInRoot
            assertEquals(first.width * 0.3f, first.height, 1f)
            assertEquals(first.bottom, second.top, 1f)
            assertEquals(second.width * 0.2f, second.height, 1f)
            compose.onNodeWithTag("pdfDismissArea").assertHeightIsEqualTo(44.dp)
            val reader = compose.onNodeWithTag("pdfContinuousReader")
            reader.performTouchInput { swipe(Offset(centerX, 50.dp.toPx()), Offset(centerX, 130.dp.toPx())) }
            reader.performTouchInput { swipe(Offset(centerX, 20.dp.toPx()), Offset(centerX, 58.dp.toPx())) }
            reader.performTouchInput { swipe(Offset(centerX, 20.dp.toPx()), Offset(centerX + 70.dp.toPx(), 84.dp.toPx())) }
            compose.runOnIdle { assertEquals(0, dismissals.get()) }
            reader.performTouchInput { swipe(Offset(centerX, 20.dp.toPx()), Offset(centerX, 96.dp.toPx())) }
            compose.runOnIdle { assertEquals(1, dismissals.get()) }
        } finally { file.delete() }
    }
}
