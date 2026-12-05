package link.latr

import android.app.Application
import android.content.Context
import androidx.room.*
import androidx.datastore.preferences.core.*
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

@Entity(tableName = "bookmarks", primaryKeys = ["did", "uri"])
data class CachedBookmark(val did: String, val uri: String, val json: String)
@Entity(tableName = "pending", indices = [Index(value = ["did", "subject"], unique = true)])
data class PendingSave(@PrimaryKey val id: String, val did: String, val subject: String, val tags: String, val createdAt: Long, val error: String? = null)
@Dao interface LibraryDao {
    @Query("SELECT * FROM bookmarks WHERE did = :did") suspend fun bookmarks(did: String): List<CachedBookmark>
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun cache(rows: List<CachedBookmark>)
    @Query("DELETE FROM bookmarks WHERE did = :did") suspend fun clearCache(did: String)
    @Query("DELETE FROM bookmarks WHERE did = :did AND uri = :uri") suspend fun remove(did: String, uri: String)
    @Query("SELECT * FROM pending WHERE did = :did ORDER BY createdAt") suspend fun pending(did: String): List<PendingSave>
    @Query("SELECT * FROM pending WHERE did = :did AND subject = :subject LIMIT 1") suspend fun pendingSubject(did: String, subject: String): PendingSave?
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun enqueue(row: PendingSave)
    @Update suspend fun update(row: PendingSave)
    @Query("DELETE FROM pending WHERE id = :id AND did = :did") suspend fun discard(id: String, did: String)
    @Query("UPDATE pending SET error = :error WHERE id = :id") suspend fun pendingError(id: String, error: String?)
    @Transaction suspend fun replaceCache(did: String, rows: List<CachedBookmark>) { clearCache(did); cache(rows) }
}
@Database(entities = [CachedBookmark::class, PendingSave::class], version = 1, exportSchema = true)
abstract class LibraryDatabase : RoomDatabase() { abstract fun library(): LibraryDao }
private val Context.preferences by preferencesDataStore("appearance")
data class Appearance(val theme: String = "System", val font: String = "Sans", val bold: Boolean = false)
class Settings(private val context: Context) {
    private val syncMutex = Mutex()
    val appearance: Flow<Appearance> = context.preferences.data.map { Appearance(it[stringPreferencesKey("theme")] ?: "System", it[stringPreferencesKey("font")] ?: "Sans", it[booleanPreferencesKey("bold")] ?: false) }
    private suspend fun cache(value: Appearance, auth: OAuthClient? = null, expectedDID: String? = auth?.did) { context.preferences.edit { require(auth?.did == expectedDID) { "The account changed before applying preferences." }; it[stringPreferencesKey("theme")] = value.theme; it[stringPreferencesKey("font")] = value.font; it[booleanPreferencesKey("bold")] = value.bold } }
    suspend fun set(value: Appearance, auth: OAuthClient? = null, expectedDID: String? = auth?.did) {
        val did = expectedDID
        require(auth?.did == did) { "The account changed before editing preferences." }
        if (did != null) auth?.vault?.put("appearance-owner", JSONObject().put("did", did))
        cache(value, auth, did)
        if (auth == null || did == null) return
        require(auth.did == did) { "The account changed while editing preferences." }
        val pending = value.toWire().put("revision", java.util.UUID.randomUUID().toString())
        auth.vault.put("appearance-owner", JSONObject().put("did", did))
        auth.vault.put("appearance-pending-$did", pending)
        synchronize(auth)
    }
    suspend fun synchronize(auth: OAuthClient) = syncMutex.withLock {
        val did = auth.did ?: return@withLock
        val mode = auth.ensureStorage()
        require(auth.did == did) { "The account changed during preference sync." }
        val owner = auth.vault.get("appearance-owner")?.text("did")
        val local = if (owner == null || owner == did) appearance.first() else auth.vault.get("appearance-cache-$did")?.toAppearance() ?: Appearance()
        require(auth.did == did) { "The account changed during preference sync." }
        auth.vault.put("appearance-owner", JSONObject().put("did", did))
        if (mode == "public") {
            val pending = auth.vault.get("appearance-pending-$did")
            val value = pending?.toAppearance() ?: local
            auth.vault.put("appearance-cache-$did", value.toWire())
            cache(value, auth, did)
            return@withLock
        }
        var pending = auth.vault.get("appearance-pending-$did")
        while (pending != null) {
            require(auth.did == did) { "The account changed during preference sync." }
            val revision = pending.text("revision")
            val wire = JSONObject(pending.toString()).apply { remove("revision") }
            auth.gatewayForAccount(did, "setPreferences", "POST", JSONObject().put("preferences", wire))
            if (auth.vault.get("appearance-pending-$did")?.text("revision") == revision) auth.vault.put("appearance-pending-$did", null)
            pending = auth.vault.get("appearance-pending-$did")
        }
        val response = auth.gatewayForAccount(did, "getPreferences")
        require(auth.did == did) { "The account changed during preference sync." }
        val remote = response.optJSONObject("preferences")
        val value = remote?.toAppearance() ?: local.also { auth.gatewayForAccount(did, "setPreferences", "POST", JSONObject().put("preferences", it.toWire())) }
        require(auth.did == did) { "The account changed during preference sync." }
        val latest = auth.vault.get("appearance-pending-$did")?.toAppearance() ?: value
        auth.vault.put("appearance-cache-$did", latest.toWire())
        cache(latest, auth, did)
    }
}
fun Appearance.toWire(): JSONObject = JSONObject().put("theme", theme.lowercase()).put("font", font.lowercase()).put("boldText", bold)
fun JSONObject.toAppearance(): Appearance {
    val theme = optString("theme", "system"); val font = optString("font", "sans")
    require(theme in listOf("system", "light", "dark") && font in listOf("sans", "serif", "mono")) { "Stored appearance preferences are invalid." }
    return Appearance(theme.replaceFirstChar(Char::uppercase), font.replaceFirstChar(Char::uppercase), optBoolean("boldText"))
}

class LatrApplication : Application() {
    val database by lazy { Room.databaseBuilder(this, LibraryDatabase::class.java, "library.db").build() }
    val auth by lazy { OAuthClient(this) }
    val repository by lazy { LibraryRepository(auth, database.library()) }
    val settings by lazy { Settings(this) }
}
