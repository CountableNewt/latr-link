package link.latr

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.ConcurrentHashMap

internal data class StorageMigrationPage(val ok: Boolean, val skippedConflict: Int, val cursor: String? = null, val storage: String? = null)

/** A successful runtime setup is shared by all operations; failures are never remembered. */
internal class StorageSetup {
    private val mutex = Mutex()
    private val modes = ConcurrentHashMap<String, String>()
    suspend fun initialize(key: String, retry: Boolean = false, move: suspend (String, String?) -> StorageMigrationPage): String = mutex.withLock {
        if (!retry) modes[key]?.let { return@withLock it }
        modes.remove(key)
        for (operation in listOf("migratePublic", "migrateLegacy")) {
            var cursor: String? = null
            val seen = mutableSetOf<String>()
            var conflicts = 0
            do {
                val page = move(operation, cursor)
                require(page.ok && page.skippedConflict >= 0) { "The server did not confirm account storage setup." }
                if (page.storage == "public") { modes[key] = "public"; return@withLock "public" }
                require(page.storage == null || page.storage == "space") { "The server returned an invalid storage mode." }
                conflicts += page.skippedConflict
                cursor = page.cursor
                require(cursor == null || seen.add(cursor)) { "Storage setup repeated a page. Retry setup." }
            } while (cursor != null)
            require(conflicts == 0) { "Storage setup retained $conflicts conflicting public records. Review them and retry." }
        }
        modes[key] = "space"
        "space"
    }
    fun clear() { modes.clear() }
}
