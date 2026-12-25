package io.github.bergercookie.twofold

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.core.content.IntentCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Receives photos shared from other apps, picks photos, and hands photos to
 * the Google Photos app. The Dart side is lib/platform/photos_android.dart.
 */
class MainActivity : FlutterFragmentActivity() {
    private lateinit var channel: MethodChannel
    private val worker = Executors.newSingleThreadExecutor()
    private var shared: List<Uri> = emptyList()
    private var picking: MethodChannel.Result? = null

    private val picker =
        registerForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(MAX_PICK)) { uris ->
            picking?.let { copyAll(uris, it) }
            picking = null
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        // A recreated activity, or one reopened from the list of recent apps,
        // still holds the old share intent. That share was handled already.
        val stale = savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (!stale) shared = sharedUris(intent)
        super.onCreate(savedInstanceState)
        worker.execute(::deleteOldHandOffs)
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "twofold/photos")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeShared" -> {
                    val uris = shared
                    shared = emptyList()
                    copyAll(uris, result)
                }
                "pick" ->
                    if (picking != null) {
                        result.success(emptyList<Any>())
                    } else {
                        picking = result
                        val media = ActivityResultContracts.PickVisualMedia.ImageAndVideo
                        picker.launch(PickVisualMediaRequest.Builder().setMediaType(media).build())
                    }
                "newHandOffFolder" -> result.success(newFolder(HAND_OFF).path)
                "handOff" -> handOff(call.arguments<List<String>>().orEmpty(), result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val uris = sharedUris(intent)
        if (uris.isNotEmpty()) {
            shared = shared + uris
            channel.invokeMethod("shared", null)
        }
    }

    private fun sharedUris(intent: Intent): List<Uri> {
        val uris =
            when (intent.action) {
                Intent.ACTION_SEND ->
                    listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
                Intent.ACTION_SEND_MULTIPLE ->
                    IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
                else -> emptyList()
            }
        return uris.filter(::isForeign).take(MAX_SHARED)
    }

    /**
     * Any app can send us a share. A file: address or one of our own provider
     * would make us upload our private files, so accept neither.
     */
    private fun isForeign(uri: Uri) =
        uri.scheme == "content" && uri.authority?.startsWith(packageName) == false

    /**
     * Copies files into our own storage, because the right to read them ends
     * with this activity while uploads may continue after a restart.
     */
    private fun copyAll(uris: List<Uri>, result: MethodChannel.Result) {
        worker.execute {
            val copies = mutableListOf<Map<String, Any?>>()
            var failure: Exception? = null
            for (uri in uris) {
                try {
                    copies += copy(uri)
                } catch (e: IOException) {
                    failure = e
                } catch (e: SecurityException) {
                    failure = e
                }
            }
            runOnUiThread {
                if (failure != null && copies.isEmpty()) {
                    result.error("unreadable", "The photos could not be read. Is there enough free space?", null)
                } else {
                    result.success(copies)
                }
            }
        }
    }

    private fun copy(uri: Uri): Map<String, Any?> {
        var name = ""
        var taken: Long? = null
        // Not every app offers all columns, and some throw when asked.
        try {
            contentResolver.query(uri, null, null, null, null)?.use { row ->
                if (row.moveToFirst()) {
                    val nameColumn = row.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameColumn >= 0) name = row.getString(nameColumn).orEmpty()
                    val takenColumn = row.getColumnIndex(MediaStore.MediaColumns.DATE_TAKEN)
                    if (takenColumn >= 0 && !row.isNull(takenColumn)) taken = row.getLong(takenColumn)
                }
            }
        } catch (_: RuntimeException) {
            // The name below is good enough.
        }
        name = name.substringAfterLast('/').replace(Regex("[\\p{Cntrl}\\\\:*?\"<>|]"), "_").takeLast(150)
        if (name.isBlank() || name.startsWith(".")) name = "photo-${System.currentTimeMillis()}"
        if (!name.contains('.')) {
            val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(contentResolver.getType(uri))
            name += "." + (extension ?: "jpg")
        }
        val folder = newFolder(OUTBOX)
        val file = File(folder, name)
        try {
            val source = contentResolver.openInputStream(uri) ?: throw IOException("nothing to read")
            source.use { input -> file.outputStream().use { input.copyTo(it) } }
        } catch (e: Exception) {
            folder.deleteRecursively()
            throw e
        }
        return mapOf("path" to file.path, "name" to name, "size" to file.length(), "taken" to taken)
    }

    private fun newFolder(kind: String): File {
        val folder = File(filesDir, "photos/$kind/${UUID.randomUUID()}")
        if (!folder.mkdirs()) throw IOException("cannot create a folder")
        return folder
    }

    /**
     * Google Photos may still read files long after it was opened, so handed
     * over files are deleted two days later. Unsent photos stay for a month,
     * because the server may be away.
     */
    private fun deleteOldHandOffs() {
        fun old(folder: File, days: Long) =
            folder.lastModified() < System.currentTimeMillis() - TimeUnit.DAYS.toMillis(days)
        for (kind in listOf(HAND_OFF, OUTBOX)) {
            File(filesDir, "photos/$kind").listFiles().orEmpty()
                .filter { old(it, if (kind == HAND_OFF || File(it, HANDED_OVER).exists()) 2 else 30) }
                .forEach { it.deleteRecursively() }
        }
    }

    /**
     * Shares files to Google Photos, where the owner picks an album. Only the
     * package is named, not the screen, because Google does not document one.
     */
    private fun handOff(paths: List<String>, result: MethodChannel.Result) {
        try {
            val uris = ArrayList(paths.map { FileProvider.getUriForFile(this, "$packageName.files", File(it)) })
            if (uris.isEmpty()) return result.success(false)
            val types = uris.map { contentResolver.getType(it)?.substringBefore('/') }.toSet()
            val intent =
                Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).apply {
                    setPackage(GOOGLE_PHOTOS)
                    type = types.singleOrNull()?.let { "$it/*" } ?: "*/*"
                    if (uris.size == 1) {
                        putExtra(Intent.EXTRA_STREAM, uris.single())
                    } else {
                        putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                    }
                    clipData =
                        ClipData.newUri(contentResolver, null, uris.first()).apply {
                            uris.drop(1).forEach { addItem(ClipData.Item(it)) }
                        }
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            startActivity(intent)
            paths.forEach { File(File(it).parentFile, HANDED_OVER).createNewFile() }
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.success(false)
        } catch (e: IllegalArgumentException) {
            result.error("file", "The photos are no longer on this phone", null)
        }
    }

    private companion object {
        const val GOOGLE_PHOTOS = "com.google.android.apps.photos"
        const val OUTBOX = "outbox"
        const val HAND_OFF = "hand-off"
        const val HANDED_OVER = ".handed-over"
        const val MAX_PICK = 100
        const val MAX_SHARED = 500
    }
}
