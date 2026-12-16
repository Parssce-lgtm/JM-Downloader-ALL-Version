package app.jmdownloader.android

import com.ibm.icu.text.BreakIterator
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import java.util.UUID

internal object PDFDownloadCode {
    const val maximumItems = 1000
    const val maximumLength = 2_000_000
    private const val invalid = "下载码无效或不完整，请重新复制完整下载码。"
    private const val unsupported = "此下载码来自较新的版本，请更新软件后重试。"
    private const val missingSource = "所选 PDF 包含没有有效来源编号的文件，请取消选择这些文件后重试。"
    private val jmID = Regex("[0-9]{1,20}")
    private val picaID = Regex("[0-9a-fA-F]{24}")
    private val base64 = Regex("[a-zA-Z0-9+/_-]*={0,2}")
    data class Share(val code: String, val count: Int)

    private fun jmNumber(id: String): ULong? =
        if (id.matches(jmID)) id.toULongOrNull()?.takeIf { it > 0uL } else null

    private fun canonicalID(platform: Platform, id: String): String? = when (platform) {
        Platform.JM -> jmNumber(id)?.toString()
        Platform.PICA -> id.takeIf { it.matches(picaID) }?.lowercase(Locale.ROOT)
    }

    // Scope alias matching to import. Retain the key used by the existing file/task.
    fun importKey(key: String): String {
        val platform = when (key.substringBefore(':')) {
            "JM" -> Platform.JM
            "PICA" -> Platform.PICA
            else -> return key
        }
        val id = canonicalID(platform, key.substringAfter(':')) ?: return key
        return "${platform.name}:$id"
    }

    fun share(comics: List<Comic>): Share {
        require(comics.isNotEmpty()) { "请先选择漫画。" }
        val numbers = sortedSetOf<ULong>()
        val identifiers = sortedSetOf<String>()
        for (comic in comics) {
            when (comic.platform) {
                Platform.JM -> numbers.add(requireNotNull(jmNumber(comic.id)) { missingSource })
                Platform.PICA -> identifiers.add(requireNotNull(canonicalID(comic.platform, comic.id)) { missingSource })
            }
            require(numbers.size + identifiers.size <= maximumItems) { "一次最多分享 1000 部漫画。" }
        }
        val output = ByteArrayOutputStream()
        output.writeNumber(numbers.size.toULong())
        var previousNumber = 0uL
        for (number in numbers) {
            output.writeNumber(number - previousNumber)
            previousNumber = number
        }
        output.writeNumber(identifiers.size.toULong())
        var previous = byteArrayOf()
        for (id in identifiers) {
            val current = id.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            var prefix = 0
            while (prefix < previous.size && previous[prefix] == current[prefix]) prefix++
            output.write(prefix)
            output.write(current, prefix, current.size - prefix)
            previous = current
        }
        val hash = output.toByteArray().toByteString().sha256()
        output.write(hash.toByteArray(), 0, 4)
        return Share("JM2." + output.toByteArray().toByteString().base64Url().trimEnd('='), numbers.size + identifiers.size)
    }

    fun decode(text: String): List<Comic> = parse(text).comics

    private data class Decoded(val comics: List<Comic>, val compact: Boolean)

    private fun parse(text: String): Decoded {
        require(text.length <= maximumLength && text.toByteArray().size <= maximumLength) { invalid }
        val code = text.filterNot(::protocolSpace)
        if (code.startsWith("JM2.")) return Decoded(decodeCompact(decodeBase64(code.substring(4))), compact = true)
        val parts = code.split('.', limit = 4)
        require(parts.size == 3) { invalid }
        require(parts[0] == "JMDL1") { if (parts[0].startsWith("JMDL")) unsupported else invalid }
        val data = decodeBase64(parts[1])
        require(data.toByteString().sha256().hex().take(32) == parts[2]) { invalid }
        val payload = try { legacyObject(data) } catch (_: Exception) { error(invalid) }
        val version = payload.opt("version")
        require(version is Number && version.toDouble() == version.toInt().toDouble() &&
            payload.opt("nonce") is String && validUUID(payload.getString("nonce"))) { invalid }
        require(version.toInt() == 1) { unsupported }
        val entries = payload.optJSONArray("comics")
        require(entries != null && entries.length() in 1..maximumItems) { invalid }
        val comics = (0 until entries.length()).map { index ->
            val entry = entries.optJSONObject(index) ?: error(invalid)
            val platform = when (entry.opt("platform")) {
                "jmcomic" -> Platform.JM
                "picacg" -> Platform.PICA
                else -> error(invalid)
            }
            val id = canonicalID(platform, entry.opt("id") as? String ?: error(invalid)) ?: error(invalid)
            val title = entry.opt("title") as? String ?: error(invalid)
            require(Charsets.UTF_8.newEncoder().canEncode(title)) { invalid }
            if (title.length > 300) {
                val characters = BreakIterator.getCharacterInstance(Locale.ROOT).apply { setText(title) }
                require(characters.next(301) == BreakIterator.DONE) { invalid }
            }
            Comic(id, title.trim(::protocolSpace).ifEmpty { "${platform.label} $id" }, platform)
        }.distinctBy { it.key }
        return Decoded(comics, compact = false)
    }

    // Unicode White_Space includes NEL but excludes Java's U+001C..U+001F.
    private fun protocolSpace(c: Char) = c == '\u0085' || (c.isWhitespace() && c !in '\u001c'..'\u001f')

    private val primitive = Regex("""true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?""")

    private fun legacyObject(data: ByteArray): JSONObject {
        val text = data.decodeToString(throwOnInvalidSequence = true)
        // Android's JSONTokener also accepts JavaScript literals, comments and
        // trailing text. Reject these and cap nesting before recursive parsing.
        var quoted = false
        var escaped = false
        var depth = 0
        var index = 0
        while (index < text.length) {
            val c = text[index++]
            if (quoted) {
                require(c >= ' ') { invalid }
                if (escaped) {
                    require(c in "\"\\/bfnrtu") { invalid }
                    escaped = false
                } else if (c == '\\') escaped = true
                else if (c == '"') quoted = false
            } else when (c) {
                '"' -> quoted = true
                '{', '[' -> require(++depth <= 64) { invalid }
                '}', ']' -> require(--depth >= 0) { invalid }
                ' ', '\t', '\r', '\n', ',', ':' -> Unit
                else -> {
                    val start = index - 1
                    while (index < text.length && text[index] !in " \t\r\n,]}") index++
                    require(primitive.matches(text.substring(start, index))) { invalid }
                }
            }
        }
        require(!quoted && depth == 0) { invalid }
        val tokens = JSONTokener(text)
        val obj = tokens.nextValue() as? JSONObject ?: error(invalid)
        require(tokens.nextClean() == '\u0000') { invalid }
        return obj
    }

    private fun decodeBase64(value: String): ByteArray {
        require(base64.matches(value)) { invalid }
        val unpadded = value.trimEnd('=')
        val paddedSize = (unpadded.length + 3) / 4 * 4
        require(unpadded.length % 4 != 1 && (value.length == unpadded.length || value.length <= paddedSize)) { invalid }
        return value.decodeBase64()?.toByteArray() ?: error(invalid)
    }

    private fun validUUID(value: String): Boolean =
        value.length == 36 && runCatching { UUID.fromString(value).toString().equals(value, ignoreCase = true) }.getOrDefault(false)

    data class ImportPlan(val queue: Map<String, List<Comic>>, val saved: Int, val blocked: Int, val running: Int)

    // Keep validation independent of the service. No partial enqueue on a late error.
    fun planImport(input: String, state: () -> AppState, localKeys: () -> Collection<String>, selected:Set<String>?=null,
                   signedIn: (String) -> Boolean): ImportPlan {
        require(state().settings.downloadCodeEnabled) { "请先在开发者功能中开启下载码分享。" }
        val (all, compact) = parse(input)
        val comics=if(selected==null)all else all.filter{it.key in selected}
        require(comics.isNotEmpty()){invalid}
        val downloaded = localKeys().mapTo(mutableSetOf(), ::importKey)
        val snapshot = state()
        require(snapshot.settings.downloadCodeEnabled) { "请先在开发者功能中开启下载码分享。" }
        snapshot.jobs.filter { it.phase == Phase.COMPLETED && File(it.output).isFile }
            .mapTo(downloaded) { importKey(it.comic.key) }
        val active = snapshot.jobs.filter { it.phase == Phase.QUEUED || it.phase in transferPhases }
            .mapTo(mutableSetOf()) { importKey(it.comic.key) }
        val owners = comics.filterNot { it.key in downloaded || it.key in active }.map { it.platform }.distinct().associateWith { platform ->
            val accounts = snapshot.libraries.filterValues { it.platform == platform }.keys
            (listOf(snapshot.owner) + accounts.sorted()).distinct().firstOrNull { it in accounts && signedIn(it) }
        }
        val missing = owners.filterValues { it == null }.keys.map { it.label }.sorted()
        require(missing.isEmpty()) { "请先登录 " + missing.joinToString("、") + "，再导入下载码。" }
        val restrictions = owners.values.filterNotNull().associateWith { owner ->
            snapshot.blacklistedKeys(owner).mapTo(mutableSetOf(), ::importKey)
        }
        val known = owners.values.filterNotNull().associateWith { owner ->
            val library = snapshot.libraries.getValue(owner)
            (library.recommendations + library.favorites).associateBy { importKey(it.key) }
        }
        val jobs = snapshot.jobs.associateBy { it.owner to importKey(it.comic.key) }
        val queue = mutableMapOf<String, MutableList<Comic>>()
        var saved = 0
        var blocked = 0
        var running = 0
        for (comic in comics) {
            if (comic.key in downloaded) { saved++; continue }
            if (comic.key in active) { running++; continue }
            val owner = checkNotNull(owners[comic.platform])
            val old = jobs[owner to comic.key]?.comic
            val cached = known.getValue(owner)[comic.key] ?: old
            if (comic.key in restrictions.getValue(owner) || TextMatch.blocked(comic, snapshot.settings) ||
                (cached != null && TextMatch.blocked(cached, snapshot.settings))) {
                blocked++
                continue
            }
            // Reuse the original task slot on resume, including a legacy alias.
            val id = old?.id ?: comic.id
            val row = if (compact) cached ?: comic else comic
            queue.getOrPut(owner) { mutableListOf() } += row.copy(id = id)
        }
        return ImportPlan(queue, saved, blocked, running)
    }

    private fun decodeCompact(data: ByteArray): List<Comic> {
        require(data.size >= 6) { invalid }
        val payload = data.copyOf(data.size - 4)
        val hash = payload.toByteString().sha256()
        require((0..3).all { data[payload.size + it] == hash[it] }) { invalid }
        val reader = Reader(payload)
        val comics = mutableListOf<Comic>()
        var number = 0uL
        repeat(reader.count()) {
            val delta = reader.number()
            require(delta > 0uL && delta <= ULong.MAX_VALUE - number) { invalid }
            number += delta
            comics += Comic(number.toString(), "${Platform.JM.label} $number", Platform.JM)
        }
        val picaCount = reader.count()
        require(comics.size + picaCount in 1..maximumItems) { invalid }
        var previous = ""
        repeat(picaCount) {
            val prefix = reader.byte()
            require(prefix < 12 && prefix * 2 <= previous.length) { invalid }
            val suffix = ByteArray(12 - prefix) { reader.byte().toByte() }.toByteString().hex()
            val id = previous.take(prefix * 2) + suffix
            require(id > previous) { invalid }
            comics += Comic(id, "${Platform.PICA.label} $id", Platform.PICA)
            previous = id
        }
        require(reader.atEnd) { invalid }
        return comics
    }

    private fun ByteArrayOutputStream.writeNumber(number: ULong) {
        var value = number
        do {
            val low = (value and 127uL).toInt()
            value = value shr 7
            write(if (value == 0uL) low else low or 128)
        } while (value != 0uL)
    }

    private class Reader(private val bytes: ByteArray) {
        var offset = 0
            private set
        val atEnd get() = offset == bytes.size
        fun byte(): Int {
            require(!atEnd) { invalid }
            return bytes[offset++].toInt() and 255
        }
        fun count(): Int {
            val count = number()
            require(count <= maximumItems.toULong()) { invalid }
            return count.toInt()
        }
        fun number(): ULong {
            var result = 0uL
            for (shift in 0..63 step 7) {
                val byte = byte()
                require(shift < 63 || byte <= 1) { invalid }
                result = result or ((byte and 127).toULong() shl shift)
                if (byte < 128) return result
            }
            error(invalid)
        }
    }
}
