package app.jmdownloader.android
import android.graphics.pdf.PdfDocument
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.Assert.*
import java.io.File

class UpgradeDeviceTest {
    @get:Rule val compose=createAndroidComposeRule<MainActivity>()
    @Test fun bookmarkJumpHistoryAndContinue() {
        val store=(compose.activity.application as JMApplication).store
        runBlocking { store.ready.await() }
        val original=store.state.value
        store.change{it.copy(settings=it.settings.copy(pdfCategories=false,thumbnails=false),transfer=TransferExtras())}
        val file=File(store.pdfRoot,"sample-"+java.util.UUID.randomUUID()+".pdf")
        try {
            val doc=PdfDocument()
            try {
                repeat(16){n->
                    val p=doc.startPage(PdfDocument.PageInfo.Builder(400,650,n+1).create())
                    p.canvas.drawColor(android.graphics.Color.rgb(48+n*9,83,123))
                    doc.finishPage(p)
                }
                file.outputStream().use{ doc.writeTo(it) }
            } finally {doc.close()}
            compose.onNodeWithText("PDF 预览").performClick()
            compose.waitUntil(10000){compose.onAllNodesWithText(file.nameWithoutExtension).fetchSemanticsNodes().isNotEmpty()}
            compose.onNodeWithText(file.nameWithoutExtension).performClick()
            compose.onNodeWithContentDescription("更多").performClick()
            compose.onNodeWithText("页数定位").performClick()
            compose.onNodeWithText("4 / 16").performClick()
            compose.waitForIdle()
            compose.onNodeWithContentDescription("更多").performClick()
            compose.onNodeWithText("书签").performClick()
            compose.onNodeWithText("添加书签").performClick()
            compose.onNodeWithContentDescription("返回").performClick()
            compose.waitUntil(5000){store.state.value.transfer.reading[file.name]?.page==3}
            assertTrue(store.state.value.transfer.reading[file.name]?.notes?.containsKey(3)==true)
            compose.onNodeWithText("继续阅读").performClick()
            compose.onNodeWithText("4 / 16").performClick()
            compose.onNode(hasText("4 / 16") and hasAnyAncestor(isDialog())).assertIsDisplayed()
            compose.onNodeWithContentDescription("返回").performClick()
            compose.onNodeWithContentDescription("标为已读").performClick()
            compose.waitUntil(5000){store.state.value.transfer.reading[file.name]?.page==15}
            compose.onNodeWithText("继续阅读").assertDoesNotExist()
        }finally{file.delete();store.change{it.copy(settings=original.settings,transfer=original.transfer)}}
    }
}

