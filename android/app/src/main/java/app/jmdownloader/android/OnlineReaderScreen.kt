package app.jmdownloader.android

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import java.io.File

internal fun AppStore.ownerFor(comic: Comic): String = state.value.let { state ->
    state.owner.takeIf { state.library?.platform == comic.platform }
        ?: state.libraries.entries.firstOrNull { it.value.platform == comic.platform }?.key.orEmpty()
}

// Only visible lazy-list pages request pixels. Encoded pages and manifests survive leaving the reader.
internal class OnlinePreviewCache(private val store: AppStore) {
    private val lock = Mutex()
    private val root get() = File(store.context.filesDir, "online-preview").apply { mkdirs() }
    private fun book(owner: String, comic: Comic) = File(root, ProtocolCrypto.md5("$owner|${comic.key}")).apply { mkdirs() }

    suspend fun manifest(owner: String, comic: Comic): List<Page> = withContext(Dispatchers.IO) {
        lock.withLock {
            val file = File(book(owner, comic), "manifest.json")
            val cached = runCatching { JSONArray(file.readText()).objects().map(::readPage) }.getOrNull()
            if (!cached.isNullOrEmpty()) return@withLock cached
            store.api(owner).manifest(comic).also { pages ->
                val temporary = File(file.parentFile, "manifest.tmp")
                temporary.writeText(JSONArray(pages.map(::pageJson)).toString())
                check(temporary.renameTo(file)) { "无法保存预览缓存" }
            }
        }
    }

    suspend fun page(owner: String, comic: Comic, page: Page, index: Int): Bitmap = withContext(Dispatchers.IO) {
        lock.withLock {
            val file = File(book(owner, comic), "$index.img")
            if (file.exists()) {
                try { return@withLock decodePage(file, page, comic.platform) }
                catch (error: CancellationException) { throw error }
                catch (_: Exception) { file.delete() }
            }
            val temporary = File(file.parentFile, "$index.part")
            try {
                val prefs = store.state.value.settings
                store.media.download(page.url, comic.platform, prefs, mediaClient(prefs), temporary)
                currentCoroutineContext().ensureActive()
                val bitmap = decodePage(temporary, page, comic.platform)
                if (!temporary.renameTo(file)) { bitmap.recycle(); error("无法保存预览缓存") }
                bitmap
            } finally { temporary.delete() }
        }
    }

    suspend fun clear() = withContext(Dispatchers.IO) {
        lock.withLock { check(root.deleteRecursively()) { "缓存清理失败，请重试" } }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun OnlineReaderScreen(store: AppStore, comic: Comic, onBack: () -> Unit) {
    val owner = store.ownerFor(comic)
    var pages by remember(comic.key, owner) { mutableStateOf<List<Page>>(emptyList()) }
    var failure by remember(comic.key, owner) { mutableStateOf<String?>(null) }
    var revision by remember { mutableIntStateOf(0) }
    BackHandler(onBack = onBack)
    LaunchedEffect(comic.key, owner, revision) {
        failure = null
        try { pages = store.online.manifest(owner, comic) }
        catch (error: CancellationException) { throw error }
        catch (error: Exception) { failure = error.message ?: "加载失败" }
    }
    if(pages.isNotEmpty()) {
        val id="online-"+ProtocolCrypto.md5(owner+"|"+comic.key)+".pdf"
        val readerState by store.state.collectAsState()
        val transfer=readerState.transfer
        val initial=if(transfer.rememberPage) transfer.reading[id]?.page?:0 else 0
        BookReader(store,id,comic.title,pages.size,initial,onBack){n,mod,fit,prefs->
            OnlinePage(store,owner,comic,pages[n],n,mod,fit,prefs)
        }
        return
    }
    Scaffold(topBar = { TopAppBar(title = { Text(comic.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack,tr("返回")) } }) }) { padding ->
        if (pages.isEmpty()) Box(Modifier.padding(padding).fillMaxSize(), contentAlignment = Alignment.Center) {
            if (failure == null) CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface)
            else Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text(tr(failure.orEmpty())); TextButton(onClick = { revision++ }) { Text(tr("重试")) }
            }
        }
    }
}

@Composable
private fun OnlinePage(store: AppStore, owner: String, comic: Comic, page: Page, index: Int, mod:Modifier,fit:Boolean,prefs:ReaderPrefs) {
    var bitmap by remember(owner, comic.key, index) { mutableStateOf<Bitmap?>(null) }
    var failed by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    LaunchedEffect(owner, comic.key, index, revision, prefs.trim, prefs.enhance) {
        failed = false
        try { bitmap = withContext(Dispatchers.Default) { processPage(store.online.page(owner, comic, page, index),prefs) } }
        catch (error: CancellationException) { throw error }
        catch (_: Exception) { failed = true }
    }
    val image = bitmap
    if (image != null) Image(image.asImageBitmap(), "漫画第 ${index + 1} 页",
        if(fit)mod.fillMaxSize() else mod.fillMaxWidth().aspectRatio(image.width.toFloat() / image.height), colorFilter = readerFilter(prefs))
    else Box(mod.fillMaxWidth().height(480.dp), contentAlignment = Alignment.Center) {
        if (failed) TextButton(onClick = { revision++ }) { Text(tr("加载失败，点击重试")) }
        else CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface)
    }
}

@Composable
internal fun OnlineReaderDialog(store: AppStore, comic: Comic, onBack: () -> Unit) {
    androidx.compose.ui.window.Dialog(onDismissRequest = onBack,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false,decorFitsSystemWindows=false)) {
        OnlineReaderScreen(store, comic, onBack)
    }
}
