package app.jmdownloader.android

import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import kotlinx.coroutines.*

data class ReaderPrefs(
    val mode: Int = 0, val spread: Boolean = false, val trim: Boolean = false,
    val enhance: Boolean = false, val contrast: Float = 1f, val scrub: Boolean = true,
    val speed: Float = 42f, val incognito: Boolean = false
) {
    fun json() = JSONObject().put("mode", mode).put("spread", spread).put("trim", trim)
        .put("enhance", enhance).put("contrast", contrast.toDouble()).put("scrub", scrub)
        .put("speed", speed.toDouble()).put("incognito", incognito)
    companion object {
        fun parse(o: JSONObject) = ReaderPrefs(o.optInt("mode").coerceIn(0,2), o.optBoolean("spread"),
            o.optBoolean("trim"), o.optBoolean("enhance"), o.optDouble("contrast",1.0).toFloat().coerceIn(.6f,1.6f),
            o.optBoolean("scrub",true), o.optDouble("speed",42.0).toFloat().coerceIn(10f,200f),o.optBoolean("incognito"))
    }
}

data class BookInfo(val title: String, val writer: String, val series: String, val tags: List<String>, val cover:Int=0) {
    fun json() = JSONObject().put("title", title).put("writer", writer).put("series",series).put("tags", JSONArray(tags)).put("cover",cover)
    companion object { fun parse(o: JSONObject) = BookInfo(o.optString("title"), o.optString("writer"),o.optString("series"),o.strings("tags"),o.optInt("cover")) }
}
data class Subscription(val ids: Set<String>, val auto: Boolean, val fresh: List<Comic> = emptyList(), val checked: Long = 0) {
    fun json() = JSONObject().put("ids",JSONArray(ids)).put("auto",auto).put("fresh",JSONArray(fresh.map(::comicJson))).put("checked",checked)
    companion object { fun parse(o: JSONObject) = Subscription(o.stringSet("ids"), o.optBoolean("auto"),
        o.optJSONArray("fresh")?.objects()?.map(::readComic).orEmpty(),o.optLong("checked")) }
}
private fun <T> JSONObject.decodeMap(name: String, read: (JSONObject) -> T): Map<String,T> {
    val data = optJSONObject(name) ?: return emptyMap()
    return data.keys().asSequence().associateWith { read(data.getJSONObject(it)) }
}

data class ShelfData(
    val reader: ReaderPrefs = ReaderPrefs(), val metadata: Map<String,BookInfo> = emptyMap(),
    val privateKeys: Set<String> = emptySet(), val subscriptions: Map<String,Subscription> = emptyMap(),
    val recentCodes: List<String> = emptyList(),
    val syncUri: String = "", val exportUri: String = ""
) {
    fun json() = JSONObject().put("reader",reader.json()).put("metadata", JSONObject(metadata.mapValues { it.value.json() }))
        .put("private", JSONArray(privateKeys)).put("subscriptions", JSONObject(subscriptions.mapValues { it.value.json() }))
        .put("codes",JSONArray(recentCodes)).put("sync",syncUri).put("export",exportUri)
    companion object {
        fun parse(o: JSONObject): ShelfData {
            return ShelfData(ReaderPrefs.parse(o.optJSONObject("reader") ?: JSONObject()), o.decodeMap("metadata",BookInfo::parse),
                o.stringSet("private"), o.decodeMap("subscriptions",Subscription::parse),
                o.strings("codes"),o.optString("sync"),o.optString("export"))
        }
    }
}

fun AppStore.editShelf(edit: (ShelfData)->ShelfData) { change { it.copy(shelf=edit(it.shelf)) }; persist() }
fun AppStore.editTransfer(edit: (TransferExtras)->TransferExtras) { change { it.copy(transfer=edit(it.transfer)) }; persist() }
fun AppStore.editSettings(edit: (Settings)->Settings) { change { it.copy(settings=edit(it.settings)) }; persist() }
fun TransferExtras.withBookmark(key:String, index:Int, text:String?):TransferExtras {
    val row=reading[key] ?: PortableVisit(null,0.0, emptyMap())
    val next=row.copy(notes=if(text==null) row.notes-index else row.notes+(index to text))
    return copy(reading=if(next.page==null && next.notes.isEmpty()) reading-key else reading+(key to next))
}
fun TransferExtras.clearHistory(keys:Set<String>):TransferExtras = copy(reading=reading.mapNotNull { (key,row) ->
    when { key !in keys -> key to row; row.notes.isEmpty() -> null; else -> key to row.copy(page=null,date=0.0,monthlySeconds=emptyMap()) }
}.toMap())
fun TransferExtras.recordKey(pdf:LocalPDF):String {
    if(pdf.key in reading || pdf.id.isBlank())return pdf.key
    return byComic[pdf.platform to pdf.id] ?: pdf.key
}
fun TransferExtras.visit(pdf:LocalPDF): PortableVisit? = reading[recordKey(pdf)]

enum class ReadStatus(val label:String) { NEW("未读"), ACTIVE("阅读中"), DONE("已读完") }
fun readStatus(index:Int?, count:Int):ReadStatus = when {
    index==null || index<0 || count<1 -> ReadStatus.NEW
    index>=count-1 || (index>=2 && count-1-index<=5) -> ReadStatus.DONE
    else -> ReadStatus.ACTIVE
}
fun canContinue(index:Int?, count:Int) = index!=null && index>=2 && readStatus(index,count)==ReadStatus.ACTIVE
fun LocalPDF.withInfo(info:BookInfo?) = if(info==null) this else copy(title=info.title.ifBlank { title },tags=info.tags,coverIndex=info.cover.coerceIn(0,(pages-1).coerceAtLeast(0)))
fun LocalPDF.info() = BookInfo(title,Regex("""^[\[【]([^\]】]+)""").find(title)?.groupValues?.get(1).orEmpty(),"",tags)
fun LocalPDF.smartGroup(info:BookInfo?,mode:Int=0):String {
    val data=info ?: this.info()
    if(mode==2)return data.writer.trim()
    val stripped=title.replace(Regex("""(?i)\[[^]]*(?:汉化|翻译|漢化|翻譯|中文|英文|digital|english|原版|修正版)[^]]*]"""),"")
        .replace(Regex("""(?:汉化版|漢化版|原版|修正版|中文版|英文版|无修正|無修正)\s*$"""),"").trim()
    if(mode==1)return stripped
    val name=data.series.ifBlank { stripped.replace(Regex("""(?i)\s*(?:vol\.?|ch\.?|第)?\s*\d+\s*[卷話话部集篇册]?\s*$"""),"").trim() }
    return listOf(data.writer,name).filter { it.isNotBlank() }.joinToString(" · ")
}
data class BookFilter(val include:String="",val exclude:String="",val min:String="",val max:String="",val status:ReadStatus?=null,
                      val platform:Platform?=null,val writer:String="",val language:String="",val minMB:String="",val maxMB:String="") {
    fun accepts(pdf:LocalPDF, visit:PortableVisit?, info:BookInfo?):Boolean {
        if(platform!=null && (pdf.id.isEmpty() || pdf.platform!=platform)) return false
        if(pdf.pages !in (min.toIntOrNull()?:0)..(max.toIntOrNull()?:Int.MAX_VALUE)) return false
        if(status!=null && readStatus(visit?.page,pdf.pages)!=status) return false
        val size=pdf.bytes/1_000_000.0
        if(size<(minMB.toDoubleOrNull()?:0.0) || size>(maxMB.toDoubleOrNull()?:Double.MAX_VALUE))return false
        val text=pdf.tags+pdf.title+(info?:pdf.info()).writer
        if(listOf(writer,language).filter{it.isNotBlank()}.any { query->text.none{TextMatch.normalize(it).contains(TextMatch.normalize(query))} })return false
        val words=pdf.tags.map(TextMatch::normalize)
        return TextMatch.tokens(include).all { it in words } && TextMatch.tokens(exclude).none { it in words }
    }
}

internal const val trashLifetime=30L*24*60*60*1000
// One directory per deletion. Original names survive collisions, and deletion times
// are independent of the document's modification time.
class ShelfTrash(private val root:File) {
    private val bin=File(root,".recycle")
    private fun child(file:File,parent:File)= file.canonicalFile.parentFile==parent.canonicalFile && file.name==file.canonicalFile.name
    fun move(file:File, now:Long=System.currentTimeMillis()):Boolean {
        require(child(file,root) && file.extension.equals("pdf",true) && file.isFile)
        val slot=File(bin,"$now-${java.util.UUID.randomUUID()}")
        check(child(bin,root) && slot.mkdirs())
        return file.renameTo(File(slot,file.name)).also { if(!it) slot.delete() }
    }
    fun contents(now:Long=System.currentTimeMillis()):List<File> {
        if(!child(bin,root)) return emptyList()
        return bin.listFiles().orEmpty().flatMap { slot ->
            val date=slot.name.substringBefore('-').toLongOrNull() ?: return@flatMap emptyList()
            if(!child(slot,bin)) return@flatMap emptyList()
            slot.listFiles().orEmpty().filter { it.isFile && it.extension.equals("pdf",true) && child(it,slot) }
                .filter { if(now-date>=trashLifetime) !it.delete() else true }.also { if(it.isEmpty())slot.delete() }
        }.sortedByDescending { it.parentFile?.name }
    }
    fun take(file:File, restore:Boolean):File? {
        val slot=requireNotNull(file.parentFile)
        require(child(bin,root) && child(slot,bin) && child(file,slot) && file.isFile && file.extension.equals("pdf",true))
        val dest=File(root,file.name)
        if(restore) { require(!dest.exists()) { "存在同名文件，请先更名" }; check(file.renameTo(dest)) }
        else check(file.delete())
        slot.delete()
        return if(restore) dest else null
    }
}
suspend fun duplicateGroups(files: List<LocalPDF>):List<List<LocalPDF>> = withContext(Dispatchers.IO) {
    val buffer=ByteArray(128*1024)
    files.groupBy { it.bytes }.values.filter { it.size>1 }.flatMap { entries ->
        entries.groupBy { pdf ->
            val hash=MessageDigest.getInstance("SHA-256")
            pdf.file.inputStream().use { stream ->
                while(true) { ensureActive();val read=stream.read(buffer);if(read<0) break;hash.update(buffer,0,read) }
            }
            hash.digest().toList()
        }.values.filter { it.size>1 }
    }
}

