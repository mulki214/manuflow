package com.erpmanufaktur.erp_manufaktur

import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val pdfChannel = "manuflow/pdf_preview"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pdfChannel)
            .setMethodCallHandler { call, result ->
                if (call.method != "open") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }

                try {
                    val bytes = call.argument<ByteArray>("bytes")
                        ?: throw IllegalArgumentException("PDF data is missing")
                    val requestedName = call.argument<String>("filename") ?: "document.pdf"
                    val safeName = requestedName
                        .replace(Regex("[^A-Za-z0-9._-]"), "-")
                        .let { if (it.endsWith(".pdf", ignoreCase = true)) it else "$it.pdf" }
                    val directory = File(cacheDir, "pdf-preview").apply { mkdirs() }
                    val file = File(directory, "${System.currentTimeMillis()}-$safeName")
                    file.writeBytes(bytes)

                    val uri: Uri = FileProvider.getUriForFile(
                        this,
                        "$packageName.fileprovider",
                        file,
                    )
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/pdf")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(intent)
                    result.success(null)
                } catch (error: Exception) {
                    result.error(
                        "PDF_PREVIEW_FAILED",
                        error.message ?: "Unable to open the PDF viewer",
                        null,
                    )
                }
            }
    }
}
