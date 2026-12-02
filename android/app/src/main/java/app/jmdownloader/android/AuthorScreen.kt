package app.jmdownloader.android

import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AuthorScreen(store: AppStore, state: AppState, source: Comic,
    onCover: (Comic) -> Unit, onPreview: (Comic) -> Unit, onBack: () -> Unit) {
    val owner = store.ownerFor(source)
    var authors by remember(source.key, owner) { mutableStateOf<List<String>>(emptyList()) }
    var author by remember(source.key, owner) { mutableStateOf("") }
    var rows by remember(author) { mutableStateOf<List<Comic>>(emptyList()) }
    var page by remember(author) { mutableIntStateOf(0) }
    var more by remember(author) { mutableStateOf(true) }
    var loading by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    var nextPage by remember(author) { mutableIntStateOf(1) }
    var confirmation by remember { mutableStateOf<Comic?>(null) }
    BackHandler(onBack = onBack)
    LaunchedEffect(source.key, owner, revision) {
        loading = true; failure = null
        try {
            authors = withContext(Dispatchers.IO) { store.api(owner).authors(source) }
            author = authors.firstOrNull().orEmpty()
            if (author.isEmpty()) failure = "暂无作者信息"
        } catch (error: CancellationException) { throw error }
        catch (error: Exception) { failure = error.message ?: "加载失败" }
        finally { loading = false }
    }
    LaunchedEffect(author, nextPage, revision) {
        if (author.isEmpty()) return@LaunchedEffect
        loading = true; failure = null
        try {
            val result = withContext(Dispatchers.IO) { store.api(owner).works(author, nextPage) }
            rows = (rows + result.comics).distinctBy { it.key }
            page = nextPage; more = result.more
        } catch (error: CancellationException) { throw error }
        catch (error: Exception) { failure = error.message ?: "加载失败" }
        finally { loading = false }
    }
    fun download(comic: Comic) {
        if (state.libraries[owner]?.excluded?.any { it.key == comic.key } == true) confirmation = comic
        else store.enqueue(comic, false, owner)
    }
    Scaffold(modifier = Modifier.fillMaxSize().pointerInput(onBack) {
        var travel = 0f
        detectHorizontalDragGestures(onDragStart = { travel = 0f }, onDragEnd = {
            if (travel > 75.dp.toPx()) onBack()
        }) { _, delta -> travel += delta }
    }, topBar = { TopAppBar(title = { Text(author.ifEmpty { "作者信息" }) },
        navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回") } },
        actions = {
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreHoriz, "更多") }
                DropdownMenu(menu, { menu = false }) {
                    authors.forEach { name -> DropdownMenuItem(text = { Text(name) }, onClick = { author = name; menu = false }) }
                    DropdownMenuItem(text = { Text("切换预览方式") }, onClick = {
                        store.settings(state.settings.copy(thumbnails = !state.settings.thumbnails)); menu = false
                    })
                }
            }
        }) }) { padding ->
        val jobs = state.jobs.filter { it.owner == owner }.associateBy { it.comic.key }
        LazyVerticalGrid(GridCells.Fixed(if (state.settings.thumbnails) 3 else 1),
            Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(16.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(rows.filterNot { it.key in state.blacklistedKeys(owner) || TextMatch.blocked(it,state.settings) }, key = { it.key }) { comic ->
                val job = jobs[comic.key]
                val action = {
                    when {
                        job?.phase in activePhases -> job?.let { store.pause(it.id) }
                        job?.phase == Phase.COMPLETED -> openPDF(store, job.output)
                        else -> download(comic)
                    }
                    Unit
                }
                ComicCard(comic, job = job, thumbnails = state.settings.thumbnails, onCover = { onCover(comic) }, action = action,
                    menuItems = listOf("下载" to { download(comic) }, "在线预览" to { onPreview(comic) }, "拉入黑名单" to { store.addToBlacklist(comic, owner) }))
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                if (!loading && failure == null && more && page > 0) LaunchedEffect(page) { nextPage = page + 1 }
                Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                    if (loading) CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface)
                    else if (failure != null) Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(Icons.Outlined.ErrorOutline, null, Modifier.size(44.dp)); Text(failure.orEmpty())
                        TextButton(onClick = { revision++ }) { Text("重试") }
                    } else if (rows.isEmpty()) Text("暂无漫画作品")
                }
            }
        }
    }
    confirmation?.let { comic -> AlertDialog(onDismissRequest = { confirmation = null }, text = { Text("下载已排除漫画？") },
        confirmButton = { TextButton(onClick = { confirmation = null; store.enqueue(comic, true, owner) }) { Text("确认") } }) }
}
