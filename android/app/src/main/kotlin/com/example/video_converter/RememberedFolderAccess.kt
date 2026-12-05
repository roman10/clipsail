package com.example.video_converter

import android.net.Uri
import android.provider.DocumentsContract

/** Pure authority filter. A persisted single-document grant never permits sibling creation. */
internal object RememberedFolderAccess {
    data class Grant(val uri: Uri, val read: Boolean, val write: Boolean)
    fun permits(tree: Uri, grants: List<Grant>): Boolean =
        tree.scheme == "content" && tree.toString().length <= 131072 &&
            DocumentsContract.isTreeUri(tree) && grants.any { it.uri == tree && it.read && it.write }
}
