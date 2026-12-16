package app.jmdownloader.android

import android.Manifest
import android.os.Build
import android.os.Bundle
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.SubcomposeAsyncImage
import kotlinx.coroutines.launch
import java.io.File

class MainActivity: ComponentActivity() {
    var incoming by mutableStateOf("")
    var route by mutableStateOf("")
    fun shortcuts() {
        val manager=getSystemService(android.content.pm.ShortcutManager::class.java)
        fun item(name:String,label:String,icon:Int)=android.content.pm.ShortcutInfo.Builder(this,name)
            .setShortLabel(tr(label)).setIcon(android.graphics.drawable.Icon.createWithResource(this,icon))
            .setIntent(Intent(this,MainActivity::class.java).setAction(name).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)).build()
        if(!manager.isRateLimitingActive) runCatching {
            manager.dynamicShortcuts=listOf(item("resume","继续阅读",android.R.drawable.ic_menu_recent_history),
                item("downloads","下载任务",android.R.drawable.stat_sys_download_done))
        }
    }
    private fun accept(i:Intent?) {
        if(i?.action in listOf("resume","downloads","authors")) {route=i?.action.orEmpty(); i?.action=Intent.ACTION_MAIN}
        if(i?.action==Intent.ACTION_SEND && i.type=="text/plain") {
            incoming=i.getStringExtra(Intent.EXTRA_TEXT).orEmpty().trim().takeIf { it.startsWith("JM2.") || it.startsWith("JMDL1.") }.orEmpty()
            i.removeExtra(Intent.EXTRA_TEXT)
        }
    }
    override fun onNewIntent(intent:Intent) {super.onNewIntent(intent);accept(intent)}
    override fun onCreate(savedInstanceState: Bundle?){
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        accept(intent)
        val store=(application as JMApplication).store
        setContent {
            val state by store.state.collectAsStateWithLifecycle()
            JMTheme(state.settings){ ProtectedApp(store,state) }
        }
    }
}
internal val LocalComicBrightness = staticCompositionLocalOf { 1f }
@Composable internal fun comicColorFilter(): androidx.compose.ui.graphics.ColorFilter? {
    val level = LocalComicBrightness.current
    return if (level == 1f) null else androidx.compose.ui.graphics.ColorFilter.colorMatrix(
        androidx.compose.ui.graphics.ColorMatrix(floatArrayOf(
            level,0f,0f,0f,0f, 0f,level,0f,0f,0f, 0f,0f,level,0f,0f, 0f,0f,0f,1f,0f)))
}
@Composable fun JMTheme(p: Settings, content: @Composable () -> Unit) {
    val dark = when(p.appearance) { "深色" -> true; "浅色" -> false; else -> isSystemInDarkTheme() }
    val context=LocalContext.current
    val colors=when {
        p.dynamicColors && Build.VERSION.SDK_INT>=31 -> if(dark)dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        dark -> darkColorScheme(primary=Color(0xFFA6D0FF),secondary=Color(0xFFB9C8DA),surface=Color(0xFF101418),background=Color(0xFF101418),
            surfaceContainer=Color(0xFF1D2126),secondaryContainer=Color(0xFF32485F),onSecondaryContainer=Color(0xFFD2E5FF))
        else -> lightColorScheme(primary=Color(0xFF245E92),secondary=Color(0xFF50647A),surface=Color(0xFFF8F9FF),background=Color(0xFFF8F9FF),
            surfaceContainer=Color(0xFFEBEFF6),secondaryContainer=Color(0xFFD7E7FF),onSecondaryContainer=Color(0xFF0B304F))
    }
    SideEffect {
        (context as? MainActivity)?.window?.let { window->
            androidx.core.view.WindowCompat.getInsetsController(window,window.decorView).apply {
                isAppearanceLightStatusBars=!dark
                isAppearanceLightNavigationBars=!dark
            }
        }
    }
    val brightness = if (!dark) 1f else when(p.brightness) { 1 -> .5f; 2 -> .7f; else -> 1f }
    MaterialTheme(colorScheme = colors) {
        CompositionLocalProvider(LocalLanguage provides p.language, LocalComicBrightness provides brightness, content = content)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable fun MainScreen(store: AppStore,s: AppState){
    val scope = rememberCoroutineScope()
    val pages = Section.entries
    val activity=androidx.activity.compose.LocalActivity.current as MainActivity
    if(activity.incoming.isNotBlank()){
        if(s.settings.downloadCodeEnabled)DownloadCodeImportDialog(store,activity.incoming){activity.incoming=""}
        else LaunchedEffect(Unit){store.change{it.copy(alert="请先在开发者功能中开启下载码分享。")};activity.incoming=""}
    }
    var savedAuthors by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(s.owner){store.checkSubscriptions(false)}
    val pager = rememberPagerState(initialPage = Section.FAVORITES.ordinal, pageCount = { pages.size })
    var settings by rememberSaveable { mutableStateOf(false) }
    var cover by remember { mutableStateOf<Comic?>(null) }
    var authorSource by remember { mutableStateOf<Comic?>(null) }
    var preview by remember { mutableStateOf<Comic?>(null) }
    val pdfState = rememberLazyListState()
    val gridStates = Section.entries.associateWith { rememberLazyGridState() }
    val notifications=rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()){}
    LaunchedEffect(Unit){store.ready.await();if(Build.VERSION.SDK_INT>=33)notifications.launch(Manifest.permission.POST_NOTIFICATIONS)}
    LaunchedEffect(s.settings.language){activity.shortcuts()}
    LaunchedEffect(activity.route) {
        if(activity.route.isNotBlank()){
            savedAuthors=false;settings=false;authorSource=null;preview=null;cover=null
            if(activity.route=="authors"){savedAuthors=true;activity.route="";return@LaunchedEffect}
            pager.scrollToPage(if(activity.route=="resume")Section.PDF.ordinal else Section.DOWNLOADS.ordinal)
            if(activity.route=="downloads")activity.route=""
        }
    }
    if(savedAuthors) {
        AuthorScreen(store,s,Comic("saved-authors","",s.settings.platform),onCover={cover=it},onPreview={preview=it},saved=true){savedAuthors=false}
        cover?.let{CoverDetails(it){cover=null}}
        preview?.let{OnlineReaderDialog(store,it){preview=null}}
        AppAlert(store,s)
        return
    }
    if (settings) { SettingsScreen(store, s) { settings = false }; return }
    authorSource?.let { comic ->
        AuthorScreen(store, s, comic, onCover = { cover = it }, onPreview = { preview = it }) { authorSource = null }
        cover?.let { CoverDetails(it) { cover = null } }
        preview?.let { OnlineReaderDialog(store, it) { preview = null } }
        AppAlert(store, s)
        return
    }
    val selected = pages.getOrElse(pager.currentPage) { Section.FAVORITES }
    BackHandler(selected!=Section.FAVORITES) { scope.launch{pager.animateScrollToPage(Section.FAVORITES.ordinal)} }
    val f = s.feedback[selected] ?: Feedback()
    Scaffold(
        topBar = {
            Column {
                TopAppBar(
                    title = { Text("JM downloader", Modifier.testTag("homeTitle").clickable { scope.launch { if (selected == Section.PDF) pdfState.animateScrollToItem(0) else gridStates.getValue(selected).animateScrollToItem(0) } }.padding(vertical = 10.dp), fontWeight = FontWeight.Bold) },
                    actions = { IconButton(onClick = { settings = true }) { Icon(Icons.Outlined.Settings,tr("设置")) } }
                )

            }
        },
        bottomBar = {
            Column {
            if ((selected == Section.FAVORITES || selected == Section.RECOMMENDATIONS) && (f.busy || f.failure || f.network || f.message!="准备就绪")) {
                Surface(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp).fillMaxWidth(),
                    shape = RoundedCornerShape(32.dp), tonalElevation = 3.dp
                ) {
                    Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(tr(if (f.busy && selected == Section.RECOMMENDATIONS) "正在搜索" else f.message), Modifier.weight(1f).padding(horizontal = 12.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center, maxLines = 1,
                            overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                        if (f.busy && selected == Section.RECOMMENDATIONS) EstimatedSearchPercent(s.owner, s.searches[selected]?.query)
                        else if (f.busy) Text("${f.percent}%", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            LibraryTabs(pager,pages){page -> scope.launch { pager.animateScrollToPage(page) }}
            }
        }
    ) { padding ->
        HorizontalPager(pager, Modifier.padding(padding).fillMaxSize(), key = { pages[it].name }) { index ->
            val section = pages[index]
            if (section == Section.PDF) PDFLibraryScreen(store, s, pdfState, onAuthor = { authorSource = it })
            else LibraryScreen(store, s, section, gridStates.getValue(section), active = pager.currentPage == index,onSavedAuthors={savedAuthors=true},onSettings={settings=true},
                onCover = { cover = it }, onAuthor = { authorSource = it }, onPreview = { preview = it })
        }
    }
    AppAlert(store, s)
    cover?.let { CoverDetails(it) { cover = null } }
    preview?.let { OnlineReaderDialog(store, it) { preview = null } }
}

@Composable
internal fun AppAlert(store: AppStore, state: AppState) {
    val message = state.alert ?: return
    val dismiss = { store.change { it.copy(alert = null) } }
    AlertDialog(onDismissRequest = dismiss, text = { Text(tr(message)) },
        confirmButton = { TextButton(onClick = dismiss) { Text(tr("确认")) } })
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CoverDetails(comic: Comic, dismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = dismiss) {
        Column(Modifier.verticalScroll(rememberScrollState()).fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                var ratio by remember(comic.key) { mutableFloatStateOf(2f / 3f) }
                val width = minOf(maxWidth, 420.dp * ratio)
                SubcomposeAsyncImage(model = comic.cover.takeIf(String::isNotBlank), contentDescription = comic.title,
                    modifier = Modifier.width(width).aspectRatio(ratio).clip(RoundedCornerShape(18.dp)),
                    colorFilter = comicColorFilter(), contentScale = ContentScale.Fit,
                    onSuccess = {
                        val size = it.painter.intrinsicSize
                        if (size.width > 0 && size.height > 0) ratio = size.width / size.height
                    }, loading = { CoverPlaceholder() }, error = { CoverPlaceholder() })
            }
            Text(comic.title, style = MaterialTheme.typography.titleMedium)
            Text("${comic.platform.label} ${comic.id}", style = MaterialTheme.typography.bodySmall)
            if (comic.tags.isNotEmpty()) Text(comic.tags.joinToString(" · "))
        }
    }
}

@OptIn(ExperimentalFoundationApi::class,ExperimentalMaterial3Api::class)
@Composable fun LibraryScreen(store: AppStore,s: AppState,section: Section,listState: LazyGridState,active: Boolean,onSavedAuthors: ()->Unit,onSettings:()->Unit,onCover: (Comic)->Unit,
    onAuthor: (Comic) -> Unit, onPreview: (Comic) -> Unit){
    var searchOpen by rememberSaveable(section){mutableStateOf(false)};var input by rememberSaveable(section){mutableStateOf("")};var menu by remember{mutableStateOf(false)};var filter by rememberSaveable{mutableStateOf("普通")};var folder by rememberSaveable{mutableStateOf("")};var folderMenu by remember{mutableStateOf(false)}
    var confirmation by remember{mutableStateOf<Comic?>(null)};var deleting by remember{mutableStateOf<DownloadTask?>(null)}
    val search=s.searches[section];val feedback=s.feedback[section]?:Feedback();val library=s.library;val downloaded=s.jobs.filter{it.owner==s.owner&&it.phase==Phase.COMPLETED}.map{it.comic.key}.toSet();val excluded=s.blacklistedKeys
    LaunchedEffect(active,s.owner){if(active&&s.owner.isNotEmpty()&&section!=Section.DOWNLOADS&&s.feedback[section]==null&&search==null)store.resumeLibrary(section)}
    fun request(c: Comic){if(c.key in excluded)confirmation=c else store.enqueue(c,false)}
    val categorized = when (section) {
        Section.FAVORITES -> s.settings.favoritesCategorized
        Section.RECOMMENDATIONS -> s.settings.recommendationsCategorized
        else -> false
    }
    var selecting by rememberSaveable(section, s.owner) { mutableStateOf("") }
    var selectedKeys by remember(section, s.owner) { mutableStateOf(emptySet<String>()) }
    fun closeSelection() { selecting = ""; selectedKeys = emptySet() }
    androidx.activity.compose.BackHandler(selecting.isNotEmpty()) { closeSelection() }
    var showDownloadedRecommendations by rememberSaveable(s.owner) { mutableStateOf(false) }
    val thumbnails = categorized || s.settings.thumbnails
    var expanded by rememberSaveable(section, s.owner) { mutableStateOf<List<String>>(emptyList()) }
    var partial by remember {mutableStateOf<DownloadTask?>(null)}
    partial?.let { DownloadPreview(store,it){partial=null} }
    var queue by remember {mutableStateOf(false)}
    if(queue)QueueOrder(store,s){queue=false}
    var pasteCode by remember { mutableStateOf(false) }
    if (pasteCode && s.settings.downloadCodeEnabled) DownloadCodeImportDialog(store) { pasteCode = false }
    val rows = if (search != null) search.results else if (section == Section.FAVORITES) {
        library?.favorites.orEmpty().filter { c ->
            when (filter) {
                "已下载" -> c.key in downloaded
                else -> c.key !in downloaded && c.key !in library?.hidden.orEmpty()
            }
        }.filter { folder.isEmpty() || folder in it.folders }
    } else library?.recommendations.orEmpty().filter { showDownloadedRecommendations || it.key !in downloaded }
    val displayed = remember(rows, excluded, section, thumbnails, downloaded, s.settings.tagBlacklist, s.settings.titleBlacklist) {
        rows.distinctBy { it.key }.filterNot {
            it.key in excluded || TextMatch.blocked(it, s.settings) ||
                (section == Section.RECOMMENDATIONS && thumbnails && it.key in downloaded)
        }
    }
    val grouping = remember(section, s.owner) { OnlineComicCategories() }
    val groups = remember(displayed, categorized) { if (categorized) grouping.update(displayed) else emptyList() }
    val jobs = s.jobs.filter{it.owner==s.owner && !it.deleted}.associateBy { it.comic.key }
    fun menuFor(comic: Comic) = buildList {
        if (section == Section.DOWNLOADS) add("详细信息" to { onCover(comic) })
        add("查看作者信息" to { onAuthor(comic) })
        if (s.settings.onlinePreview) add("在线预览" to { onPreview(comic) })
    }
    Column {
        Row(Modifier.fillMaxWidth().padding(horizontal=12.dp),verticalAlignment=Alignment.CenterVertically){
            if(section==Section.DOWNLOADS){Text(tr("漫画下载状态"),Modifier.weight(1f),style=MaterialTheme.typography.titleMedium);Text("${s.visibleJobs.size} "+tr("个任务"),style=MaterialTheme.typography.bodySmall)}
            else{TextButton(onClick={searchOpen=true;input=search?.query.orEmpty()}){Icon(Icons.Outlined.Search,null);Text(tr("搜索"))};if(section==Section.FAVORITES)Box{TextButton(onClick={folderMenu=true}){Icon(Icons.Outlined.FolderOpen,null);Text(if(folder.isEmpty())tr("收藏夹") else folder)};DropdownMenu(folderMenu,{folderMenu=false}){DropdownMenuItem(text={Text(tr("全部收藏夹"))},onClick={folder="";folderMenu=false});library?.favorites.orEmpty().flatMap{it.folders}.distinct().forEach{f->DropdownMenuItem(text={Text(f)},onClick={folder=f;folderMenu=false})}; HorizontalDivider(); DropdownMenuItem(text={Text(tr("已收藏的作者"))},leadingIcon={Icon(Icons.Outlined.PeopleOutline,null)},onClick={folderMenu=false;onSavedAuthors()})}};Spacer(Modifier.weight(1f))}
            Box{IconButton(onClick={menu=true}){Icon(Icons.Outlined.MoreVert,tr("更多"))};DropdownMenu(menu,{menu=false}){
                DropdownMenuItem(text={Text(tr(if (section == Section.DOWNLOADS) "选择任务" else "选择漫画"))}, onClick={
                    menu = false; selectedKeys = emptySet(); selecting = if (section == Section.DOWNLOADS) "删除" else "下载"
                })
                if (section == Section.FAVORITES) DropdownMenuItem(text={Text(tr("选择拉入黑名单"))}, onClick={
                    menu = false; selectedKeys = emptySet(); selecting = "拉入黑名单"
                })
                if(section==Section.DOWNLOADS){DropdownMenuItem(text={Text(tr("调整下载顺序"))},onClick={queue=true;menu=false});DropdownMenuItem(text={Text(tr("全部开始"))},onClick={menu=false;store.startAll()});DropdownMenuItem(text={Text(tr("全部暂停"))},onClick={menu=false;store.pauseAll()})}
                else{DropdownMenuItem(text={Text(tr("刷新"))},onClick={menu=false;store.refresh(section)});if(section==Section.FAVORITES){listOf("已下载").forEach{f->DropdownMenuItem(text={Text(tr(if(filter==f)"隐藏已下载" else "查看已下载"))},onClick={filter=if(filter==f)"普通"else f;menu=false})}}}
                if (section == Section.RECOMMENDATIONS && !thumbnails) DropdownMenuItem(text = { Text(tr(if (showDownloadedRecommendations) "隐藏已下载" else "查看已下载")) }, onClick = { showDownloadedRecommendations = !showDownloadedRecommendations; menu = false })
                if (section != Section.DOWNLOADS) DropdownMenuItem(text = { Text(tr("分类")) },
                    leadingIcon = { Icon(if (categorized) Icons.Outlined.CheckCircle else Icons.Outlined.FolderOpen, null) },
                    onClick = {
                        menu = false
                        store.settings(if (section == Section.FAVORITES) s.settings.copy(favoritesCategorized = !categorized)
                            else s.settings.copy(recommendationsCategorized = !categorized))
                    })
                DropdownMenuItem(text = { Text(tr("切换预览方式")) }, enabled = !categorized, onClick = {
                    menu = false
                    store.settings(s.settings.copy(thumbnails = !thumbnails))
                })
                if (section == Section.DOWNLOADS && s.settings.downloadCodeEnabled) DropdownMenuItem(text = { Text(tr("粘贴下载码")) }, onClick = { menu = false; pasteCode = true })
            }}
        }
        if(search!=null)Row(Modifier.padding(horizontal=20.dp),verticalAlignment=Alignment.CenterVertically){Text(tr("搜索")+" · "+search.query,Modifier.weight(1f),maxLines=1,overflow=TextOverflow.Ellipsis);TextButton(onClick={store.clearSearch(section)}){Text(tr(if(section==Section.FAVORITES)"返回收藏"else"返回推荐"))}}
        if(section==Section.DOWNLOADS)Row(Modifier.fillMaxWidth().padding(horizontal=12.dp)){TextButton(onClick={store.startAll()}){Icon(Icons.Outlined.PlayArrow,null);Text(tr("全部开始"))};Spacer(Modifier.weight(1f));TextButton(onClick={store.pauseAll()}){Icon(Icons.Outlined.Pause,null);Text(tr("全部暂停"))}}
        val selectables=if(section==Section.DOWNLOADS) s.visibleJobs.map{it.id} else displayed.map{it.key}
        var deleteBatch by remember { mutableStateOf(emptyList<String>()) }
        val toggle: (String) -> Unit = { key -> selectedKeys = if (key in selectedKeys) selectedKeys - key else selectedKeys + key }
        if (selecting.isNotEmpty()) {
            val chosen = displayed.filter { it.key in selectedKeys }
            val count=selectables.count{it in selectedKeys}
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { selectedKeys = if (count == selectables.size) emptySet() else selectables.toSet() }) {
                    Text(tr(if (count>0 && count == selectables.size) "取消全选" else "全选"))
                }
                Text(tr("已选")+" · "+count, Modifier.weight(1f))
                TextButton(enabled = count>0, onClick = {
                    when (selecting) {
                        "删除" -> deleteBatch = s.visibleJobs.filter { it.id in selectedKeys }.map { it.id }
                        "下载" -> { store.enqueueBatch(chosen, s.owner); closeSelection() }
                        else -> { store.addToBlacklist(chosen); closeSelection() }
                    }
                }) { Text(tr(selecting)) }
                TextButton(onClick = { closeSelection() }) { Text(tr("取消")) }
            }
        }
        if (deleteBatch.isNotEmpty()) AlertDialog(onDismissRequest = { deleteBatch = emptyList() },
            title = { Text(tr("删除所选任务？")) }, confirmButton = { TextButton(onClick = {
                deleteBatch.forEach(store::delete); deleteBatch = emptyList(); closeSelection()
            }) { Text(tr("删除")) } }, dismissButton = { TextButton(onClick = { deleteBatch = emptyList() }) { Text(tr("取消")) } })
        if (searchOpen) {
            LibrarySearchField(input, { input = it }, "漫画名、JM 号或 #标签") {
                searchOpen = false
                store.search(section, input)
            }
        }
        val grid: @Composable () -> Unit = {
        LazyVerticalGrid(GridCells.Fixed(if (thumbnails) 3 else 1), Modifier.fillMaxSize().libraryScrollFade {if(listState.firstVisibleItemIndex>0) Int.MAX_VALUE else listState.firstVisibleItemScrollOffset}, state = listState,
            contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (section == Section.DOWNLOADS) {
                items(s.visibleJobs, key = { it.id }) { job ->
                    ComicCard(job.comic, job, thumbnails = thumbnails, selection = if (selecting.isEmpty()) null else job.id in selectedKeys,
                        onCover = { if(selecting.isNotEmpty()) toggle(job.id) else onCover(job.comic) },
                        action = {
                            when {
                                job.phase in activePhases -> store.pause(job.id)
                                job.phase == Phase.COMPLETED -> openPDF(store, job.output)
                                else -> store.enqueue(job.comic,job.approved,job.owner)
                            }
                        }, menuItems = menuFor(job.comic) + buildList<Pair<String,()->Unit>> {
                            if(job.phase==Phase.QUEUED)add("优先下载" to {store.prioritize(job.id)})
                            if(!job.deleted && (job.phase==Phase.PAUSED||job.phase==Phase.FAILED))add("检查并补页" to {store.repair(job)})
                            if(job.pages.isNotEmpty() && job.done.isNotEmpty() && job.phase!=Phase.COMPLETED)
                                add("预览下载内容" to {partial=job})
                        } + listOf(
                            "拉入黑名单" to { store.addToBlacklist(job.comic,job.owner) },
                            "删除任务及下载缓存" to { deleting = job }
                        ))
                }
            } else {
                val comicCell: @Composable (Comic) -> Unit = { comic ->
                    val job = jobs[comic.key]
                    ComicCard(comic, job, thumbnails = thumbnails, selection = if (selecting.isEmpty()) null else comic.key in selectedKeys,
                        onCover = { if (selecting.isNotEmpty()) toggle(comic.key) else onCover(comic) }, action = {
                        when {
                            job?.phase in activePhases -> job?.let { store.pause(it.id) }
                            job?.phase == Phase.COMPLETED -> openPDF(store, job.output)
                            else -> request(comic)
                        }
                    }, menuItems = buildList {
                        add("下载漫画" to { request(comic) })
                        addAll(menuFor(comic))
                        add("拉入黑名单" to { store.addToBlacklist(comic) })
                    })
                }
                if (categorized) {
                    groups.forEach { group ->
                        val open = group.id in expanded
                        item(key = "category:" + group.id, span = { GridItemSpan(maxLineSpan) }) {
                            Surface(onClick = {
                                expanded = ArrayList(if (open) expanded - group.id else expanded + group.id)
                            }, shape = RoundedCornerShape(18.dp)) {
                                Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Outlined.FolderOpen, null)
                                    Text(if(group.title=="未分类")tr(group.title) else group.title, Modifier.weight(1f).padding(horizontal = 12.dp))
                                    Text(group.comics.size.toString())
                                    Icon(if (open) Icons.Outlined.ExpandMore else Icons.Outlined.ChevronRight, if (open) "收起" else "展开")
                                }
                            }
                        }
                        if (open) items(group.comics, key = { it.key }) { comicCell(it) }
                    }
                } else items(displayed, key = { it.key }) { comicCell(it) }
                if (displayed.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                    Column(Modifier.fillMaxWidth().padding(vertical = 32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        if (feedback.busy && section == Section.RECOMMENDATIONS) SearchArtwork()
                        else if (feedback.busy) CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface)
                        else Icon(if (feedback.network) Icons.Outlined.WifiOff else if (feedback.failure) Icons.Outlined.ErrorOutline
                            else Icons.AutoMirrored.Outlined.MenuBook, null, Modifier.size(44.dp), tint = MaterialTheme.colorScheme.onSurface)
                        Text(tr(if (feedback.busy || feedback.failure || feedback.network) feedback.message
                             else if (s.owner.isEmpty()) "请先在设置中登录" else "这里还没有漫画"), Modifier.padding(16.dp))
                        if(!feedback.busy && s.owner.isEmpty())FilledTonalButton(onSettings){Text(tr("前往账号设置"))}
                        if (!feedback.busy && s.owner.isNotEmpty()) TextButton(onClick = { store.refresh(section) }) { Text(tr("刷新")) }
                    }
                }
                if (search?.more == true) {
                    item(key = "load-${search.page}", span = { GridItemSpan(maxLineSpan) }) {
                        if (active && !feedback.busy && !feedback.failure && !feedback.network && search.emptyBatches < 3) {
                            LaunchedEffect(search.page) { store.search(section, search.query, true) }
                        }
                        if (feedback.busy) Box(Modifier.fillMaxWidth().padding(12.dp), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator(Modifier.size(24.dp), color = MaterialTheme.colorScheme.onSurface)
                        } else if (feedback.failure || feedback.network || search.emptyBatches >= 3) TextButton(onClick = { store.search(section, search.query, true) }) { Text(tr(if(search.emptyBatches >= 3) "继续搜索" else "重试")) }
                    }
                }
            }
        }
        }
        if (section == Section.DOWNLOADS) grid() else androidx.compose.material3.pulltorefresh.PullToRefreshBox(
            isRefreshing = feedback.busy && search == null, onRefresh = { if (!feedback.busy) store.refresh(section) },
            modifier = Modifier.fillMaxSize()) { grid() }
    }
    confirmation?.let{c->AlertDialog(onDismissRequest={confirmation=null},text={Text(tr("是否下载该漫画？（该漫画已被排除）"))},confirmButton={TextButton(onClick={confirmation=null;store.enqueue(c,true)}){Text(tr("确认"))}})}
    deleting?.let{job->AlertDialog(onDismissRequest={deleting=null},title={Text(tr("删除任务？"))},confirmButton={TextButton(onClick={deleting=null;store.delete(job.id)}){Text(tr("确认"),color=MaterialTheme.colorScheme.error)}})}
}

internal val activePhases = setOf(Phase.DOWNLOADING, Phase.EXPORTING, Phase.PREPARING, Phase.QUEUED)

@Composable
internal fun LibrarySearchField(value: String, change: (String) -> Unit, hint: String, submit: () -> Unit) {
    OutlinedTextField(value, change, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
        placeholder = { Text(tr(hint)) }, leadingIcon = { Icon(Icons.Outlined.Search, null) },
        trailingIcon = { TextButton(onClick = submit) { Text(tr("搜索")) } }, singleLine = true,
        shape = RoundedCornerShape(50),
        colors = OutlinedTextFieldDefaults.colors(
            focusedBorderColor = MaterialTheme.colorScheme.onSurface,
            unfocusedBorderColor = MaterialTheme.colorScheme.onSurfaceVariant
        ))
}

@Composable
internal fun ComicCover(comic: Comic, modifier: Modifier, scale: ContentScale = ContentScale.Fit) {
    SubcomposeAsyncImage(model = comic.cover.takeIf(String::isNotEmpty), contentDescription = comic.title,
        modifier = modifier, contentScale = scale, colorFilter = comicColorFilter(), loading = { CoverPlaceholder() }, error = { CoverPlaceholder() })
}

@Composable
private fun CoverPlaceholder() {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Icon(Icons.AutoMirrored.Outlined.MenuBook, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ComicCard(c: Comic, job: DownloadTask? = null, dim: Boolean = false, thumbnails: Boolean = false,
              onCover: () -> Unit, action: () -> Unit, menuItems: List<Pair<String, () -> Unit>>, selection: Boolean? = null) {
    var menu by remember { mutableStateOf(false) }
    val icon = when (job?.phase) {
        in activePhases -> Icons.Outlined.PauseCircle
        Phase.COMPLETED -> Icons.Outlined.PictureAsPdf
        Phase.PAUSED, Phase.FAILED -> Icons.Outlined.PlayCircle
        else -> Icons.Outlined.Download
    }
    val actionLabel = when {
        job == null -> "下载"
        job.phase in activePhases -> "暂停下载"
        job.phase == Phase.COMPLETED -> "查看 PDF"
        else -> "继续下载"
    }
    val ink = MaterialTheme.colorScheme.onSurface
    val progress = if(job?.phase == Phase.COMPLETED) 1f else job?.fraction ?: 0f
    Card(Modifier.fillMaxWidth().alpha(if (dim) 0.35f else 1f)
        .combinedClickable(onClick = onCover, onLongClick = { if (selection == null) menu = true }), shape = MaterialTheme.shapes.medium,colors=CardDefaults.cardColors(containerColor=MaterialTheme.colorScheme.surfaceContainer)) {
        if (thumbnails) {
            Box(Modifier.fillMaxWidth().aspectRatio(2f / 3f)) {
                ComicCover(c, Modifier.matchParentSize())
                if (selection != null) Icon(if (selection) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked, "选择", Modifier.align(Alignment.BottomEnd).padding(6.dp))
                else if (job != null) Surface(Modifier.align(Alignment.BottomEnd).padding(4.dp), shape = RoundedCornerShape(50)) {
                    Box(contentAlignment = Alignment.Center) {
                        if (job != null && job.phase != Phase.COMPLETED) {
                            CircularProgressIndicator(progress = { progress }, modifier = Modifier.size(36.dp), color = ink, strokeWidth = 2.dp)
                        }
                        IconButton(onClick = action, modifier = Modifier.size(40.dp)) { Icon(icon, actionLabel, tint = ink) }
                    }
                }
            }
        } else {
            Row(Modifier.padding(12.dp).heightIn(min = 76.dp), verticalAlignment = Alignment.CenterVertically) {
                ComicCover(c, Modifier.size(52.dp, 76.dp).clip(MaterialTheme.shapes.small))
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(c.title, maxLines = 2, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
                    if (job != null) {
                        if(job.phase==Phase.DOWNLOADING && job.speed.isNotBlank())Text(job.speed,style=MaterialTheme.typography.labelSmall)
                        if(job.phase==Phase.FAILED)Text(job.error,maxLines=2,color=MaterialTheme.colorScheme.error,style=MaterialTheme.typography.bodySmall)
                        LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                            color = ink, trackColor = ink.copy(alpha = 0.14f))
                        Row(Modifier.fillMaxWidth()) {
                            Text(tr(if(job.deleted)"已删除" else job.phase.label), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                            Text(job.label, style = MaterialTheme.typography.bodySmall)
                        }
                    } else Text(c.reason.ifEmpty { "${c.platform.label} ${c.id}" }, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                }
                if (selection == null) IconButton(onClick = action) { Icon(icon, actionLabel, tint = ink) }
                else Icon(if (selection) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked, "选择")
            }
        }
        DropdownMenu(menu, { menu = false }) {
            menuItems.forEach { (label, callback) ->
                DropdownMenuItem(text = { Text(tr(label)) }, onClick = { menu = false; callback() })
            }
        }
    }
}
fun openPDF(store: AppStore,path: String){try{val file=File(path);require(file.exists());val uri=FileProvider.getUriForFile(store.context,"${BuildConfig.APPLICATION_ID}.files",file);store.context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri,"application/pdf").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))}catch(_:Exception){store.change{it.copy(alert="可在顶部的 PDF 预览中阅读已保存的漫画。")}}}
