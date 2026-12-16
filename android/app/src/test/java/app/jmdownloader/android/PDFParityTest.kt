package app.jmdownloader.android

import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class PDFParityTest {
    @Test fun sharedProtocolVectors() {
        val data = checkNotNull(javaClass.getResourceAsStream("/DownloadCodeVectors.json"))
        val vectors = JSONArray(data.bufferedReader().use { it.readText() })
        assertTrue(vectors.length() > 0)
        val failures = mutableListOf<String>()
        for (index in 0 until vectors.length()) {
            val vector = vectors.getJSONObject(index)
            try {
                checkVector(vector)
            } catch (e: AssertionError) {
                failures += vector.getString("name") + ": " + e.message.orEmpty().take(100)
            } catch (e: Exception) {
                failures += vector.getString("name") + ": " + e.message
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    private fun checkVector(v: JSONObject) {
        fun strings(field: String) = v.getJSONArray(field).let { rows ->
            List(rows.length()) { rows.getString(it) }
        }
        val range = (1..v.optInt("rangeEnd", 0)).map { "jmcomic:$it" }
        val input = if (v.has("input")) (range + strings("input")).map { key ->
            Comic(key.substringAfter(':'), key, if (key.startsWith("jmcomic:")) Platform.JM else Platform.PICA)
        } else null
        if (!v.getBoolean("success")) {
            if (input != null) assertThrows(Exception::class.java) { PDFDownloadCode.share(input) }
            else assertThrows(Exception::class.java) { PDFDownloadCode.decode(v.getString("code")) }
            return
        }
        val code = v.getString("code")
        val decoded = PDFDownloadCode.decode(code)
        assertEquals(v.getInt("count"), decoded.size)
        assertEquals(range + strings("expected"), decoded.map {
            (if (it.platform == Platform.JM) "jmcomic:" else "picacg:") + it.id
        })
        if (v.has("titles")) assertEquals(strings("titles"), decoded.map { it.title })
        if (input != null) {
            val expected = PDFDownloadCode.Share(code, decoded.size)
            assertEquals(expected, PDFDownloadCode.share(input))
            assertEquals(expected, PDFDownloadCode.share(input.reversed().map { it.copy(title = "renamed") } + input.first()))
        }
        assertEquals(PDFDownloadCode.Share(v.optString("canonicalCode", code), decoded.size), PDFDownloadCode.share(decoded))
    }

    @Test fun limitUsesOriginalUtf8Bytes() {
        val code = "JM2.AQEAn0Ssag"
        val full = "\u00a0".repeat((PDFDownloadCode.maximumLength - code.length) / 2) + code
        assertEquals("1", PDFDownloadCode.decode(full).single().id)
        assertThrows(Exception::class.java) { PDFDownloadCode.decode(full + " ") }
    }

    @Test fun importFiltersCanonicalKeysAndResumesOriginalTask() {
        val pica = Comic("584A00FF0000000000000001", "p", Platform.PICA)
        fun jm(id: String) = Comic(id, "sample")
        val code = PDFDownloadCode.share((1..9).map { jm(it.toString()) } + jm("08") + pica).code
        val state = AppState(
            settings = Settings(downloadCodeEnabled = true, tagBlacklist = "filtered"),
            owner = "test", libraries = mapOf("test" to Library("test", Platform.JM,
                hidden = setOf("JM:003"), favorites = listOf(jm("004").copy(tags = listOf("filtered"))))),
            jobs = listOf(DownloadTask(owner = "test", comic = jm("002"), phase = Phase.EXPORTING),
                DownloadTask(owner = "test", comic = jm("02"), phase = Phase.FAILED),
                DownloadTask(owner = "test", comic = jm("005"), phase = Phase.PAUSED),
                DownloadTask(owner = "other", comic = jm("008"))),
            pdfBlacklist = mapOf("file" to jm("006"))
        )
        val plan = PDFDownloadCode.planImport(code, { state }, { listOf("JM:01", pica.key) }) { true }
        assertEquals(2, plan.saved)
        assertEquals(2, plan.running)
        assertEquals(3, plan.blocked)
        assertEquals(listOf("005", "7", "9"), plan.queue.getValue("test").map { it.id })
    }

    @Test fun importRejectsInvalidOrMissingAccountsBeforeEnqueue() {
        val jm = Comic("1", "a")
        val code = PDFDownloadCode.share(listOf(jm, Comic("aa".repeat(12), "b", Platform.PICA))).code
        val state = AppState(settings = Settings(downloadCodeEnabled = true), libraries = mapOf(
            "j" to Library("j", Platform.JM), "p" to Library("p", Platform.PICA)))
        val error = assertThrows(IllegalArgumentException::class.java) {
            PDFDownloadCode.planImport(code, { state }, { emptyList() }) { it == "j" }
        }
        assertTrue(error.message.orEmpty().contains("PicACG"))
        assertThrows(IllegalArgumentException::class.java) {
            PDFDownloadCode.planImport(code, { AppState() }, { throw AssertionError("disabled") }) { throw AssertionError("disabled") }
        }
        assertThrows(Exception::class.java) {
            PDFDownloadCode.planImport(code.dropLast(2), { state }, { emptyList() }) { throw AssertionError("corrupt") }
        }
        val both = PDFDownloadCode.planImport(code, { state }, { emptyList() }) { true }
        assertEquals(setOf("j", "p"), both.queue.keys)
    }

    @Test fun importSkipsExistingOutputFileWithoutLogin() {
        val output = File.createTempFile("jm-unit", ".pdf")
        try {
            val task = DownloadTask(owner = "j", comic = Comic("001", ""), phase = Phase.COMPLETED, output = output.path)
            val state = AppState(settings = Settings(downloadCodeEnabled = true), jobs = listOf(task))
            val plan = PDFDownloadCode.planImport("JM2.AQEAn0Ssag", { state }, { emptyList() }) { false }
            assertEquals(1, plan.saved)
            assertTrue(plan.queue.isEmpty())
        } finally {
            output.delete()
        }
    }

    @Test fun numericAliasesCountOnce() {
        val share = PDFDownloadCode.share(listOf("1", "01", "0001").map { Comic(it, it) })
        assertEquals("JM2.AQEAn0Ssag", share.code)
        assertEquals(1, share.count)
        assertEquals(share.count, PDFDownloadCode.decode(share.code).size)
    }

    @Test fun aliasesDoNotConsumeCapacity() {
        val full = (1..1000).map { Comic(it.toString(), "") }
        assertEquals(1000, PDFDownloadCode.share(full + Comic("0001", "")).count)
    }

    @Test fun compactCodesMatchPortableWireFormat() {
        val ids = listOf(123448, 234567, 345678, 456789, 567890, 678901, 789012, 890123, 901234)
        val comics = ids.map { Comic(it.toString(), "标题") }
        val expected = "JM2.CbjEB4_kBofkBofkBv3jBqPjBp_cBveVBudWANEKv0s"
        val share = PDFDownloadCode.share(comics.reversed() + comics)
        assertEquals(expected, share.code)
        assertEquals(9, share.count)
        assertEquals(comics.map { it.key }, PDFDownloadCode.decode(" \n$expected  ").map { it.key })
    }

    @Test fun unsignedNumbersAndPrefixCompressedPicacgIdsRoundTrip() {
        val comics = listOf(Comic("18446744073709551615", "JM"),
            Comic("584A00ff0000000000000001", "PicACG", Platform.PICA),
            Comic("584a00ff0000000000000002", "PicACG", Platform.PICA))
        val expected = "JM2.Af___________wECAFhKAP8AAAAAAAAAAQsCqdg8nA"
        assertEquals(expected, PDFDownloadCode.share(comics).code)
        assertEquals(comics.map { it.id.lowercase() }, PDFDownloadCode.decode(expected).map { it.id })
    }

    @Test fun acceptsLegacyJsonWithOriginalTitle() {
        val code = "JMDL1.eyJ2ZXJzaW9uIjoxLCJub25jZSI6IjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMSIsImNvbWljcyI6W3sicGxhdGZvcm0iOiJqbWNvbWljIiwiaWQiOiIxMjM0NDgiLCJ0aXRsZSI6IuaXp+S4i+i9veeggSJ9XX0=.316e16ac0dd0c51f2ab8603b54537ae1"
        assertEquals(Comic("123448", "旧下载码"), PDFDownloadCode.decode(code).single())
        assertThrows(Exception::class.java) { PDFDownloadCode.decode(code.dropLast(1)) }
    }

    @Test fun refusesMalformedSignedDataAndInvalidSelections() {
        fun signed(payload: ByteArray): String {
            val hash = payload.toByteString().sha256().toByteArray().copyOf(4)
            return "JM2." + (payload + hash).toByteString().base64Url().trimEnd('=')
        }
        listOf(byteArrayOf(0, 0), byteArrayOf(1, 0, 0), byteArrayOf(1, 1, 0, 42),
            byteArrayOf(0, 1, 12), byteArrayOf(1) + ByteArray(10) { -1 } + byteArrayOf(0)).forEach { bytes ->
            assertThrows(Exception::class.java) { PDFDownloadCode.decode(signed(bytes)) }
        }
        for (id in listOf("", "0", "+1", "18446744073709551616")) {
            assertThrows(Exception::class.java) { PDFDownloadCode.share(listOf(Comic(id, "本地"))) }
        }
        val many = (1..1000).map { Comic(it.toString(), "") }
        assertEquals(1000, PDFDownloadCode.decode(PDFDownloadCode.share(many).code).size)
        assertThrows(Exception::class.java) { PDFDownloadCode.share(many + Comic("1001", "")) }
    }

    @Test fun legacyFilenamesAndSharedIdentitySurviveCategorySwitches() {
        val original = LocalPDF(File("first.pdf"), "first", "123", emptyList(), 3, 100L, 0L)
        val duplicate = original.copy(file = File("copy.pdf"))
        val local = original.copy(file = File("local.pdf"), id = "")
        val other = original.copy(file = File("other.pdf"), id = "456")
        val files = listOf(original, duplicate, local, other)
        val marked = markedPDFKeys(files, setOf(duplicate.key, local.key))
        assertTrue(original.markKey in marked)
        val groups = pdfCategories(files, marked)
        assertEquals("置顶", groups.first().name)
        assertEquals(listOf(original, local), groups.first().files)
        assertEquals(listOf(other), groups.last().files)
        assertEquals(Platform.JM to "123", pdfIdentity("漫画 [JMComic 123] (2).pdf", ""))
        assertEquals(Platform.JM to "123", pdfIdentity("漫画 ［123］.pdf", ""))
        assertEquals(Platform.PICA to "584a00ff0000000000000001", pdfIdentity("PicACG-584A00ff0000000000000001-title.pdf", ""))
        assertNull(pdfIdentity("无编号.pdf", ""))
    }
}
