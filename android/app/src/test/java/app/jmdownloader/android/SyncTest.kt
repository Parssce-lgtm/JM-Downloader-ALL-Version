package app.jmdownloader.android

import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class SyncTest {
    private fun pdf(name: String, tags: List<String>) = LocalPDF(File("/library/$name.pdf"), name, name, tags, 3, 500, 1)

    @Test fun categoriesMergeScriptsSkipEventTagsAndAssignEachBookOnce() {
        val files = listOf(pdf("a", listOf("C100", "劇情")), pdf("b", listOf("剧情", "彩漫")), pdf("c", listOf("C101")))
        val groups = pdfCategories(files, emptySet())
        assertTrue(groups.first().favorite)
        assertEquals(listOf("a", "b"), groups.first { TextMatch.normalize(it.name) == "剧情" }.files.map { it.id })
        assertEquals(listOf("c"), groups.first { it.name == "未分类" }.files.map { it.id })
        assertEquals(files.map { it.key }.sorted(), groups.flatMap { it.files }.map { it.key }.sorted())
    }

    @Test fun favoritesStayFirstAndNeverDuplicateOtherCategories() {
        val files = listOf(pdf("a", listOf("剧情")), pdf("b", listOf("剧情")))
        val groups = pdfCategories(files, setOf(files.first().key))
        assertEquals(listOf(files.first()), groups.first().files)
        assertEquals(listOf(files.last()), groups.drop(1).flatMap { it.files })
    }

    @Test fun upgradeDefaultsAndNewPreferencesSurviveRestart() {
        val legacy = SnapshotCodec.decode(JSONObject("{\"settings\":{\"preview\":false},\"libraries\":{},\"jobs\":[]}"))
        assertEquals(3, legacy.settings.brightness)
        val state = legacy.copy(settings = legacy.settings.copy(thumbnails = true, pdfCategories = true, onlinePreview = true, brightness = 2),
            pinnedPDFs = setOf("a.pdf"), favoritePDFs = setOf("b.pdf"))
        assertEquals(state, SnapshotCodec.decode(SnapshotCodec.encode(state)))
    }

    @Test fun failedRoutesCoolDownAndSuccessfulAlternativeStaysPreferred() {
        val routes = RouteHealth()
        routes.failure("a.example")
        assertEquals(listOf("b.example", "a.example"), routes.order(listOf("a.example", "b.example")))
        routes.success("b.example")
        assertEquals("b.example", routes.order(listOf("a.example", "b.example"), "a.example").first())
    }

    @Test fun mediaAlternativesPreservePathAndDoNotRewriteUnknownServers() {
        val jm = mediaAlternatives("https://cdn-msp.jmapiproxy1.cc/media/photos/12/p.jpg", Platform.JM)
        assertTrue(jm.size > 1)
        assertTrue(jm.all { it.endsWith("/media/photos/12/p.jpg") })
        val pica = mediaAlternatives("https://storage-b.picacomic.com/static/tobeimg/a.jpg", Platform.PICA)
        assertTrue(pica.size > 1)
        assertEquals("https://img.picacomic.com/a.jpg", pica.first())
        assertEquals(listOf("https://example.com/private/a.jpg"), mediaAlternatives("https://example.com/private/a.jpg", Platform.PICA))
    }

    @Test fun apiServerFailureTriesNextConfiguredRoute() = runBlocking {
        val server = MockWebServer()
        server.enqueue(MockResponse().setResponseCode(503))
        server.enqueue(MockResponse().setBody("{\"code\":200,\"data\":{\"total\":0,\"content\":[]}}"))
        server.start()
        try {
            val api = ComicApi(Platform.JM, Settings(jmHosts = "first.example,second.example"), testBase = server.url("/").toString().trimEnd('/'))
            assertTrue(api.searchPage("test").comics.isEmpty())
            assertEquals(2, server.requestCount)
        } finally { server.shutdown() }
    }

    @Test fun searchContinuesPastTwentyAndMergesSimplifiedTraditionalMatches() = runBlocking {
        val server = MockWebServer()
        val terms = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val url = request.requestUrl!!
                val data = if (url.encodedPath == "/search") {
                    terms += url.queryParameter("search_query").orEmpty()
                    val page = url.queryParameter("page")!!.toInt()
                    val rows = JSONArray((1..20).map { offset -> JSONObject().put("id", "${(page - 1) * 20 + offset}").put("name", "作品") })
                    JSONObject().put("total", 60).put("content", rows)
                } else JSONObject().put("id", url.queryParameter("id")).put("name", "作品").put("tags", JSONArray(listOf("純愛")))
                return MockResponse().setBody(JSONObject().put("code", 200).put("data", data).toString())
            }
        }
        server.start()
        try {
            val api = ComicApi(Platform.JM, Settings(jmHosts = "example.com"), testBase = server.url("/").toString().trimEnd('/'))
            val first = api.search(Query.parse("#纯爱"), 1) {}
            val second = api.search(Query.parse("#纯爱"), 2) {}
            assertTrue(first.more); assertTrue(second.more)
            assertEquals(40, (first.comics + second.comics).distinctBy { it.key }.size)
            assertTrue(terms.containsAll(listOf("纯爱", "純愛")))
        } finally { server.shutdown() }
    }
}
