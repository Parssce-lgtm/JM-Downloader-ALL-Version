package app.jmdownloader.android

import org.junit.Assert.*
import org.junit.Test
import org.json.JSONObject
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.file.Files

class UpgradeTest {
    private val book=LocalPDF(File("Book [JMComic 7].pdf"),"Book","7",listOf("Story","中文"),12,2_500_000,1)
    @Test fun thresholdsAndBookmarkSurvival(){
        assertEquals(listOf(3,4,5,6),(1..12).filter {canContinue(it-1,12)})
        assertFalse(canContinue(2,8))
        assertEquals(ReadStatus.DONE,readStatus(6,12))
        assertEquals(ReadStatus.ACTIVE,readStatus(0,12))
        val t=TransferExtras(rememberPage=true).visited(book.key,4,30).withBookmark(book.key,3,"test")
        assertEquals(4,t.initial(book))
        assertEquals(30L,t.reading[book.key]?.monthlySeconds?.values?.sum())
        assertEquals(t,TransferExtras.parse(t.json()))
        val cleared=t.clearHistory(setOf(book.key))
        assertEquals(0,cleared.initial(book))
        assertEquals("test",cleared.reading[book.key]?.notes?.get(3))
    }

    @Test fun legacyDefaultsAndDurableMetadata(){
        val old=SnapshotCodec.decode(JSONObject("""{"settings":{},"libraries":{},"jobs":[]}"""))
        assertFalse(old.settings.filters || old.settings.collections || old.settings.locked)
        val s=old.copy(settings=old.settings.copy(language="ja",locked=true,lockSeconds=60),
            shelf=ShelfData(reader=ReaderPrefs(1,true,true,true,1.3f,true,100f,true),
                metadata=mapOf(book.key to book.info()), privateKeys=setOf(book.key),
                subscriptions=mapOf("jm" to Subscription(setOf("2"),true)),recentCodes=listOf("test")))
        assertEquals(s, SnapshotCodec.decode(SnapshotCodec.encode(s)))
    }

    @Test fun filtersAndPinIdentity(){
        assertTrue(BookFilter(include="Story",min="3",status=ReadStatus.NEW).accepts(book,null,null))
        assertFalse(BookFilter(exclude="story").accepts(book,null,null))
        assertFalse(BookFilter(max="10").accepts(book,null,null))
        assertFalse(BookFilter(platform=Platform.PICA).accepts(book,null,null))
        assertEquals("JM:7",book.markKey)
    }

    @Test fun queueAndCrossAccountOwnership(){
        val a=DownloadTask(owner="j",comic=book.comic())
        val b=DownloadTask(owner="p",comic=Comic("test","Other",Platform.PICA))
        val state=AppState(owner="j",libraries=mapOf("j" to Library("a",Platform.JM),"p" to Library("b",Platform.PICA)),
            jobs=listOf(a,b,b.copy(id="finished",phase=Phase.COMPLETED)))
        assertEquals(listOf(a,b),state.visibleJobs)
        assertEquals(listOf(b,a),state.jobs.moving(b.id,0).take(2))
        val meter=SpeedMeter()
        assertNull(meter.add(4096,0,5))
        assertEquals(2048L to 4L,meter.add(2048,1000,4))
    }

    @Test fun noSubscriptionBackfill(){
        val older=book.comic()
        val recent=older.copy(id="8")
        val first=Subscription(emptySet(),true).updated(listOf(older),10)
        assertTrue(first.fresh.isEmpty())
        val second=first.updated(listOf(recent,older,older.copy(id="1")),12)
        assertEquals(listOf(recent),second.fresh)
        assertEquals(listOf(recent),second.updated(listOf(recent,older),13).fresh)
    }

    @Test fun qrInteroperability(){
        val text=PDFDownloadCode.share(listOf(Comic("1","A"),Comic("01","Alias"))).code
        assertEquals("JM2.AQEAn0Ssag",qrText(qrPixels(text,480),480,480))
    }

    @Test fun syncAndPrivateExclusion(){
        val hidden=AppState(favoritePDFs=setOf(book.markKey),transfer=TransferExtras(
            reading=mapOf(book.key to PortableVisit(2,12.0,mapOf(2 to "sensitive"))),
            collections=mapOf("B" to setOf(book.markKey))),shelf=ShelfData(privateKeys=setOf(book.key),recentCodes=listOf("sensitive")))
        val json=LibraryTransfer.encode(hidden)
        assertFalse(json.contains("sensitive") || json.contains("jmcomic:7"))
        val s=AppState(settings=Settings(language="ru",brightness=1))
        val transfer=LibraryTransfer.merge(s,LibraryTransfer.encode(hidden.copy(shelf=ShelfData())),false)
        assertEquals("ru",transfer.settings.language)
        assertEquals(1,transfer.settings.brightness)
        assertEquals(setOf(book.markKey),transfer.transfer.collections["B"])
    }

    @Test fun duplicateAndRecycleProtection()=runBlocking {
        val root=Files.createTempDirectory("jmd-test").toFile()
        try {
            val bin=ShelfTrash(root)
            val files=listOf("A","A","B").mapIndexed{i,x-> book.copy(file=File(root,"$i.pdf").apply{writeText(x)}) }
            assertEquals(listOf(files.take(2)),duplicateGroups(files))
            val f=files.first().file
            assertTrue(bin.move(f,1))
            val trashed=bin.contents(2).single()
            f.writeText("new")
            assertThrows(IllegalArgumentException::class.java){bin.take(trashed,true)}
            assertEquals("new",f.readText())
            assertTrue(bin.contents(1+trashLifetime).isEmpty())
        } finally {root.deleteRecursively()}
    }
}

