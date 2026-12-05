package com.example.video_converter

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore

/** Binds an OS picker result to the immutable launch attempt, including when
 * Android recreates activities. A late old result cannot populate a new import. */
class ImportPickerActivity : Activity() {
    private val choose = 1
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val attempt = intent.getStringExtra("attempt")
        val kind = intent.getStringExtra("kind")
        if (attempt == null || !attempt.matches(Regex("[A-Za-z0-9-]{8,120}")) || kind !in listOf("files", "photos")) {
            finish(); return
        }
        val limit = intent.getIntExtra("limit", 1)
        if (limit !in 1..20) { finish(); return }
        if (savedInstanceState != null) return
        val picker = if (kind == "photos" && Build.VERSION.SDK_INT >= 33)
            Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                type = "video/*"
                if (limit > 1) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, minOf(limit, MediaStore.getPickImagesMaxLimit()))
            }
        else Intent(if (kind == "photos") Intent.ACTION_GET_CONTENT else Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, limit > 1)
            type = if (kind == "photos") "video/*" else "*/*"
            if (kind == "files") putExtra(Intent.EXTRA_MIME_TYPES, MediaInputTypes.mimeTypes)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        if (Build.VERSION.SDK_INT >= 31) picker.putExtra(MediaStore.EXTRA_ACCEPT_ORIGINAL_MEDIA_FORMAT, true)
        try { startActivityForResult(picker, choose) }
        catch (_: Exception) { setResult(RESULT_CANCELED, Intent().putExtra("attempt", attempt)); finish() }
    }
    @Deprecated("Owns the system picker result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != choose) return
        setResult(resultCode, (data ?: Intent()).putExtra("attempt", intent.getStringExtra("attempt")))
        finish()
    }
    override fun onDestroy() {
        if (isFinishing) finishActivity(choose)
        super.onDestroy()
    }
}
