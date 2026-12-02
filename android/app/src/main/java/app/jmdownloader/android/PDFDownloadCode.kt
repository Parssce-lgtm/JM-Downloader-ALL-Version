package app.jmdownloader.android

import com.ibm.icu.text.BreakIterator
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.io.ByteArrayOutputStream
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

    fun share(comics: List<Comic>): Share {
        require(comics.isNotEmpty()) { "请先选择漫画。" }
        val numbers = sortedSetOf<ULong>()
        val identifiers = sortedSetOf<String>()
        val seen = mutableSetOf<String>()
        for (comic in comics) {
            val id = comic.id.lowercase(Locale.ROOT)
            when (comic.platform) {
                Platform.JM -> {
                    val number = id.toULongOrNull()
                    require(id.matches(jmID) && number != null && number > 0uL) { missingSource }
                    numbers.add(number)
                }
                Platform.PICA -> {
                    require(id.matches(picaID)) { missingSource }
                    identifiers.add(id)
                }
            }
            seen.add("${comic.platform}:$id")
            require(seen.size <= maximumItems) { "一次最多分享 1000 部漫画。" }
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
        return Share("JM2." + output.toByteArray().toByteString().base64Url().trimEnd('='), seen.size)
    }

    fun decode(text: String): List<Comic> {
        require(text.length <= maximumLength && text.toByteArray().size <= maximumLength) { invalid }
        val code = text.filterNot(Char::isWhitespace)
        if (code.startsWith("JM2.")) return decodeCompact(decodeBase64(code.substring(4)))
        val parts = code.split('.', limit = 4)
        require(parts.size == 3) { invalid }
        require(parts[0] == "JMDL1") { if (parts[0].startsWith("JMDL")) unsupported else invalid }
        val data = decodeBase64(parts[1])
        require(data.toByteString().sha256().hex().take(32) == parts[2]) { invalid }
        val payload = try { JSONObject(String(data, Charsets.UTF_8)) } catch (_: Exception) { error(invalid) }
        val version = payload.opt("version")
        require(version is Number && version.toDouble() == version.toInt().toDouble() &&
            payload.opt("nonce") is String && validUUID(payload.getString("nonce"))) { invalid }
        require(version.toInt() == 1) { unsupported }
        val entries = payload.optJSONArray("comics")
        require(entries != null && entries.length() in 1..maximumItems) { invalid }
        return (0 until entries.length()).map { index ->
            val entry = entries.optJSONObject(index) ?: error(invalid)
            val platform = when (entry.opt("platform")) {
                "jmcomic" -> Platform.JM
                "picacg" -> Platform.PICA
                else -> error(invalid)
            }
            val id = (entry.opt("id") as? String)?.lowercase(Locale.ROOT) ?: error(invalid)
            require(if (platform == Platform.JM) id.matches(jmID) && id.any { it != '0' } else id.matches(picaID)) { invalid }
            val title = entry.opt("title") as? String ?: error(invalid)
            if (title.length > 300) {
                val characters = BreakIterator.getCharacterInstance(Locale.ROOT).apply { setText(title) }
                require(characters.next(301) == BreakIterator.DONE) { invalid }
            }
            Comic(id, title.trim().ifEmpty { "${platform.label} $id" }, platform)
        }.distinctBy { it.key }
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
