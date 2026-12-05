package link.latr

import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class StorageSetupTest {
    @Test fun migrationCompletesBothCollectionsBeforeRememberingAccount() = runBlocking {
        val setup = StorageSetup(); val calls = mutableListOf<String>()
        val move: suspend (String, String?) -> StorageMigrationPage = { op, cursor -> calls += "$op:$cursor"; StorageMigrationPage(true, 0, if (op == "migratePublic" && cursor == null) "metadata-phase" else null) }
        assertEquals("space", setup.initialize("a", move = move))
        assertEquals(listOf("migratePublic:null", "migratePublic:metadata-phase", "migrateLegacy:null"), calls)
        setup.initialize("a", move = move); assertEquals(3, calls.size)
    }
    @Test fun concurrentCallsShareSuccessfulSetup() = runBlocking {
        val setup = StorageSetup(); var calls = 0
        val move: suspend (String, String?) -> StorageMigrationPage = { _, _ -> calls++; delay(5); StorageMigrationPage(true, 0) }
        val a = async { setup.initialize("a", move = move) }; val b = async { setup.initialize("a", move = move) }
        assertEquals("space", a.await()); assertEquals("space", b.await()); assertEquals(2, calls)
    }
    @Test fun conflictsAndAuthenticationFailuresNeverSelectPublicStorage() = runBlocking {
        val setup = StorageSetup()
        try { setup.initialize("a") { _, _ -> StorageMigrationPage(true, 1) }; fail("Expected retained-record error") } catch (_: IllegalArgumentException) { }
        try { setup.initialize("a") { _, _ -> throw IllegalStateException("401") }; fail("Expected auth failure") } catch (_: IllegalStateException) { }
        assertEquals("space", setup.initialize("a") { _, _ -> StorageMigrationPage(true, 0) })
    }
    @Test fun explicitUnsupportedSkipsLegacyAndRetryCanDetectUpgrade() = runBlocking {
        val setup = StorageSetup(); var calls = 0
        assertEquals("public", setup.initialize("a") { _, _ -> calls++; StorageMigrationPage(true, 0, storage = "public") })
        assertEquals(1, calls)
        assertEquals("space", setup.initialize("a", retry = true) { _, _ -> StorageMigrationPage(true, 0) })
        assertEquals("public", setup.initialize("b") { _, _ -> StorageMigrationPage(true, 0, storage = "public") })
    }
}
