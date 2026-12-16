package app.jmdownloader.android

import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.abs

private inline fun <T> File.withPdf(block: (PdfRenderer) -> T): T =
    ParcelFileDescriptor.open(this, ParcelFileDescriptor.MODE_READ_ONLY).use { fd -> PdfRenderer(fd).use(block) }

@Composable
internal fun PDFReaderPages(pdf: LocalPDF, modifier: Modifier, initialPage: Int = 0,
    onRead: (Int) -> Unit = {}, onDismiss: () -> Unit) {
    val scroll = rememberLazyListState(initialFirstVisibleItemIndex = initialPage)
    val save by rememberUpdatedState(onRead)
    DisposableEffect(pdf.key) {
        onDispose {
            val layout = scroll.layoutInfo
            layout.visibleItemsInfo.maxByOrNull {
                minOf(it.offset + it.size, layout.viewportEndOffset) - maxOf(it.offset, layout.viewportStartOffset)
            }?.let { save(it.index) }
        }
    }
    var ratios by remember(pdf.file, pdf.date) { mutableStateOf<List<Float>>(emptyList()) }
    var failure by remember(pdf.file, pdf.date) { mutableStateOf<String?>(null) }
    val dismiss by rememberUpdatedState(onDismiss)
    LaunchedEffect(pdf.file, pdf.date) {
        try {
            ratios = withContext(Dispatchers.IO) {
                pdf.file.withPdf { document ->
                    require(document.pageCount > 0) { "PDF 没有可读取的页面。" }
                    List(document.pageCount) { index ->
                        currentCoroutineContext().ensureActive()
                        document.openPage(index).use { page ->
                            require(page.width > 0 && page.height > 0) { "PDF 页面尺寸无效。" }
                            page.height.toFloat() / page.width
                        }
                    }
                }
            }
        } catch (error: CancellationException) { throw error }
        catch (error: Exception) { failure = error.message ?: "PDF 无法读取。" }
    }
    BoxWithConstraints(modifier, contentAlignment = Alignment.TopCenter) {
        val pageWidth = maxWidth
        when {
            failure != null -> Text(tr(failure.orEmpty()), Modifier.align(Alignment.Center))
            ratios.isEmpty() -> CircularProgressIndicator(Modifier.align(Alignment.Center))
            else -> LazyColumn(Modifier.fillMaxSize().libraryTopFade(24.dp).testTag("pdfContinuousReader"), state = scroll) {
                items(ratios.size) { index ->
                    PDFPageImage(pdf.file, index,
                        Modifier.fillMaxWidth().height(pageWidth * ratios[index]).background(Color.White).testTag("pdfReaderPage-$index"),
                        1200, ContentScale.FillBounds)
                }
            }
        }
        DismissStrip { dismiss() }
    }
}

@Composable internal fun DismissStrip(onBack:()->Unit) {
    val dismiss by rememberUpdatedState(onBack)
    Box(Modifier.fillMaxWidth().height(44.dp).testTag("pdfDismissArea").pointerInput(Unit) {
        val threshold = 52.dp.toPx()
        awaitEachGesture {
            val down = awaitFirstDown()
            var single = true
            do {
                val event = awaitPointerEvent()
                if (event.changes.size != 1) single = false
                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                val delta = change.position - down.position
                if (!change.pressed && single && delta.y > threshold && delta.y > abs(delta.x) * 1.5f) {
                    change.consume()
                    dismiss()
                }
            } while (change.pressed)
        }
    })
}

@Composable internal fun PDFBook(store: AppStore, pdf:LocalPDF, start:Int, onBack:()->Unit) {
    Dialog(onDismissRequest=onBack, properties=DialogProperties(usePlatformDefaultWidth=false,decorFitsSystemWindows=false)) {
        val readerState by store.state.collectAsState()
        val transfer=readerState.transfer
        val key=remember(pdf.key){transfer.recordKey(pdf)}
        BookReader(store,key,pdf.title,pdf.pages.coerceAtLeast(1),start,onBack) { n,mod,fit,prefs ->
            PDFPageImage(pdf.file,n,mod, if(fit) 1600 else 1200, ContentScale.Fit,prefs,fit)
        }
    }
}

@Composable
fun PDFPageImage(file: File, index: Int, modifier: Modifier = Modifier, width: Int = 1200,
    contentScale: ContentScale = ContentScale.Fit,prefs:ReaderPrefs?=null,fit:Boolean=false) {
    var bitmap by remember(file, index, width, prefs?.trim, prefs?.enhance) { mutableStateOf<Bitmap?>(null) }
    var failed by remember(file, index, width, prefs?.trim, prefs?.enhance) { mutableStateOf(false) }
    LaunchedEffect(file, index, width, prefs?.trim, prefs?.enhance) {
        try {
            bitmap = withContext(Dispatchers.IO) {
                file.withPdf { document ->
                    document.openPage(index).use { page ->
                        val ratio = page.height.toDouble() / page.width
                        require(ratio.isFinite() && ratio > 0)
                        val w = minOf(width, (6000 / ratio).toInt()).coerceAtLeast(1)
                        val h = (w * ratio).toInt().coerceIn(1, 6000)
                        Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also {
                            it.eraseColor(AndroidColor.WHITE)
                            page.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        }.let { raw -> if(prefs==null)raw else processPage(raw,prefs) }
                    }
                }
            }
        } catch (error: CancellationException) { throw error }
        catch (_: Exception) { failed = true }
    }
    val page = bitmap
    val area=if(prefs==null)modifier else if(fit)modifier.fillMaxSize() else modifier.fillMaxWidth().aspectRatio(if(page==null) .707f else page.width.toFloat()/page.height)
    if (page != null) Image(page.asImageBitmap(), "PDF 第 ${index + 1} 页", area, contentScale = contentScale, colorFilter = if(prefs==null) comicColorFilter() else readerFilter(prefs))
    else Box(area, contentAlignment = Alignment.Center) {
        if (failed) Text(tr("该页无法预览")) else CircularProgressIndicator(Modifier.size(24.dp), color = MaterialTheme.colorScheme.onSurface)
    }
}
