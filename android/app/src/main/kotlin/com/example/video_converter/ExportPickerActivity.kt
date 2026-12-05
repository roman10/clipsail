package com.example.video_converter

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/** Carries the immutable save attempt across picker/host recreation. */
class ExportPickerActivity : Activity() {
    private val choose = 1
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val attempt = intent.getStringExtra("attempt")
        val name = intent.getStringExtra("name")
        val mime = intent.getStringExtra("mime")
        if (attempt == null || !attempt.matches(Regex("[A-Za-z0-9-]{8,120}")) ||
            name == null || name.startsWith(".") || !name.matches(Regex("[a-zA-Z0-9.-]{1,160}")) ||
            mime !in listOf("video/mp4", "audio/mpeg", "audio/mp4", "audio/wav", "application/json")) {
            finish(); return
        }
        // Also bind cancellation when the parent explicitly finishes this
        // proxy before the system picker returns a result.
        setResult(RESULT_CANCELED, Intent().putExtra("attempt", attempt).putExtra("folder", intent.getBooleanExtra("folder", false)))
        if (savedInstanceState != null) return
        val folder = intent.getBooleanExtra("folder", false)
        val picker = Intent(if (folder) Intent.ACTION_OPEN_DOCUMENT_TREE else Intent.ACTION_CREATE_DOCUMENT).apply {
            if (!folder) {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mime
                putExtra(Intent.EXTRA_TITLE, name)
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        try { startActivityForResult(picker, choose) }
        catch (_: Exception) { finish() }
    }
    @Deprecated("Owns the system save picker result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != choose) return
        setResult(resultCode, (data ?: Intent()).putExtra("attempt", intent.getStringExtra("attempt"))
            .putExtra("folder", intent.getBooleanExtra("folder", false)))
        finish()
    }
    override fun onDestroy() {
        if (isFinishing) finishActivity(choose)
        super.onDestroy()
    }
}
