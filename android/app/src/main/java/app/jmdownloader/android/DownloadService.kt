package app.jmdownloader.android

import android.app.*
import android.content.Intent
import android.graphics.*
import android.graphics.pdf.PdfRenderer
import android.os.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.image.JPEGFactory
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.io.MemoryUsageSetting

class DownloadService: Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private lateinit var store: AppStore
    private lateinit var notifications: DownloadNotifications
    private var pump: Job? = null
    private var lastStartId = 0
    private val publishLock = Mutex()
    private val batchPrefs by lazy { getSharedPreferences("download-batch", MODE_PRIVATE) }
    companion object {
        private val running = ConcurrentHashMap<String, Job>()
        fun cancel(id: String) { running[id]?.cancel() }
    }
    override fun onBind(intent: Intent?) = null

    override fun onCreate() {
        super.onCreate()
        store = (application as JMApplication).store
        notifications = DownloadNotifications(this, scope)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        if (pump?.isActive != true) {
            startForeground(DownloadNotifications.ID, notifications.initial())
            pump = scope.launch { processQueue(systemRestart = intent == null) }
        }
        return START_STICKY
    }

    private fun queuedTasks(state: AppState) = state.jobs.filter { it.phase == Phase.QUEUED }

    private suspend fun processQueue(systemRestart: Boolean) {
        store.ready.await()
        val previous = if (systemRestart) {
            store.requeueInterruptedDownloads()
            batchPrefs.getStringSet("members", null).orEmpty()
        } else emptySet()
        val batch = DownloadBatch(previous)
        var displayedCompletion = false
        while (currentCoroutineContext().isActive) {
            // A worker publishes its final state before leaving running.
            val workers = running.keys.toMutableSet()
            val state = store.state.value
            val queued = queuedTasks(state)
            val eligible = queued.mapTo(mutableSetOf()) { it.id }.apply { addAll(workers) }
            if (batch.include(eligible)) {
                batchPrefs.edit().putStringSet("members", batch.ids()).apply()
            }
            for (task in queued.filterNot { running.containsKey(it.id) }.take((2 - running.size).coerceAtLeast(0))) {
                if (state.libraries[task.owner]?.platform != task.comic.platform ||
                    (!task.approved && task.comic.key in state.blacklistedKeys(task.owner))) {
                    store.pause(task.id)
                    continue
                }
                val job = scope.launch(Dispatchers.IO, start = CoroutineStart.LAZY) { download(task) }
                running[task.id] = job
                job.invokeOnCompletion { running.remove(task.id, job) }
                batch.started(task.id)
                job.start()
            }
            val notice = batch.notice(state.jobs, eligible)?.let { if(state.settings.privateNotifications || state.settings.locked) it.copy(title="JM downloader",cover="") else it }
            if (notice?.phase == Phase.COMPLETED && !displayedCompletion) {
                notifications.update(notice)
                store.feedback(Section.DOWNLOADS, Feedback("本批 ${notice.total} 部漫画已全部保存为 PDF", 100))
                displayedCompletion = true
                delay(1200)
                continue
            }
            if (eligible.isNotEmpty()) {
                if (notice != null && notice.phase != Phase.COMPLETED) {
                    displayedCompletion = false
                    notifications.update(notice)
                    val feedback = Feedback("${notice.phase.label} · 共 ${notice.total} 部", notice.percent, busy = true)
                    if (store.state.value.feedback[Section.DOWNLOADS] != feedback)
                        store.feedback(Section.DOWNLOADS, feedback)
                }
                delay(400)
                continue
            }

            val idleStartId = lastStartId
            try {
                withContext(Dispatchers.IO) { store.flush() }
            } catch (error: IOException) {
                store.error(Section.DOWNLOADS, error)
            }
            if (lastStartId != idleStartId || queuedTasks(store.state.value).isNotEmpty()) continue
            if (stopSelfResult(idleStartId)) {
                if (store.state.value.feedback[Section.DOWNLOADS]?.busy == true)
                    store.feedback(Section.DOWNLOADS, Feedback("下载已停止"))
                notifications.clear()
                stopForeground(STOP_FOREGROUND_REMOVE)
                batchPrefs.edit().remove("members").apply()
                return
            }
            delay(100)
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        val state = store.state.value
        val affected = queuedTasks(state).mapTo(mutableSetOf()) { it.id }.apply { addAll(running.keys) }
        store.pauseDownloads(affected)
        batchPrefs.edit().remove("members").apply()
        scope.cancel()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
    private fun verifyPDF(file: File, pageCount: Int) {
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
            PdfRenderer(descriptor).use { require(it.pageCount == pageCount) { "PDF 页数校验失败" } }
        }
    }

    private suspend fun publishPDF(initial: DownloadTask, comic: Comic, file: File): File = publishLock.withLock {
        val root = store.pdfRoot
        val stem = "${comic.platform.name}-${comic.id}-${ProtocolCrypto.safeName(comic.title)}"
        var target = File(root, "$stem.pdf")
        val reserved = store.state.value.jobs.filter { it.id != initial.id && it.phase != Phase.COMPLETED }
            .mapTo(mutableSetOf()) { it.output }
        var suffix = 1
        while (target.exists() || target.path in reserved) target = File(root, "$stem (${suffix++}).pdf")
        // Persist the destination before the rename so process death cannot publish the same PDF twice.
        store.updateJob(initial.id) { it.copy(output = target.path) }
        store.flush()
        currentCoroutineContext().ensureActive()
        require(file.renameTo(target)) { "PDF 保存失败" }
        target
    }

    private suspend fun download(initial: DownloadTask) {
        val id = initial.id
        val work = File(filesDir, "downloads/$id").apply { mkdirs() }
        val p = store.state.value.settings
        try {
            val saved = File(initial.output)
            if (initial.pages.isNotEmpty() && saved.isFile && saved.canonicalFile.parentFile == store.pdfRoot.canonicalFile) {
                verifyPDF(saved, initial.pages.size)
                store.updateJob(id) { it.copy(phase = Phase.COMPLETED, rendered = initial.pages.size) }
                work.deleteRecursively()
                return
            }
            store.updateJob(id) { if (it.phase == Phase.QUEUED) it.copy(phase = Phase.PREPARING, error = "") else it }
            if (store.state.value.jobs.none { it.id == id && it.phase == Phase.PREPARING }) return
            val api = store.api(initial.owner, p)
            val comic=if(initial.comic.verified)initial.comic else api.detail(initial.comic).also{store.cache(initial.owner,it)}
            store.updateJob(id){it.copy(comic=comic)}
            val pages=initial.pages.ifEmpty{api.manifest(comic)}
            require(pages.isNotEmpty()) { "漫画没有可下载的页面" }
            store.saveSession(initial.owner, api)
            // Reconcile disk and checkpoint after an interrupted write before resuming.
            val done=pages.indices.filter{n->val o=BitmapFactory.Options().apply{inJustDecodeBounds=true};BitmapFactory.decodeFile(File(work,"$n.img").path,o);o.outWidth>0&&o.outHeight>0}.toSet()
            currentCoroutineContext().ensureActive()
            store.updateJob(id){if (it.phase == Phase.PREPARING) it.copy(phase=Phase.DOWNLOADING,pages=pages,done=done,rendered=0) else it}
            store.flush()
            val media = mediaClient(p)
            val meter=SpeedMeter()
            val sem = Semaphore(p.concurrency.coerceIn(1, 6))
            coroutineScope {
                pages.indices.filterNot { it in done }.map { index ->
                    launch {
                        sem.withPermit {
                            val temporary = File(work, "$index.part")
                            try {
                                store.media.download(pages[index].url, comic.platform, p, media, temporary)
                                ensureActive()
                                require(temporary.renameTo(File(work, "$index.img"))) { "缓存保存失败" }
                                val size=File(work,"$index.img").length()
                                store.updateJob(id) { task->
                                    val stats=meter.add(size,SystemClock.elapsedRealtime(),pages.size-task.done.size-1)
                                    val speed=stats?.let{android.text.format.Formatter.formatShortFileSize(this@DownloadService,it.first)+"/s · ≈ %d:%02d".format(it.second/60,it.second%60)}.orEmpty()
                                    task.copy(done=task.done+index,speed=speed)
                                }
                            } finally { temporary.delete() }
                        }
                    }
                }.joinAll()
            }
            currentCoroutineContext().ensureActive();store.updateJob(id){if (it.phase == Phase.DOWNLOADING) it.copy(phase=Phase.EXPORTING,rendered=0) else it}
            val metadata=File(store.pdfRoot,".${id}.meta.part")
            try {
                assemblePDF(work,comic,pages,metadata){n->store.updateJob(id){it.copy(rendered=n)}}
                currentCoroutineContext().ensureActive()
                verifyPDF(metadata, pages.size)
                currentCoroutineContext().ensureActive()
                val target = publishPDF(initial, comic, metadata)
                store.updateJob(id){it.copy(phase=Phase.COMPLETED,rendered=pages.size,output=target.path)}
                store.exportCopy(target)
                store.log("PDF 已保存：${target.name}")
                work.deleteRecursively()
            }finally{metadata.delete()}
        }catch(e:CancellationException){store.updateJob(id){if(it.phase in transferPhases)it.copy(phase=Phase.PAUSED)else it};throw e}catch(e:Exception){
            currentCoroutineContext().ensureActive()
            store.updateJob(id){if (it.phase in transferPhases || it.phase == Phase.QUEUED) it.copy(phase=Phase.FAILED,error=e.message?:"下载失败") else it}
            store.error(Section.DOWNLOADS,e)
        }
    }
}
fun decodePage(file: File,page: Page,platform: Platform): Bitmap {
    val o=BitmapFactory.Options().apply{inJustDecodeBounds=true};BitmapFactory.decodeFile(file.path,o);require(o.outWidth>0&&o.outHeight>0)
    var sample=1;while(o.outWidth/sample>2400 || o.outHeight/sample>16000 || o.outWidth.toLong()*o.outHeight/(sample*sample)>16_000_000)sample*=2
    // Descramble at original dimensions to keep slice boundaries exact; refuse unbounded allocations.
    val strips=if(platform==Platform.JM)ProtocolCrypto.strips(page.chapter.toIntOrNull()?:0,page.filename.substringBeforeLast('.'),page.scramble)else 0
    if(strips>0)require(o.outWidth.toLong()*o.outHeight<=36_000_000){"原始图片过大，无法安全解码"}
    val b=BitmapFactory.decodeFile(file.path,BitmapFactory.Options().apply{inSampleSize=if(strips>0)1 else sample})?:throw IOException("图片解码失败")
    if(strips==0)return b
    val out=Bitmap.createBitmap(b.width,b.height,Bitmap.Config.ARGB_8888);val canvas=Canvas(out)
    ProtocolCrypto.slices(b.height,strips).forEach{s->canvas.drawBitmap(b,Rect(0,s.source,b.width,s.source+s.height),Rect(0,s.destination,b.width,s.destination+s.height),null)};b.recycle()
    if(sample>1){val scaled=Bitmap.createScaledBitmap(out,out.width/sample,(out.height/sample).coerceAtLeast(1),true);out.recycle();return scaled};return out
}
// Image streams spill to a private temporary file; a long book does not retain every bitmap.
suspend fun assemblePDF(work: File,comic: Comic,pages: List<Page>,target: File,progress: (Int)->Unit){
    PDDocument(MemoryUsageSetting.setupTempFileOnly().setTempDir(work)).use{document->
        document.documentInformation.apply{title=comic.title;subject="${comic.platform.label} ${comic.id}";keywords=comic.tags.joinToString(",")}
        pages.forEachIndexed{index,page->
            currentCoroutineContext().ensureActive()
            val bitmap=decodePage(File(work,"$index.img"),page,comic.platform)
            try{bitmap.setHasAlpha(false);val sheet=PDPage(PDRectangle(bitmap.width.toFloat(),bitmap.height.toFloat()));document.addPage(sheet);val image=JPEGFactory.createFromImage(document,bitmap,0.94f);PDPageContentStream(document,sheet).use{it.drawImage(image,0f,0f,bitmap.width.toFloat(),bitmap.height.toFloat())}}finally{bitmap.recycle()}
            progress(index+1)
        }
        currentCoroutineContext().ensureActive();document.save(target)
    }
}
