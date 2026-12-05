package com.example.video_converter

import android.util.AtomicFile
import org.json.JSONObject
import java.io.File

/** Private metadata only. A journal never authorizes replaying or deleting a save. */
internal class ExportJournal(private val root: File) {
    @Synchronized private fun file(id: String): AtomicFile {
        require(id.matches(Regex("[A-Za-z0-9-]{8,120}")))
        StorageCapacity.directory(root)
        return AtomicFile(File(root, "$id.json"))
    }
    @Synchronized fun read(id: String): JSONObject? {
        val target = file(id)
        if (!target.baseFile.exists() && !File(target.baseFile.path + ".bak").exists()) return null
        val bytes = target.openRead().use {
            require(it.channel.size() <= 200_000)
            it.readBytes()
        }
        require(bytes.size <= 200_000)
        return JSONObject(String(bytes, Charsets.UTF_8)).also {
            require(it.getInt("schemaVersion") == 1 && it.getString("attempt") == id)
        }
    }
    @Synchronized fun prepare(id: String, source: String, name: String, bytes: Long, sha256: String, target: String = "files") {
        require(read(id) == null && bytes > 0 && sha256.matches(Regex("[a-f0-9]{64}")))
        write(id, JSONObject().put("schemaVersion", 1).put("attempt", id).put("source", source)
            .put("target", target).put("name", name).put("bytes", bytes).put("sha256", sha256).put("phase", "prepared"))
    }
    @Synchronized fun update(id: String, phase: String, destination: String? = null, cleanupPending: Boolean = false) {
        val value = read(id) ?: throw IllegalStateException()
        value.put("phase", phase).put("cleanupPending", cleanupPending)
        if (destination != null) value.put("destination", destination)
        write(id, value)
    }
    @Synchronized fun bound(id: String, source: String, bytes: Long, sha256: String): JSONObject? = read(id)?.also {
        require(it.getString("source") == source && it.getLong("bytes") == bytes && it.getString("sha256") == sha256)
    }
    @Synchronized private fun write(id: String, value: JSONObject) {
        val target = file(id)
        val stream = target.startWrite()
        try {
            stream.write(value.toString().toByteArray(Charsets.UTF_8))
            target.finishWrite(stream)
            // AtomicFile logs certain commit failures rather than throwing.
            check(target.openRead().use { String(it.readBytes(), Charsets.UTF_8) } == value.toString())
        } catch (error: Exception) {
            target.failWrite(stream)
            throw error
        }
    }
}
