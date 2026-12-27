package com.fqapp.fqapp

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assume.assumeNoException
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files

class DownloadsPluginTest {
    @get:Rule val temporary = TemporaryFolder()

    private fun staged(): File = File(temporary.newFolder("epub-export-test"), "book.epub")

    private fun save(arguments: Map<*, *>, name: String = "山行.epub"): ByteArray? =
        withEpubExport(temporary.root, name, arguments) { write ->
            val output = ByteArrayOutputStream()
            write(output)
            output.toByteArray()
        }

    @Test fun acceptsBytesOrAnIntOrLongSizedFileAndLeavesCleanupToTheCaller() {
        val bytes = ByteArray(128 * 1024 + 17) { it.toByte() }
        val file = staged().apply { writeBytes(bytes) }
        assertArrayEquals(bytes, save(mapOf("bytes" to bytes)))
        for (size in listOf<Number>(bytes.size, file.length())) {
            assertArrayEquals(bytes, save(mapOf("sourcePath" to file.path, "size" to size), "山行.EPUB"))
        }
        assertArrayEquals(bytes, file.readBytes())
    }

    @Test fun rejectsAmbiguousOrInvalidSourcesBeforeCreatingAnOutput() {
        val file = staged().apply { writeBytes(byteArrayOf(1)) }
        val args = mapOf("sourcePath" to file.path, "size" to 1)
        assertNull(save(args, "book.txt"))
        for (invalid in listOf(
            args + ("bytes" to byteArrayOf(2)),
            args - "size",
            args + ("size" to 1.0),
            args + ("size" to 2L),
            args + ("size" to 128L * 1024 * 1024 + 1),
            mapOf("bytes" to byteArrayOf()),
        )) {
            assertNull(withEpubExport<Unit>(temporary.root, "book.epub", invalid) { error("Output opened") })
        }
        file.writeBytes(byteArrayOf())
        assertNull(save(args + ("size" to 0)))
    }

    @Test fun acceptsOnlyTheFixedFileInsideAnExportFolderInTheCacheRoot() {
        val cache = temporary.newFolder("cache")
        for (path in listOf(
            "epub-export-abc/book.epub",
            "cache/other/book.epub",
            "cache/epub-export-/book.epub",
            "cache/epub-export-abc/other.epub",
            "cache/nested/epub-export-abc/book.epub",
        )) {
            val file = File(temporary.root, path)
            file.parentFile!!.mkdirs()
            file.writeBytes(byteArrayOf(1))
            val args = mapOf("sourcePath" to file.path, "size" to 1)
            assertNull(withEpubExport<Unit>(cache, "book.epub", args) { error("Output opened") })
        }
    }

    @Test fun rejectsAStagedFileThatRedirectsToAnotherCacheEntry() {
        val target = temporary.newFile("other.epub").apply { writeBytes(byteArrayOf(1)) }
        val file = staged()
        try {
            Files.createSymbolicLink(file.toPath(), target.toPath())
        } catch (error: IOException) {
            assumeNoException("Creating symbolic links requires filesystem support", error)
        }
        assertNull(save(mapOf("sourcePath" to file.path, "size" to 1)))
    }

    @Test fun aChangedFileAbortsTheDestinationWrite() {
        val file = staged().apply { writeBytes(byteArrayOf(1)) }
        val args = mapOf("sourcePath" to file.path, "size" to 1)
        assertThrows(IOException::class.java) {
            withEpubExport(temporary.root, "book.epub", args) { write ->
                file.appendBytes(byteArrayOf(2))
                write(ByteArrayOutputStream())
            }
        }
    }
}
