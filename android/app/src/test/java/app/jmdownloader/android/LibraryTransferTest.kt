package app.jmdownloader.android

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class LibraryTransferTest {
    private val local = AppState(owner = "fixture-account", libraries = mapOf("fixture-account" to Library("mock",Platform.JM)))
    @Test fun swiftArchiveCanRoundTripWithoutCredentials() {
        val input = """{"version":1,"format":"JM-Library","platform":"jmcomic","authors":["test"],
            "blocked":["jmcomic:12"],"pinned":["jmcomic:1"],"collections":{"C":["jmcomic:1"]},
            "reading":{"local [JMComic 1].pdf":{"visit":{"date":812345600.5,"page":4},"bookmarks":{"4":"📚"}}},
            "options":{"appearance":"深色","brightness":2,"thumbnails":true,"categorized":true,
            "titleBlacklist":"word","tagBlacklist":"","language":"zh-Hans","hideDeleted":true,
            "rememberPage":true,"concurrency":5,"hideCompleted":false,"favoritesCategorized":false,"recommendationsCategorized":false}}"""
        val result = LibraryTransfer.merge(local,input)
        assertTrue("JM:1" in result.favoritePDFs)
        assertTrue("JM:12" in result.blacklistedKeys)
        assertEquals(4, result.transfer.initial(LocalPDF(File("renamed [JMComic 1].pdf"),"", "1",emptyList(),8,0,0)))
        assertEquals(2,result.settings.brightness)
        val short = LocalPDF(File("renamed [JMComic 1].pdf"), "", "1", emptyList(), 3, 0, 0)
        assertEquals(2, result.transfer.initial(short))
        assertEquals(0, result.transfer.copy(rememberPage = false).initial(short))
        val another = result.copy(owner = "other", libraries = mapOf("other" to Library("other", Platform.JM)))
        assertTrue(JSONObject(LibraryTransfer.encode(another)).strings("authors").isEmpty())
        assertEquals(result,SnapshotCodec.decode(SnapshotCodec.encode(result)))
        val text = LibraryTransfer.encode(result)
        assertFalse("fixture-account" in text || "password" in text || "token" in text)
        assertEquals("📚",JSONObject(text).getJSONObject("reading").getJSONObject("local [JMComic 1].pdf").getJSONObject("bookmarks").getString("4"))
        assertEquals(result,LibraryTransfer.merge(result,text))
        assertEquals(listOf("test"),JSONObject(text).strings("authors"))
    }

    @Test fun malformedBackupsAndWrongPlatformAreRejected() {
        val text = LibraryTransfer.encode(local)
        assertThrows(Exception::class.java) { LibraryTransfer.merge(local, text.replace("jmcomic","picacg")) }
        assertThrows(Exception::class.java) { LibraryTransfer.merge(local, "{}") }
        val malformed = JSONObject(text).put("reading",JSONObject().put("../unsafe.pdf", JSONObject()))
        assertThrows(Exception::class.java) { LibraryTransfer.merge(local,malformed.toString()) }
    }
}
