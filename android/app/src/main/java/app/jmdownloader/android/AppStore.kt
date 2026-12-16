package app.jmdownloader.android

import android.app.Application
import android.content.Context
import android.content.Intent
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import androidx.core.content.ContextCompat
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import org.json.*
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class JMApplication: Application(), coil.ImageLoaderFactory {
    lateinit var store: AppStore
    override fun onCreate(){super.onCreate();Language.load(this);com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(this);store=AppStore(this)}
    override fun newImageLoader() = coil.ImageLoader.Builder(this).okHttpClient {
        mediaClient(store.state.value.settings).newBuilder()
            .callTimeout(0, java.util.concurrent.TimeUnit.SECONDS)
            .addInterceptor(store.media.coverInterceptor { store.state.value.settings }).build()
    }.build()
}
class SecureVault(context: Context) {
    private val prefs=context.getSharedPreferences("vault",Context.MODE_PRIVATE)
    private fun key(): SecretKey { val ks=KeyStore.getInstance("AndroidKeyStore").apply{load(null)};return (ks.getKey("jm.sessions",null) as? SecretKey)?:KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore").apply{init(KeyGenParameterSpec.Builder("jm.sessions",KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())}.generateKey() }
    @Synchronized fun put(id: String,value: String?) {if(value==null){prefs.edit().remove(id).commit();return};val c=Cipher.getInstance("AES/GCM/NoPadding");c.init(Cipher.ENCRYPT_MODE,key());prefs.edit().putString(id,Base64.encodeToString(c.iv+c.doFinal(value.toByteArray()),Base64.NO_WRAP)).commit()}
    @Synchronized fun get(id: String): String? = try{prefs.getString(id,null)?.let{val bytes=Base64.decode(it,Base64.NO_WRAP);val c=Cipher.getInstance("AES/GCM/NoPadding");c.init(Cipher.DECRYPT_MODE,key(),GCMParameterSpec(128,bytes.copyOfRange(0,12)));c.doFinal(bytes.copyOfRange(12,bytes.size)).toString(Charsets.UTF_8)}}catch(_:Exception){prefs.edit().remove(id).commit();null}
}
class AppStore(val context: Context) {
    internal val media = MediaRoutes()
    internal val online = OnlinePreviewCache(this)
    val scope=CoroutineScope(SupervisorJob()+Dispatchers.IO)
    private val snapshot=AtomicFile(File(context.filesDir,"library.json"))
    private val diskLock=Mutex();private val stateLock=Any();private var saveJob: Job?=null
    val vault=SecureVault(context)
    private val mutable=MutableStateFlow(AppState())
    val state: StateFlow<AppState> = mutable.asStateFlow()
    private val apis=java.util.concurrent.ConcurrentHashMap<String,ComicApi>()
    private val operations=java.util.concurrent.ConcurrentHashMap<Section,Job>();private val generations=java.util.concurrent.ConcurrentHashMap<Section,Long>()
    private val cacheLock=Mutex();private val tags=java.util.concurrent.ConcurrentHashMap<String,Comic>()
    private val cacheFile=AtomicFile(File(context.filesDir,"tags.json"));private var cacheSave: Job?=null
    internal val searchCache = ComicSearchCache(File(context.filesDir, "comic-search"))
    private val favoritesLock = Mutex()
    private val interruptedDownloads = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    val ready=CompletableDeferred<Unit>()
    val pdfRoot: File get()=(context.getExternalFilesDir(null)?:File(context.filesDir,"pdf")).apply{mkdirs()}
    init {scope.launch {
        try {
            val loaded = SnapshotCodec.decode(JSONObject(snapshot.openRead().bufferedReader().use { it.readText() }))
            val jobs = loaded.jobs.map { job ->
                if (job.phase == Phase.QUEUED || job.phase in transferPhases) {
                    interruptedDownloads.add(job.id)
                    job.copy(phase = Phase.PAUSED)
                } else job
            }
            change { loaded.copy(jobs = jobs, owner = loaded.owner.takeIf { loaded.settings.remember }.orEmpty()) }
        } catch (_: java.io.FileNotFoundException) {
        } catch (_: Exception) { change { it.copy(alert = "本地记录无法读取，原文件已保留。") } }
        try{val o=JSONObject(cacheFile.openRead().bufferedReader().use{it.readText()});o.keys().forEach { tags[it]=readComic(o.getJSONObject(it)) }}catch(_:Exception){}
        runCatching { ShelfTrash(pdfRoot).contents() }
        ready.complete(Unit)
    }}
    fun change(transform: (AppState)->AppState){synchronized(stateLock){val changed=transform(mutable.value); Language.selected=changed.settings.language;mutable.value=changed}}
    fun persist(){saveJob?.cancel();saveJob=scope.launch{delay(300);flush()}}
    suspend fun flush(){diskLock.withLock { val bytes=SnapshotCodec.encode(state.value).toString().toByteArray();val out=snapshot.startWrite();try{out.write(bytes);snapshot.finishWrite(out)}catch(e:Exception){snapshot.failWrite(out);throw e} }}
    fun feedback(section: Section,f: Feedback){change{it.copy(feedback=it.feedback+(section to f))}}
    fun log(message: String){change{it.copy(logs=(it.logs+message).takeLast(300))}}
    fun error(section: Section,e: Throwable){if(e is CancellationException)return;val network=e is NetworkFailure || e is SessionExpired;feedback(section,Feedback(if(network)"网络已断开" else "加载失败",network=network,failure=!network));log(e.message?:"加载失败");if(e is SessionExpired)change{it.copy(alert=e.message)}}
    private fun cancelLibraryWork() {
        for ((section, job) in operations) {
            generations[section] = (generations[section] ?: 0) + 1
            job.cancel()
        }
        operations.clear()
    }

    fun settings(p: Settings) {
        require(p.concurrency in 1..12)
        p.apiHosts(Platform.JM)
        p.apiHosts(Platform.PICA)
        p.imageHosts()
        networkClient(p)
        val old = state.value.settings
        val switching = old.platform != p.platform
        if (switching) cancelLibraryWork()
        change { s ->
            if (switching) s.copy(settings = p, owner = s.libraries.entries.firstOrNull { it.value.platform == p.platform }?.key.orEmpty(),
                searches = emptyMap(), feedback = emptyMap(), pendingDislikes = emptySet())
            else s.copy(settings = p)
        }
        if (old.jmHosts != p.jmHosts || old.picaHost != p.picaHost || old.proxyHost != p.proxyHost ||
            old.proxyPort != p.proxyPort || old.imageHost != p.imageHost || old.concurrency != p.concurrency) apis.clear()
        if (old.remember && !p.remember) for (owner in state.value.libraries.keys) {
            vault.put("session:$owner", null)
            vault.put("password:$owner", null)
        }
        persist()
    }
    private fun storedSession(id: String): Session { val o=vault.get("session:$id")?.let(::JSONObject)?:return Session();val c=o.optJSONObject("cookies")?:JSONObject();return Session(o.optString("host"),o.optString("version","2.1.7"),o.optString("token"),java.util.concurrent.ConcurrentHashMap<String,String>().apply{c.keys().forEach{put(it,c.getString(it))}}) }
    fun api(owner: String=state.value.owner,prefs: Settings=state.value.settings): ComicApi {
        require(owner.isNotEmpty()){"请先登录账号"};val library=state.value.libraries[owner]?:error("账号不存在");return apis.getOrPut(owner){ComicApi(library.platform,prefs,storedSession(owner)).apply { if (prefs.remember) vault.get("password:$owner")?.let { rememberCredentials(library.username, it) } }}
    }
    internal fun saveSession(id: String, a: ComicApi) {
        if (apis[id] !== a) return
        val saved = if (state.value.settings.remember) synchronized(a.session) {
            JSONObject().put("host", a.session.host).put("version", a.session.version).put("token", a.session.token)
                .put("cookies", JSONObject(a.session.cookies.toMap())).toString()
        } else null
        vault.put("session:$id", saved)
    }

    fun login(user: String, password: String, onDone: (Boolean) -> Unit) {
        scope.launch {
            try {
                require(user.isNotBlank() && password.isNotEmpty()) { "请输入账号和密码" }
                val p = state.value.settings
                val name = user.trim()
                val id = "${p.platform.name}:${name.lowercase()}"
                val a = ComicApi(p.platform, p)
                a.login(name, password)
                require(state.value.settings.platform == p.platform) { "平台已切换，请重新登录" }
                cancelLibraryWork()
                apis[id] = a
                if (state.value.settings.remember) vault.put("password:$id", password)
                saveSession(id, a)
                change { s -> s.copy(owner = id, libraries = s.libraries + (id to (s.libraries[id] ?: Library(name, p.platform))),
                    searches = emptyMap(), feedback = emptyMap(), pendingDislikes = emptySet()) }
                persist()
                withContext(Dispatchers.Main) { onDone(true) }
                resumeLibrary(Section.FAVORITES)
            } catch (e: Exception) {
                change { it.copy(alert = e.message ?: "登录失败") }
                withContext(Dispatchers.Main) { onDone(false) }
            }
        }
    }

    fun logout() {
        cancelLibraryWork()
        val owner = state.value.owner
        pauseDownloads(state.value.jobs.filter{it.owner==owner}.mapTo(mutableSetOf()){it.id})
        apis.remove(owner)
        vault.put("session:$owner", null)
        vault.put("password:$owner", null)
        change { it.copy(owner = "", searches = emptyMap(), feedback = emptyMap(), pendingDislikes = emptySet()) }
        persist()
    }
    suspend fun cache(owner: String,c: Comic){tags["$owner|${c.key}"]=c;cacheSave?.cancel();cacheSave=scope.launch{delay(500);cacheLock.withLock{val o=JSONObject();tags.forEach{(k,v)->o.put(k,comicJson(v))};val out=cacheFile.startWrite();try{out.write(o.toString().toByteArray());cacheFile.finishWrite(out)}catch(e:Exception){cacheFile.failWrite(out)}}}}
    private fun enriched(owner: String,c: Comic)=tags["$owner|${c.key}"]?.copy(folders=c.folders)?:c
    fun search(section: Section, raw: String, more: Boolean = false) {
        val owner = state.value.owner
        val previous = state.value.searches[section]
        if (more && (previous == null || previous.query != raw || previous.feedback.busy || !previous.more)) return
        operations[section]?.cancel()
        val token = (generations[section] ?: 0) + 1
        generations[section] = token
        val page = if (more) requireNotNull(previous).page + 1 else 1
        val loading = Feedback("正在搜索…", busy = true)
        val initial = if (more) requireNotNull(previous) else SearchState(raw)
        fun publish(result: SearchState) = change { s ->
            if (s.owner != owner || generations[section] != token) s else s.copy(
                searches = s.searches + (section to result), feedback = s.feedback + (section to result.feedback))
        }
        publish(initial.copy(feedback = loading))
        operations[section] = scope.launch {
            try {
                val query = Query.parse(raw)
                require(owner.isNotEmpty()) { "请先登录账号" }
                val cachedSection = section == Section.RECOMMENDATIONS
                val revision = searchCache.revision
                val cached = if (cachedSection && page == 1) searchCache.load(owner, query, raw) else null
                val found = cached ?: run {
                    val a = api(owner)
                    val batch = a.search(query, page) { cache(owner, it) }
                    ensureActive()
                    val rows = (initial.results + batch.comics).distinctBy { it.key }
                    val empty = if (rows.size == initial.results.size) initial.emptyBatches + 1 else 0
                    val result = SearchState(raw, rows, page, batch.more, emptyBatches = empty)
                    if (cachedSection && state.value.owner == owner && generations[section] == token) {
                        try { searchCache.save(owner, query, result, revision) }
                        catch (e: java.io.IOException) { log("搜索缓存写入失败：${e.message}") }
                    }
                    saveSession(owner, a)
                    result
                }
                ensureActive()
                publish(found.copy(feedback = Feedback("搜索完成，共 ${found.results.size} 部", 100)))
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (state.value.owner == owner && generations[section] == token) {
                    error(section, e)
                    publish(initial.copy(feedback = state.value.feedback.getValue(section)))
                }
            }
        }
    }
    fun clearSearch(section: Section) {
        generations[section] = (generations[section] ?: 0) + 1
        operations.remove(section)?.cancel()
        change { it.copy(searches = it.searches - section, feedback = it.feedback - section) }
        resumeLibrary(section)
    }

    fun resumeLibrary(section: Section) {
        if (operations[section]?.isActive == true) return
        val lib = state.value.library ?: return
        if (lib.isFresh(section)) {
            val count = if (section == Section.FAVORITES) lib.favorites.size else lib.recommendations.size
            val label = if (section == Section.FAVORITES) "收藏" else "推荐"
            feedback(section, Feedback("${label}加载完成，共 ${count} 部", 100))
            persist()
            return
        }
        refresh(section, automatic = true)
    }

    fun refresh(section: Section, automatic: Boolean = false){
        state.value.searches[section]?.query?.takeIf{it.isNotEmpty()}?.let{search(section,it);return}
        operations[section]?.cancel();val owner=state.value.owner;val token=(generations[section]?:0)+1;generations[section]=token
        operations[section]=scope.launch{
            feedback(section,Feedback(if(section==Section.FAVORITES)"正在加载"else"正在搜索…",busy=true));change{it.copy(pendingDislikes=emptySet())}
            try {
                val a = api(owner)
                val favorites = favoritesLock.withLock {
                    val lib = state.value.libraries.getValue(owner)
                    if ((automatic || section == Section.RECOMMENDATIONS) && lib.isFresh(Section.FAVORITES)) {
                        lib.favorites.map { enriched(owner, it) }
                    } else {
                        val rows = a.favorites { n, total ->
                            if (state.value.owner == owner) feedback(section, Feedback("读取收藏分页 · $n/$total", n * 100 / total, busy = true))
                        }.map { enriched(owner, it) }
                        ensureActive()
                        change { s ->
                            val current = s.libraries.getValue(owner)
                            val rankedAt = if (rows.map { it.key } == current.favorites.map { it.key }) current.recommendationsLoadedAt else 0L
                            s.copy(libraries = s.libraries + (owner to current.copy(favorites = rows,
                                favoritesLoadedAt = System.currentTimeMillis(), recommendationsLoadedAt = rankedAt)))
                        }
                        persist()
                        rows
                    }
                }
                ensureActive()
                if (state.value.owner != owner || generations[section] != token) return@launch
                if(section==Section.RECOMMENDATIONS){
                    val sem=kotlinx.coroutines.sync.Semaphore(if(a.platform==Platform.PICA)3 else 6);var done=0
                    val complete=coroutineScope { favorites.map { c->async { val full=if(c.verified)c else sem.withPermit{try{a.detail(c).also{cache(owner,it)}}catch(_:DetailUnavailable){c}};synchronized(stateLock){done++;if(done%8==0||done==favorites.size)feedback(section,Feedback("读取收藏标签 · $done/${favorites.size}",if(favorites.isEmpty())0 else done*40/favorites.size,busy=true))};full } }.awaitAll() }
                    val blocked = state.value.blacklistedKeys(owner)
                    val weights=complete.filterNot { it.key in blocked || TextMatch.blocked(it,state.value.settings) }.flatMap{it.tags}.groupingBy(TextMatch::normalize).eachCount();val seeds=weights.entries.sortedByDescending{it.value}.take(8).map{it.key};val ids=complete.map{it.key}.toSet();val candidates=linkedMapOf<String,Comic>()
                    for((index,seed) in seeds.withIndex()){a.searchPage(seed,tag=true,likes=true).comics.forEach{if(it.key !in ids)candidates[it.key]=it};feedback(section,Feedback("检索推荐 · ${index+1}/${seeds.size}",40+(index+1)*20/seeds.size,busy=true))}
                    val list=candidates.values.toList();done=0
                    val verified=coroutineScope{list.map{c->async{val full=sem.withPermit{try{enriched(owner,c).let{if(it.verified)it else a.detail(c).also{cache(owner,it)}}}catch(_:DetailUnavailable){null}};synchronized(stateLock){done++;if(done%8==0||done==list.size)feedback(section,Feedback("核验推荐漫画 · $done/${list.size}",60+done*40/list.size.coerceAtLeast(1),busy=true))};full}}.awaitAll().filterNotNull()}
                    val recommendations=verified.filter{c->c.tags.any{TextMatch.normalize(it) in weights}}.sortedByDescending{c->c.tags.sumOf{weights[TextMatch.normalize(it)]?:0}}.map{c->c.copy(reason="收藏标签匹配："+c.tags.filter{TextMatch.normalize(it) in weights}.take(3).joinToString("、"))}
                    ensureActive();if(state.value.owner!=owner||generations[section]!=token)return@launch
                    change{s->s.copy(libraries=s.libraries+(owner to s.libraries[owner]!!.copy(recommendations=recommendations, recommendationsLoadedAt=System.currentTimeMillis())))};feedback(section,Feedback("推荐加载完成，共 ${recommendations.size} 部",100))
                }else feedback(section,Feedback("收藏加载完成，共 ${favorites.size} 部",100))
                saveSession(owner,a);persist()
                if (state.value.settings.autoDownload && section == Section.FAVORITES)
                    enqueueBatch(favorites.filterNot { TextMatch.blocked(it, state.value.settings) }, owner)
            }catch(e:Exception){if(state.value.owner==owner && generations[section]==token)error(section,e)}
        }
    }
    fun addToBlacklist(comic: Comic, owner: String = ownerFor(comic)) = addToBlacklist(listOf(comic), owner)

    fun addToBlacklist(comics: List<Comic>) {
        for ((owner, entries) in comics.groupBy { ownerFor(it) }) addToBlacklist(entries, owner)
    }

    private fun addToBlacklist(comics: List<Comic>, owner: String) {
        val platform = state.value.libraries[owner]?.platform ?: return
        val selected = comics.filter { it.platform == platform }.associateBy { it.key }
        if (selected.isEmpty()) return
        block(owner, selected, emptyMap())
        scope.launch {
            // Matching local copies stay restricted even when another account is selected.
            val local = try { localPDFs(this@AppStore).filter { it.id.isNotBlank() && it.comic().key in selected } }
                catch (e: java.io.IOException) { log("本地 PDF 名单读取失败：${e.message}"); return@launch }
            if (local.isEmpty()) return@launch
            change { s ->
                val restricted = s.libraries[owner]?.blacklistedKeys.orEmpty()
                val files = local.filter { it.comic().key in restricted }.associate { it.key to it.asBlacklistComic() }
                s.copy(pdfBlacklist = s.pdfBlacklist + files)
            }
            persist()
        }
    }

    fun addPDFToBlacklist(file: LocalPDF) {
        val comic = file.asBlacklistComic()
        val owner = state.value.owner.takeIf { state.value.library?.platform == comic.platform }.orEmpty()
        block(owner, mapOf(comic.key to comic), mapOf(file.key to comic))
    }

    private fun block(owner: String, selected: Map<String, Comic>, files: Map<String, Comic>) {
        val paused = mutableListOf<String>()
        change { s ->
            val lib = s.libraries[owner]
            val libraries = if (lib == null) s.libraries else {
                val entries = (lib.excluded + selected.values.filterNot { it.id.startsWith("file:") }).distinctBy { it.key }
                s.libraries + (owner to lib.copy(excluded = entries))
            }
            val jobs = s.jobs.map { job ->
                if ((job.owner == owner || files.isNotEmpty()) && job.comic.key in selected) {
                    interruptedDownloads.remove(job.id)
                    val running = job.phase in transferPhases || job.phase == Phase.QUEUED
                    if (running) paused += job.id
                    job.copy(approved = false, phase = if (running) Phase.PAUSED else job.phase)
                } else job
            }
            s.copy(libraries = libraries, jobs = jobs, pendingDislikes = s.pendingDislikes - selected.keys,
                pdfBlacklist = s.pdfBlacklist + files)
        }
        paused.forEach { DownloadService.cancel(it) }
        persist()
    }

    fun restore(c: Comic) {
        change { s ->
            val lib = s.library
            val libraries = if (lib == null) s.libraries else s.libraries + (s.owner to lib.copy(
                excluded = lib.excluded.filterNot { it.key == c.key }, hidden = lib.hidden - c.key, disliked = lib.disliked - c.key))
            s.copy(libraries = libraries, pdfBlacklist = s.pdfBlacklist.filterValues { it.key != c.key },
                pendingDislikes = s.pendingDislikes - c.key)
        }
        persist()
    }
    fun enqueue(c: Comic, approved: Boolean, owner: String = state.value.owner) {
        enqueueBatch(listOf(c), owner, approved)
    }

    fun enqueueBatch(comics: List<Comic>, owner: String, approved: Boolean = false): Int {
        val queuedIds = mutableSetOf<String>()
        change { state ->
            val library = state.libraries[owner] ?: return@change state.copy(alert = "请先登录")
            val blocked = if (approved) emptySet() else state.blacklistedKeys(owner)
            val slots = state.jobs.withIndex().filter { it.value.owner == owner }
                .associate { it.value.comic.key to it.index }
            val jobs = state.jobs.toMutableList()
            for (comic in comics.distinctBy { it.key }) {
                if (comic.platform != library.platform || comic.key in blocked) continue
                val slot = slots[comic.key]
                val old = slot?.let(jobs::get)
                if (old != null && (old.phase == Phase.QUEUED || old.phase in transferPhases)) continue
                if (old?.phase == Phase.COMPLETED && File(old.output).isFile) continue
                val task = when {
                    old == null || old.deleted -> DownloadTask(owner = owner, comic = comic, approved = approved)
                    old.phase == Phase.COMPLETED -> old.copy(phase = Phase.QUEUED, done = emptySet(),
                        rendered = 0, output = "", approved = approved, error = "")
                    else -> old.copy(phase = Phase.QUEUED, approved = approved, error = "")
                }
                if (slot == null) jobs.add(task) else jobs[slot] = task
                queuedIds.add(task.id)
                interruptedDownloads.remove(task.id)
            }
            if (queuedIds.isEmpty()) state else state.copy(jobs = jobs)
        }
        if (queuedIds.isEmpty()) return 0
        persist()
        return try {
            ContextCompat.startForegroundService(context, Intent(context, DownloadService::class.java))
            queuedIds.size
        } catch (_: IllegalStateException) {
            change { state -> state.copy(jobs = state.jobs.map {
                if (it.id in queuedIds && it.phase == Phase.QUEUED) it.copy(phase = Phase.PAUSED) else it
            }, alert = "系统已暂停后台下载，请打开应用后继续。") }
            persist()
            0
        }
    }

    internal fun requeueInterruptedDownloads() {
        change { state -> state.copy(jobs = state.jobs.map { task ->
            if (interruptedDownloads.remove(task.id) && task.phase == Phase.PAUSED) task.copy(phase = Phase.QUEUED)
            else task
        }) }
        persist()
    }
    fun updateJob(id: String,f: (DownloadTask)->DownloadTask){change{s->s.copy(jobs=s.jobs.map{if(it.id==id)f(it)else it})};persist()}
    fun pause(id: String) = pauseDownloads(setOf(id))

    internal fun pauseDownloads(ids: Set<String>) {
        interruptedDownloads.removeAll(ids)
        change { state -> state.copy(jobs = state.jobs.map {
            if (it.id in ids && (it.phase == Phase.QUEUED || it.phase in transferPhases)) it.copy(phase = Phase.PAUSED) else it
        }) }
        ids.forEach { DownloadService.cancel(it) }
        persist()
    }
    fun pauseAll() = pauseDownloads(state.value.visibleJobs.mapTo(mutableSetOf()) { it.id })
    fun startAll() {
        val state = state.value
        enqueueBatch(state.visibleJobs.filter { !it.deleted && (it.phase == Phase.PAUSED || it.phase == Phase.FAILED) }
            .map { it.comic }, state.owner)
    }
    fun delete(id: String) {
        pause(id)
        val root=File(context.filesDir,"downloads").canonicalFile
        change { s -> s.copy(jobs=s.jobs.map { j ->
            if(j.id==id) j.copy(deleted=true,phase=Phase.PAUSED,pages=emptyList(),done=emptySet(),rendered=0,error="")
            else j
        }) }
        persist()
        scope.launch{File(root,id).canonicalFile.takeIf{it.parentFile==root}?.deleteRecursively()}
    }
}
