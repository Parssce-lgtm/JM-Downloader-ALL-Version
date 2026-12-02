package app.jmdownloader.android

import okio.ByteString.Companion.toByteString
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class PDFParityTest {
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
