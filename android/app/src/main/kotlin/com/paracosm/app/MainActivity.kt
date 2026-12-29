package com.paracosm.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "com.paracosm/attachments")
            .setMethodCallHandler { call, result ->
                if (call.method != "open") {
                    result.notImplemented()
                } else {
                    try {
                        val path = call.argument<String>("path") ?: error("Missing path")
                        val file = File(path).canonicalFile
                        val documents = File(applicationInfo.dataDir, "app_flutter").canonicalFile
                        val chatAttachments = File(documents, "chat_attachments").canonicalFile
                        val parent = file.parentFile?.canonicalFile
                        val inAllowedDir = parent != null && (
                            parent == chatAttachments ||
                                (parent.parentFile == documents && parent.name.startsWith("restored_media_"))
                            )
                        val lowerName = file.name.lowercase()
                        val isDatabaseFile = lowerName.endsWith(".sqlite") ||
                            lowerName.endsWith(".sqlite-wal") ||
                            lowerName.endsWith(".sqlite-shm") ||
                            lowerName.endsWith(".db")
                        require(inAllowedDir && file.isFile && !isDatabaseFile) {
                            "File is missing or outside allowed attachment directories"
                        }
                        val rawName = call.argument<String>("filename")
                            ?.substringAfterLast('/')?.substringAfterLast('\\')
                            ?.replace(Regex("[\\x00-\\x1F\\x7F]"), "")
                            ?.trim()
                        val displayName = rawName
                            ?.takeIf { it.isNotBlank() && it != "." && it != ".." }
                            ?: file.name
                        val shareDir = File(cacheDir, "shared_attachments").apply { mkdirs() }
                        shareDir.listFiles()?.forEach { it.delete() }
                        val ext = file.extension.takeIf { it.matches(Regex("[a-zA-Z0-9]{1,10}")) }
                        val sharedFile = File(
                            shareDir,
                            "${java.util.UUID.randomUUID()}${if (ext != null) ".$ext" else ""}",
                        )
                        file.copyTo(sharedFile, overwrite = true)
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.attachments",
                            sharedFile,
                            displayName,
                        )
                        val rawMime = MimeTypeMap.getSingleton()
                            .getMimeTypeFromExtension(file.extension.lowercase())
                        val mime = if (rawMime == null || rawMime == "application/vnd.android.package-archive") {
                            "application/octet-stream"
                        } else {
                            rawMime
                        }
                        startActivity(Intent.createChooser(
                            Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "打开附件"))
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("OPEN_FAILED", "附件不存在或无法打开", null)
                    }
                }
            }
    }
}
