package com.example.video_converter

import android.net.Uri
import org.junit.Assert.*
import org.junit.Test

class RememberedFolderAccessTest {
    private val tree = Uri.parse("content://test.documents/tree/folder123")
    private fun grant(uri: Uri = tree, read: Boolean = true, write: Boolean = true) =
        RememberedFolderAccess.Grant(uri, read, write)
    @Test fun exactPersistedReadWriteTreeCanBeRevalidated() {
        assertTrue(RememberedFolderAccess.permits(tree, listOf(grant())))
    }
    @Test fun singleDocumentGrantCannotAuthorizeSiblingCreation() {
        val document = Uri.parse("content://test.documents/document/file123")
        assertFalse(RememberedFolderAccess.permits(document, listOf(grant(document))))
        assertFalse(RememberedFolderAccess.permits(tree, listOf(grant(document))))
    }
    @Test fun missingOrRevokedGrantRequiresReselection() {
        assertFalse(RememberedFolderAccess.permits(tree, emptyList()))
        assertFalse(RememberedFolderAccess.permits(tree, listOf(grant(write = false))))
        assertFalse(RememberedFolderAccess.permits(tree, listOf(grant(read = false))))
    }
    @Test fun anotherTreeDoesNotTransferAuthority() {
        assertFalse(RememberedFolderAccess.permits(tree,
            listOf(grant(Uri.parse("content://test.documents/tree/other")))))
    }
    @Test fun fileSchemeCannotBecomeFolderAuthority() {
        val file = Uri.parse("file:///private/folder")
        assertFalse(RememberedFolderAccess.permits(file, listOf(grant(file))))
    }
    @Test fun oversizedPreferenceDoesNotBecomeProviderAuthority() {
        val oversized = Uri.parse("content://test.documents/tree/" + "x".repeat(131072))
        assertFalse(RememberedFolderAccess.permits(oversized, listOf(grant(oversized))))
    }

}
