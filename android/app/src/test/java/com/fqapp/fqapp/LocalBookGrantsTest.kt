package com.fqapp.fqapp

import android.content.ContentResolver
import android.content.Context
import android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION as READ
import android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION as WRITE
import android.content.SharedPreferences
import android.content.UriPermission
import android.net.Uri
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.mockito.Mockito.doAnswer
import org.mockito.Mockito.doThrow
import org.mockito.Mockito.mock
import org.mockito.Mockito.never
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when` as whenever
import org.mockito.stubbing.Answer

class LocalBookGrantsTest {
    @get:Rule val files = TemporaryFolder()
    private val context = mock(Context::class.java)
    private val resolver = mock(ContentResolver::class.java)
    private val tree = mock(Uri::class.java)
    private val persisted = mock(UriPermission::class.java)
    private var read = false
    private var write = false
    private val values = mutableMapOf<String, Any>()
    private val editor = mock(SharedPreferences.Editor::class.java, Answer { call ->
        when (call.method.name) {
            "putString", "putBoolean" -> {
                values[call.getArgument(0)] = call.getArgument(1)
                call.mock
            }
            "remove" -> {
                values.remove(call.getArgument<String>(0))
                call.mock
            }
            "commit" -> true
            else -> null
        }
    })
    private val prefs = mock(SharedPreferences::class.java, Answer { call ->
        when (call.method.name) {
            "edit" -> editor
            "getAll" -> values.toMap()
            "getString", "getBoolean" -> values[call.getArgument<String>(0)] ?: call.arguments[1]
            else -> null
        }
    })
    private lateinit var books: LocalBookGrants

    @Before
    fun prepare() {
        whenever(context.getSharedPreferences("local_book_sources", 0)).thenReturn(prefs)
        whenever(context.contentResolver).thenReturn(resolver)
        whenever(context.filesDir).thenReturn(files.root)
        whenever(tree.scheme).thenReturn("content")
        whenever(tree.toString()).thenReturn("content://provider/tree/books")
        whenever(persisted.uri).thenReturn(tree)
        whenever(persisted.isReadPermission).thenAnswer { read }
        whenever(persisted.isWritePermission).thenAnswer { write }
        whenever(resolver.persistedUriPermissions).thenAnswer {
            if (read || write) listOf(persisted) else emptyList()
        }
        doAnswer {
            check(values["owned:$tree"] == true)
            read = true
            null
        }.`when`(resolver).takePersistableUriPermission(tree, READ)
        books = LocalBookGrants(context)
    }

    @Test
    fun exportReleasedFirstKeepsReadUntilLastBookInTreeIsRemoved() {
        read = true
        write = true
        val batch = books.beginBatch(listOf(tree))
        for (n in 1..2) {
            assertTrue(books.retain("t$n", tree, tree, "local_${n}_a", null))
            assertTrue(books.confirm("t$n"))
        }
        books.endBatch(batch)
        books.releaseExport(tree)
        verify(resolver).releasePersistableUriPermission(tree, WRITE)
        write = false
        assertTrue(books.release("t1"))
        verify(resolver, never()).releasePersistableUriPermission(tree, READ)
        assertEquals(tree.toString(), books.document("t2"))
        assertTrue(books.release("t2"))
        verify(resolver).releasePersistableUriPermission(tree, READ)
    }

    @Test
    fun removingBookFirstPreservesBothExportFlags() {
        val batch = books.beginBatch(listOf(tree))
        assertTrue(books.retain("token", tree, tree, "local_1_a", null))
        assertTrue(books.confirm("token"))
        books.endBatch(batch)
        write = true
        books.release("token")
        verify(resolver, never()).releasePersistableUriPermission(tree, READ)
        books.releaseExport(tree)
        verify(resolver).releasePersistableUriPermission(tree, READ or WRITE)
    }

    @Test
    fun processDeathWhileWaitingForConfirmationReclaimsOnlyNewPermission() {
        assertEquals(setOf(tree), books.beginBatch(listOf(tree)))
        LocalBookGrants(context).recover()
        verify(resolver).releasePersistableUriPermission(tree, READ)
        assertFalse(values.containsKey("owned:$tree"))
    }

    @Test
    fun processDeathAfterRetainBeforeRenameReclaimsTokenAndPermission() {
        books.beginBatch(listOf(tree))
        assertTrue(books.retain("token", tree, tree, "local_1_a", null))
        LocalBookGrants(context).recover()
        verify(resolver).releasePersistableUriPermission(tree, READ)
        assertNull(books.document("token"))
        assertTrue(values.isEmpty())
    }

    @Test
    fun existingExternalReadPermissionSurvivesCancellationAndRestart() {
        read = true
        val batch = books.beginBatch(listOf(tree))
        books.endBatch(batch)
        LocalBookGrants(context).recover()
        verify(resolver, never()).releasePersistableUriPermission(tree, READ)
    }

    @Test
    fun temporaryGrantCanBeImportedButCannotBeRetained() {
        doThrow(SecurityException()).`when`(resolver).takePersistableUriPermission(tree, READ)
        assertTrue(books.beginBatch(listOf(tree)).isEmpty())
        assertFalse(books.retain("token", tree, tree, "local_1_a", null))
        assertTrue(values.isEmpty())
    }

    private fun document(id: String): Uri = mock(Uri::class.java).also { uri ->
        whenever(uri.scheme).thenReturn("content")
        whenever(uri.toString()).thenReturn("content://provider/document/$id")
    }

    @Test
    fun fullQuotaReusesExistingReadButDoesNotEvictExportOrOlderBooks() {
        read = true
        val extra = document("extra")
        val export = mock(UriPermission::class.java)
        val exportUri = document("export")
        whenever(export.isWritePermission).thenReturn(true)
        whenever(export.uri).thenReturn(exportUri)
        for ((sdk, limit) in listOf(29 to 128, 30 to 512)) {
            val grants = LocalBookGrants(context, sdk)
            // Include write-only grants and leave room for changing the export directory.
            whenever(resolver.persistedUriPermissions).thenReturn(List(limit - 3) { persisted } + export)
            val limited = mutableSetOf<Uri>()
            val batch = grants.beginBatch(listOf(extra, tree)) { limited.add(it) }
            assertEquals(setOf(tree), batch)
            assertEquals(setOf(extra), limited)
            assertFalse(grants.retain("copy", extra, extra, "local_1_a", null))
            grants.endBatch(batch)
        }
        verify(resolver, never()).takePersistableUriPermission(extra, READ)
        verify(resolver, never()).takePersistableUriPermission(tree, READ)
        assertTrue(values.isEmpty())
    }

    @Test
    fun batchCountsOnlySuccessfulNewGrantsAndReportsOverflowOncePerUri() {
        val denied = document("temporary")
        val extra = document("extra")
        val old = document("old")
        whenever(persisted.uri).thenReturn(old)
        whenever(resolver.persistedUriPermissions).thenReturn(List(125) { persisted })
        doThrow(SecurityException()).`when`(resolver).takePersistableUriPermission(denied, READ)
        val limited = mutableListOf<Uri>()
        val batch = LocalBookGrants(context, 29).beginBatch(listOf(denied, tree, extra, extra)) {
            limited.add(it)
        }
        assertEquals(setOf(tree), batch)
        assertEquals(listOf(extra), limited)
        verify(resolver).takePersistableUriPermission(tree, READ)
        verify(resolver, never()).takePersistableUriPermission(extra, READ)
        assertEquals(setOf("owned:$tree"), values.keys)
    }
}
