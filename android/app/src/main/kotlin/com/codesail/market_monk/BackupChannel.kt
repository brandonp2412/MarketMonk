package com.codesail.market_monk

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.documentfile.provider.DocumentFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Picks a backup folder and writes automatic backups into it through the
 * storage access framework. Ported from FitBook's automatic backups.
 */
class BackupChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private var pendingPick: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())

    init {
        MethodChannel(messenger, "market_monk/backup").setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> {
                    pendingPick?.success(null)
                    pendingPick = result
                    activity.startActivityForResult(
                        Intent(Intent.ACTION_OPEN_DOCUMENT_TREE),
                        PICK_REQUEST_CODE,
                    )
                }
                "save" -> {
                    val uri = call.argument<String>("uri")
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    val keep = call.argument<Int>("keep") ?: 7
                    Thread {
                        val status = save(uri, path, name, keep)
                        main.post { result.success(status) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    fun onActivityResult(requestCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST_CODE) return false
        val uri = data?.data
        if (uri != null) {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        }
        pendingPick?.success(uri?.toString())
        pendingPick = null
        return true
    }

    private fun save(uri: String?, path: String?, name: String?, keep: Int): String {
        if (uri == null || path == null || name == null) return "retry"
        val folder = try {
            DocumentFile.fromTreeUri(activity, Uri.parse(uri))
        } catch (e: Exception) {
            null
        }
        if (folder == null || !folder.canWrite()) return "no_access"
        var written: DocumentFile? = null
        return try {
            folder.findFile(name)?.delete()
            written = folder.createFile("application/x-sqlite3", name) ?: return "no_access"
            val output = activity.contentResolver.openOutputStream(written.uri) ?: return "no_access"
            output.use { stream -> File(path).inputStream().use { it.copyTo(stream) } }
            written = null
            folder.listFiles()
                .filter { it.name?.matches(BACKUP_NAME) == true }
                .sortedByDescending { it.name }
                .drop(keep)
                .forEach { it.delete() }
            "done"
        } catch (e: SecurityException) {
            "no_access"
        } catch (e: Exception) {
            "retry"
        } finally {
            written?.delete()
        }
    }

    companion object {
        const val PICK_REQUEST_CODE = 4211
        private val BACKUP_NAME = Regex("""market-monk-\d{4}-\d{2}-\d{2}\.sqlite""")
    }
}
