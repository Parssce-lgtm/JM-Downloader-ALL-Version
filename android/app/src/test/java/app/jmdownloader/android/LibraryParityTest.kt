package app.jmdownloader.android

import java.io.File
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LibraryParityTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun persistentSearchResumesTheLastPageAndIsScopedToAccountAndQuery() {
        val directory = temporary.newFolder()
        val query = Query.parse("#純愛＋彩漫")
        val result = SearchState("纯爱+彩漫", listOf(Comic("1", "标题")), 3, more = true, emptyBatches = 2)
        val cache = ComicSearchCache(directory)
        cache.save("JM:a", query, result, cache.revision)
        val reopened = ComicSearchCache(directory)
        assertEquals(result, reopened.load("JM:a", Query.parse("彩漫+纯爱"), result.query))
        assertNull(reopened.load("JM:b", query, result.query))
        assertNull(reopened.load("JM:a", Query.Text("纯爱"), result.query))
        val row = reopened.entries().single()
        assertEquals(File(directory, "${row.id}.json").length(), row.bytes)
        val staleRevision = reopened.revision
        reopened.remove(row.id)
        reopened.save("JM:a", query, result, staleRevision)
        assertTrue(reopened.entries().isEmpty())
    }

    @Test fun oldBlacklistKeysAndLocalCopiesMergeAcrossSnapshotUpgrades() {
        val older = Comic("1", "旧记录")
        val local = LocalPDF(File("import.pdf"), "本地", "", emptyList(), 1, 150, 1)
        val s = AppState(owner = "JM:a", libraries = mapOf("JM:a" to Library("a", Platform.JM,
            favorites = listOf(older), hidden = setOf(older.key), disliked = setOf("JM:2"))),
            pdfBlacklist = mapOf("online.pdf" to older, local.key to local.asBlacklistComic()),
            settings = Settings(downloadCodeEnabled = true, favoritesCategorized = true, recommendationsCategorized = true))
        val restored = SnapshotCodec.decode(SnapshotCodec.encode(s))
        assertEquals(s, restored)
        assertEquals(setOf("JM:1", "JM:2", local.asBlacklistComic().key), restored.blacklistedKeys)
        assertEquals(3, restored.blacklistEntries().size)
        assertEquals(setOf(older.key, local.asBlacklistComic().key), restored.blacklistedKeys("JM:b"))
    }

    @Test fun sixHourWindowIncludesEmptySuccessfulLoadsAndUpgradesExistingFavorites() {
        val now = 30_000_000L
        val lib = Library("a", Platform.JM, favoritesLoadedAt = now, recommendationsLoadedAt = now)
        assertTrue(lib.isFresh(Section.RECOMMENDATIONS, now + 1))
        assertFalse(lib.copy(favoritesLoadedAt = 0).isFresh(Section.RECOMMENDATIONS, now))
        assertFalse(lib.isFresh(Section.FAVORITES, now + 6 * 3_600_000L))
        val legacy = JSONObject().put("username", "a").put("platform", "JM")
            .put("favorites", JSONArray().put(comicJson(Comic("1", "已缓存"))))
        val state = SnapshotCodec.decode(JSONObject().put("libraries", JSONObject().put("JM:a", legacy)))
        val upgraded = state.libraries.getValue("JM:a")
        assertTrue(upgraded.isFresh(Section.FAVORITES))
        assertFalse(upgraded.isFresh(Section.RECOMMENDATIONS))
        assertEquals(state, SnapshotCodec.decode(SnapshotCodec.encode(state)))
    }

    @Test fun previousDefaultHostsMigrateAndCustomHostsRemainInOrder() {
        assertTrue(retryableStatus(404))
        val legacy = "www.cdnhjk.net,www.cdngwc.cc,www.cdngwc.net,www.cdngwc.club"
        assertEquals("www.cdngwc.net", Settings(jmHosts = legacy).apiHosts(Platform.JM).first())
        assertEquals(listOf("b.example", "a.example"), Settings(jmHosts = "b.example,a.example").apiHosts(Platform.JM))
    }

    @Test fun incompletePunctuatedTitlesSearchFragmentsAndDiscardUnrelatedHits() = runBlocking {
        assertTrue(TextMatch.titleMatches("名偵探・柯南", "侦柯南"))
        assertFalse(TextMatch.titleMatches("侦abcdef柯南", "侦柯南"))
        val server = MockWebServer()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val url = request.requestUrl!!
                val data = when (url.encodedPath) {
                    "/search" -> {
                        val rows = if (url.queryParameter("search_query") == "南")
                            JSONArray().put(JSONObject().put("id", "1").put("name", "名偵探・柯南"))
                                .put(JSONObject().put("id", "2").put("name", "南极")) else JSONArray()
                        JSONObject().put("total", rows.length()).put("content", rows)
                    }
                    "/album" -> {
                        assertEquals("1", url.queryParameter("id"))
                        JSONObject().put("id", "1").put("name", "名偵探・柯南").put("tags", JSONArray())
                    }
                    else -> error("unexpected request")
                }
                return MockResponse().setBody(JSONObject().put("code", 200).put("data", data).toString())
            }
        }
        server.start()
        try {
            val api = ComicApi(Platform.JM, Settings(jmHosts = "test.example"), testBase = server.url("/").toString().trimEnd('/'))
            assertEquals(listOf("1"), api.search(Query.Text("侦柯南"), 1) {}.comics.map { it.id })
        } finally { server.shutdown() }
    }

    @Test fun endpoint404TriesNextConfiguredRoute() = runBlocking {
        val server = MockWebServer()
        server.enqueue(MockResponse().setResponseCode(404))
        server.enqueue(MockResponse().setBody("""{"code":200,"data":{"comics":{"total":0,"pages":1,"docs":[]}}}"""))
        server.start()
        try {
            val api = ComicApi(Platform.PICA, Settings(picaHost = "one.example,two.example"),
                testBase = server.url("/").toString().trimEnd('/'))
            assertTrue(api.searchPage("plain").comics.isEmpty())
            assertEquals(2, server.requestCount)
        } finally { server.shutdown() }
    }
}
