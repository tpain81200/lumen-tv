package com.lumentv.lumen_tv

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TvHomePlanTest {
    private fun want(vararg keys: String, title: String = "t") =
        keys.map { it to mapOf<String, Any?>("title" to "$title-$it", "weight" to 1) }

    private fun rows(vararg keys: String, title: String = "t") =
        keys.mapIndexed { i, k -> TvRow(100L + i, k, mapOf("title" to "$title-$k", "weight" to "1")) }

    @Test
    fun unchangedWritesNothing() {
        assertTrue(TvHome.plan(rows("a", "b", "c"), want("a", "b", "c")).isEmpty)
    }

    @Test
    fun changedFieldsUpdateInPlace() {
        val p = TvHome.plan(rows("a", "b"), want("a", "b", title = "new"))
        assertEquals(listOf(100L, 101L), p.updates.map { it.first })
        assertTrue(p.deleteIds.isEmpty() && p.inserts.isEmpty())
    }

    @Test
    fun reorderDeletesAndReinsertsInOrder() {
        val p = TvHome.plan(rows("a", "b", "c"), want("c", "a", "b"))
        assertEquals(listOf(100L, 101L, 102L), p.deleteIds)
        assertEquals(listOf("t-c", "t-a", "t-b"), p.inserts.map { it["title"] })
    }

    @Test
    fun removeAndClear() {
        val removed = TvHome.plan(rows("a", "b", "c"), want("a", "c"))
        assertEquals(3, removed.deleteIds.size)
        assertEquals(listOf("t-a", "t-c"), removed.inserts.map { it["title"] })
        val clear = TvHome.plan(rows("a", "b"), emptyList())
        assertEquals(listOf(100L, 101L), clear.deleteIds)
        assertTrue(clear.inserts.isEmpty())
    }

    @Test
    fun duplicatesAreCleanedUp() {
        val p = TvHome.plan(rows("a", "a", "b"), want("a", "b"))
        assertEquals(3, p.deleteIds.size)
        assertEquals(2, p.inserts.size)
    }

    @Test
    fun parseKeepsOnlySafeKeysAndAtMostTwelve() {
        val items = (0 until 15).joinToString(",") { """{"key":"${"%016x".format(it)}","name":"C$it","progs":[]}""" }
        val json = """[{"key":"../etc","name":"bad"},{"key":"0000000000000000","name":"dup"},$items]"""
        val favs = TvHome.parse(json)
        assertEquals(12, favs.size)
        assertEquals("dup", favs[0].name)
        assertTrue(favs.all { TvHome.keyRule.matches(it.key) })
    }

    @Test
    fun artNamesAreStrict() {
        assertTrue(TvArt.nameRule.matches("abc123-r1.png"))
        for (bad in listOf("../x-r1.png", "a/b-r1.png", "x.png", "ABC-r1.png", "a-r1.png.bak", "")) {
            assertTrue(bad, !TvArt.nameRule.matches(bad))
        }
    }
}
