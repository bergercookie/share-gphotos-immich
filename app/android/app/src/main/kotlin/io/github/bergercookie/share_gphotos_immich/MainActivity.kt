package io.github.bergercookie.share_gphotos_immich

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.core.content.IntentCompat
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Receives photos shared from other apps, picks photos, hands photos to the
 * Google Photos app, and gets access to the Google account. The Dart side is
 * lib/platform/phone.dart.
 */
class MainActivity : FlutterFragmentActivity() {
    private lateinit var channel: MethodChannel
    private val worker = Executors.newSingleThreadExecutor()
    private var shared: List<Uri> = emptyList()
    private var picking: MethodChannel.Result? = null
    private var connecting: MethodChannel.Result? = null

    private val picker =
        registerForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(MAX_PICK)) { uris ->
            picking?.let { copyAll(uris, it) }
            picking = null
        }

    private val consent =
        registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { answer ->
            val result = connecting ?: return@registerForActivityResult
            connecting = null
            try {
                finishAccess(google.getAuthorizationResultFromIntent(answer.data), result)
            } catch (e: ApiException) {
                accessFailed(e, result)
            }
        }

    // Uploads run either way. Without this, their notification stays hidden.
    private val notifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    private val google by lazy { Identity.getAuthorizationClient(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        // A recreated activity, or one reopened from the list of recent apps,
        // still holds the old share intent. That share was handled already.
        val stale = savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (!stale) shared = sharedUris(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onDestroy() {
        worker.shutdown()
        // The uploads run in this activity's Flutter engine and end with it.
        stopService(Intent(this, UploadService::class.java))
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "share_gphotos_immich/phone")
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
                "newFolder" ->
                    try {
                        result.success(newFolder().path)
                    } catch (_: IOException) {
                        result.error("space", "There is not enough free space", null)
                    }
                "handOff" -> handOff(call.arguments<List<String>>().orEmpty(), result)
                "openGooglePhotos" -> {
                    val launch = packageManager.getLaunchIntentForPackage(GOOGLE_PHOTOS)
                    launch?.let(::startActivity)
                    result.success(launch != null)
                }
                "connectGoogle" -> requestAccess(ask = true, result)
                "googleToken" -> requestAccess(ask = false, result)
                "forgetGoogleToken" ->
                    google.clearToken(ClearTokenRequest.builder().setToken(call.arguments<String>().orEmpty()).build())
                        .addOnCompleteListener { result.success(null) }
                "fingerprint" -> result.success(fingerprint())
                "allowNotifications" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
                    }
                    result.success(null)
                }
                "setWorking" -> {
                    UploadService.show(this, call.arguments<Int>() ?: 0)
                    result.success(null)
                }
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
        val folder = newFolder()
        val file = File(folder, name)
        val hash = MessageDigest.getInstance("SHA-1") // how Immich identifies files
        try {
            val source = contentResolver.openInputStream(uri) ?: throw IOException("nothing to read")
            source.use { input -> DigestOutputStream(file.outputStream(), hash).use { input.copyTo(it) } }
        } catch (e: Exception) {
            folder.deleteRecursively()
            throw e
        }
        return mapOf(
            "path" to file.path,
            "name" to name,
            "size" to file.length(),
            "taken" to taken,
            "sha1" to hash.digest().joinToString("") { "%02x".format(it) },
        )
    }

    private fun newFolder(): File {
        val folder = File(filesDir, "photos/${UUID.randomUUID()}")
        if (!folder.mkdirs()) throw IOException("cannot create a folder")
        return folder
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
            // Google Photos may read the files much later. The app deletes them
            // two days after this moment.
            paths.forEach { File(it).parentFile?.setLastModified(System.currentTimeMillis()) }
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.success(false)
        } catch (e: IllegalArgumentException) {
            result.error("file", "The photos are no longer on this phone", null)
        }
    }

    /**
     * Gets a short-lived token. Google Play services keeps the lasting access,
     * and knows this app by its package name and signing key, so there is no
     * client secret.
     */
    private fun requestAccess(ask: Boolean, result: MethodChannel.Result) {
        val request = AuthorizationRequest.builder().setRequestedScopes(GOOGLE_SCOPES).build()
        google.authorize(request)
            .addOnSuccessListener { access ->
                val screen = access.pendingIntent
                when {
                    !access.hasResolution() || screen == null -> finishAccess(access, result)
                    !ask -> result.error("google-access", "Google Photos access has ended. Connect again", null)
                    connecting != null -> result.error("google", "Google is already asking", null)
                    else -> {
                        connecting = result
                        consent.launch(IntentSenderRequest.Builder(screen.intentSender).build())
                    }
                }
            }
            .addOnFailureListener { accessFailed(it, result) }
    }

    private fun finishAccess(access: AuthorizationResult, result: MethodChannel.Result) {
        val token = access.accessToken
        val granted = access.grantedScopes.toSet()
        when {
            !GOOGLE_SCOPES.all { it.scopeUri in granted } ->
                result.error("google-access", "Allow both Google Photos items on Google's screen", null)
            token == null -> result.error("google-access", "Google did not give access. Try again", null)
            else -> result.success(token)
        }
    }

    private fun accessFailed(e: Exception, result: MethodChannel.Result) {
        when ((e as? ApiException)?.statusCode) {
            CommonStatusCodes.NETWORK_ERROR, CommonStatusCodes.TIMEOUT ->
                result.error("google-offline", "Google could not be reached", null)
            CommonStatusCodes.CANCELED -> result.error("google", "Google Photos was not connected", null)
            CommonStatusCodes.DEVELOPER_ERROR ->
                result.error(
                    "google-access",
                    "Google does not know this app. Check the package name and fingerprint in your Google Cloud project",
                    null,
                )
            else -> result.error("google-access", "Google refused access (${e.message})", null)
        }
    }

    /** The certificate fingerprint as Google Cloud wants it: 20 bytes in hex. */
    private fun fingerprint(): String {
        val signatures =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                    .signingInfo?.apkContentsSigners
            } else {
                @Suppress("DEPRECATION", "PackageManagerGetSignatures")
                packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures
            }
        val certificate = signatures?.firstOrNull() ?: return ""
        return MessageDigest.getInstance("SHA-1").digest(certificate.toByteArray())
            .joinToString(":") { "%02X".format(it) }
    }

    private companion object {
        const val GOOGLE_PHOTOS = "com.google.android.apps.photos"
        val GOOGLE_SCOPES =
            listOf("photoslibrary.appendonly", "photoslibrary.readonly.appcreateddata")
                .map { Scope("https://www.googleapis.com/auth/$it") }
        const val MAX_PICK = 100
        const val MAX_SHARED = 500
    }
}
