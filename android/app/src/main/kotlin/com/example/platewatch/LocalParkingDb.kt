package com.example.platewatch

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

/**
 * Penyimpanan SQLite & foto snapshot tertanam langsung di HP (internal app storage).
 * Tidak ada database parkir yang disimpan di laptop.
 */
class LocalParkingDb(private val context: Context) : SQLiteOpenHelper(
    context.applicationContext,
    DB_NAME,
    null,
    DB_VERSION,
) {
    companion object {
        private const val DB_NAME = "platewatch_local.db"
        private const val DB_VERSION = 1
        private const val TABLE_SESSIONS = "parking_sessions"
        private const val SNAPSHOT_DIR_NAME = "platewatch_snapshots"
        private const val MAX_SNAPSHOT_BYTES = 20L * 1024L * 1024L

        fun normalizePlateKey(plate: String): String {
            return plate.uppercase(Locale.ROOT).replace(Regex("[^A-Z0-9]"), "")
        }
    }

    private val dbLock = Any()

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.enableWriteAheadLogging()
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_SESSIONS (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ticket_code TEXT UNIQUE NOT NULL,
                plate_number TEXT NOT NULL,
                plate_key TEXT NOT NULL,
                status TEXT NOT NULL,
                entry_time TEXT NOT NULL,
                exit_time TEXT,
                entry_image_path TEXT,
                exit_image_path TEXT,
                entry_face_embedding TEXT,
                entry_boxes_json TEXT,
                exit_boxes_json TEXT,
                entry_plate_score REAL,
                exit_plate_score REAL,
                face_similarity REAL,
                raw_cosine REAL,
                mismatch_type TEXT,
                note TEXT
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_local_sessions_status ON $TABLE_SESSIONS(status)")
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_local_sessions_plate_key ON $TABLE_SESSIONS(plate_key)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // Versi awal 1; migrasi di masa depan ditambahkan di sini tanpa hapus data.
    }

    private fun snapshotsDir(): File {
        val dir = File(context.applicationContext.filesDir, SNAPSHOT_DIR_NAME)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    fun persistSnapshot(sourcePath: String): String {
        val cleanSrc = sourcePath.trim()
        require(cleanSrc.isNotEmpty()) { "Path sumber gambar kosong." }
        val srcFile = File(cleanSrc)
        require(srcFile.exists() && srcFile.isFile) { "File sumber gambar tidak ditemukan." }
        require(srcFile.length() in 1..MAX_SNAPSHOT_BYTES) { "Ukuran foto snapshot tidak valid." }

        val dir = snapshotsDir()
        // Jika sudah tersimpan di folder snapshot permanen aplikasi, kembalikan langsung.
        val canonicalDir = dir.canonicalFile
        val canonicalSrc = srcFile.canonicalFile
        if (canonicalSrc.parentFile == canonicalDir) {
            return canonicalSrc.absolutePath
        }

        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val suffix = UUID.randomUUID().toString().replace("-", "").take(6)
        val outFile = File(canonicalDir, "snap_${stamp}_$suffix.jpg")
        canonicalSrc.inputStream().use { input ->
            outFile.outputStream().use { output ->
                input.copyTo(output)
            }
        }
        return outFile.absolutePath
    }

    private fun newTicketCode(prefix: String): String {
        val suffix = UUID.randomUUID().toString().replace("-", "").take(8).uppercase(Locale.ROOT)
        return "$prefix-$suffix"
    }

    private fun summaryMap(db: SQLiteDatabase): Map<String, Int> {
        fun countQuery(sql: String): Int {
            db.rawQuery(sql, null).use { c ->
                return if (c.moveToFirst()) c.getInt(0) else 0
            }
        }
        val totalMasuk = countQuery("SELECT COUNT(*) FROM $TABLE_SESSIONS WHERE status IN ('ACTIVE', 'COMPLETED')")
        val totalKeluar = countQuery("SELECT COUNT(*) FROM $TABLE_SESSIONS WHERE status = 'COMPLETED'")
        val sedangDiDalam = countQuery("SELECT COUNT(*) FROM $TABLE_SESSIONS WHERE status = 'ACTIVE'")
        val totalAlarm = countQuery("SELECT COUNT(*) FROM $TABLE_SESSIONS WHERE status = 'REJECTED'")
        return mapOf(
            "total_masuk" to totalMasuk,
            "total_keluar" to totalKeluar,
            "sedang_didalam" to sedangDiDalam,
            "total_alarm" to totalAlarm,
        )
    }

    private fun Cursor.optString(col: String): String? {
        val idx = getColumnIndex(col)
        if (idx < 0 || isNull(idx)) return null
        return getString(idx)
    }

    private fun Cursor.optDouble(col: String): Double? {
        val idx = getColumnIndex(col)
        if (idx < 0 || isNull(idx)) return null
        return getDouble(idx)
    }

    private fun Cursor.toSessionMap(includeEmbedding: Boolean): Map<String, Any?> {
        val m = mutableMapOf<String, Any?>(
            "id" to getInt(getColumnIndexOrThrow("id")),
            "ticket_code" to optString("ticket_code"),
            "plate_number" to optString("plate_number"),
            "plate_key" to optString("plate_key"),
            "status" to optString("status"),
            "entry_time" to optString("entry_time"),
            "exit_time" to optString("exit_time"),
            "entry_image_path" to optString("entry_image_path"),
            "exit_image_path" to optString("exit_image_path"),
            "entry_boxes_json" to optString("entry_boxes_json"),
            "exit_boxes_json" to optString("exit_boxes_json"),
            "entry_plate_score" to optDouble("entry_plate_score"),
            "exit_plate_score" to optDouble("exit_plate_score"),
            "face_similarity" to optDouble("face_similarity"),
            "raw_cosine" to optDouble("raw_cosine"),
            "mismatch_type" to optString("mismatch_type"),
            "note" to optString("note"),
        )
        if (includeEmbedding) {
            m["entry_face_embedding"] = optString("entry_face_embedding")
        }
        return m
    }

    fun loadAll(): Map<String, Any?> {
        synchronized(dbLock) {
            val db = readableDatabase
            val active = mutableListOf<Map<String, Any?>>()
            db.rawQuery(
                "SELECT * FROM $TABLE_SESSIONS WHERE status = 'ACTIVE' ORDER BY id DESC",
                null,
            ).use { c ->
                while (c.moveToNext()) {
                    active.add(c.toSessionMap(includeEmbedding = true))
                }
            }

            val history = mutableListOf<Map<String, Any?>>()
            db.rawQuery(
                "SELECT * FROM $TABLE_SESSIONS WHERE status IN ('COMPLETED', 'REJECTED') ORDER BY id DESC",
                null,
            ).use { c ->
                while (c.moveToNext()) {
                    history.add(c.toSessionMap(includeEmbedding = false))
                }
            }

            val summary = summaryMap(db)
            return mapOf(
                "total_masuk" to summary["total_masuk"],
                "total_keluar" to summary["total_keluar"],
                "sedang_didalam" to summary["sedang_didalam"],
                "total_alarm" to summary["total_alarm"],
                "active" to active,
                "history" to history,
            )
        }
    }

    fun insertEntry(args: Map<String, Any?>): Map<String, Any?> {
        synchronized(dbLock) {
            val plateNumber = (args["plate_number"] as? String).orEmpty().trim()
            val entryTime = (args["entry_time"] as? String).orEmpty().trim()
            val requestedTicket = (args["ticket_code"] as? String)?.trim().orEmpty()
            val ticketCode = if (requestedTicket.isNotEmpty()) requestedTicket else newTicketCode("PK")
            val rawImagePath = args["entry_image_path"] as? String
            val persistedPath = if (!rawImagePath.isNullOrBlank()) persistSnapshot(rawImagePath) else null
            val embJson = args["entry_face_embedding"] as? String
            val boxesJson = (args["entry_boxes_json"] as? String) ?: "[]"
            val plateScore = (args["entry_plate_score"] as? Number)?.toDouble()
            val note = (args["note"] as? String) ?: "Sepeda motor masuk dicatat di SQLite HP"

            val plateKey = normalizePlateKey(plateNumber)
            val values = ContentValues().apply {
                put("ticket_code", ticketCode)
                put("plate_number", plateNumber)
                put("plate_key", plateKey)
                put("status", "ACTIVE")
                put("entry_time", entryTime)
                put("entry_image_path", persistedPath)
                put("entry_face_embedding", embJson)
                put("entry_boxes_json", boxesJson)
                if (plateScore != null) put("entry_plate_score", plateScore)
                put("note", note)
            }

            val db = writableDatabase
            // Hapus baris ACTIVE duplikat untuk plat yang sama agar sinkron dengan state di memori.
            db.delete(TABLE_SESSIONS, "plate_key = ? AND status = 'ACTIVE'", arrayOf(plateKey))
            val rowId = db.insertOrThrow(TABLE_SESSIONS, null, values)
            val summary = summaryMap(db)
            return mapOf(
                "id" to rowId.toInt(),
                "ticket_code" to ticketCode,
                "entry_image_path" to persistedPath,
                "total_masuk" to summary["total_masuk"],
                "total_keluar" to summary["total_keluar"],
                "sedang_didalam" to summary["sedang_didalam"],
            )
        }
    }

    fun completeExit(args: Map<String, Any?>): Map<String, Any?> {
        synchronized(dbLock) {
            val ticketCode = (args["ticket_code"] as? String)?.trim().orEmpty()
            val exitTime = (args["exit_time"] as? String).orEmpty().trim()
            val rawExitPath = args["exit_image_path"] as? String
            val persistedPath = if (!rawExitPath.isNullOrBlank()) persistSnapshot(rawExitPath) else null
            val boxesJson = (args["exit_boxes_json"] as? String) ?: "[]"
            val exitPlateScore = (args["exit_plate_score"] as? Number)?.toDouble()
            val faceSimilarity = (args["face_similarity"] as? Number)?.toDouble()
            val rawCosine = (args["raw_cosine"] as? Number)?.toDouble()
            val note = (args["note"] as? String) ?: "Wajah dan plat nomor cocok dengan data masuk"

            val values = ContentValues().apply {
                put("status", "COMPLETED")
                put("exit_time", exitTime)
                put("exit_image_path", persistedPath)
                put("exit_boxes_json", boxesJson)
                if (exitPlateScore != null) put("exit_plate_score", exitPlateScore)
                if (faceSimilarity != null) put("face_similarity", faceSimilarity)
                if (rawCosine != null) put("raw_cosine", rawCosine)
                put("note", note)
            }

            val db = writableDatabase
            var effectiveTicket = ticketCode
            val updated = if (ticketCode.isNotEmpty()) {
                db.update(
                    TABLE_SESSIONS,
                    values,
                    "ticket_code = ? AND status = 'ACTIVE'",
                    arrayOf(ticketCode),
                )
            } else {
                0
            }
            if (updated == 0) {
                val plateKey = normalizePlateKey((args["plate_number"] as? String).orEmpty())
                effectiveTicket = if (ticketCode.isNotEmpty()) ticketCode else newTicketCode("PK")
                val fallback = ContentValues(values).apply {
                    put("ticket_code", effectiveTicket)
                    put("plate_number", (args["plate_number"] as? String).orEmpty())
                    put("plate_key", plateKey)
                    put("entry_time", exitTime)
                }
                db.insertOrThrow(TABLE_SESSIONS, null, fallback)
            }
            val summary = summaryMap(db)
            return mapOf(
                "ticket_code" to effectiveTicket,
                "exit_image_path" to persistedPath,
                "total_masuk" to summary["total_masuk"],
                "total_keluar" to summary["total_keluar"],
                "sedang_didalam" to summary["sedang_didalam"],
            )
        }
    }

    fun insertRejected(args: Map<String, Any?>): Map<String, Any?> {
        synchronized(dbLock) {
            val plateNumber = (args["plate_number"] as? String).orEmpty().trim()
            val ticketCode = newTicketCode("AL")
            val entryTime = (args["entry_time"] as? String)?.trim().orEmpty()
            val exitTime = (args["exit_time"] as? String).orEmpty().trim()
            val entryImagePath = args["entry_image_path"] as? String
            val rawExitPath = args["exit_image_path"] as? String
            val persistedExit = if (!rawExitPath.isNullOrBlank()) persistSnapshot(rawExitPath) else null
            val entryBoxes = (args["entry_boxes_json"] as? String) ?: "[]"
            val exitBoxes = (args["exit_boxes_json"] as? String) ?: "[]"
            val exitPlateScore = (args["exit_plate_score"] as? Number)?.toDouble()
            val faceSimilarity = (args["face_similarity"] as? Number)?.toDouble()
            val rawCosine = (args["raw_cosine"] as? Number)?.toDouble()
            val mismatchType = (args["mismatch_type"] as? String) ?: "FACE_MISMATCH"
            val note = (args["note"] as? String) ?: "Alarm 3x verifikasi berbeda"

            val values = ContentValues().apply {
                put("ticket_code", ticketCode)
                put("plate_number", plateNumber)
                put("plate_key", normalizePlateKey(plateNumber))
                put("status", "REJECTED")
                put("entry_time", if (entryTime.isNotEmpty()) entryTime else exitTime)
                put("exit_time", exitTime)
                put("entry_image_path", entryImagePath)
                put("exit_image_path", persistedExit)
                put("entry_boxes_json", entryBoxes)
                put("exit_boxes_json", exitBoxes)
                if (exitPlateScore != null) put("exit_plate_score", exitPlateScore)
                if (faceSimilarity != null) put("face_similarity", faceSimilarity)
                if (rawCosine != null) put("raw_cosine", rawCosine)
                put("mismatch_type", mismatchType)
                put("note", note)
            }

            val db = writableDatabase
            val rowId = db.insertOrThrow(TABLE_SESSIONS, null, values)
            val summary = summaryMap(db)
            return mapOf(
                "id" to rowId.toInt(),
                "ticket_code" to ticketCode,
                "exit_image_path" to persistedExit,
                "total_masuk" to summary["total_masuk"],
                "total_keluar" to summary["total_keluar"],
                "sedang_didalam" to summary["sedang_didalam"],
            )
        }
    }

    fun clearAll() {
        synchronized(dbLock) {
            writableDatabase.delete(TABLE_SESSIONS, null, null)
            val dir = File(context.applicationContext.filesDir, SNAPSHOT_DIR_NAME)
            if (dir.exists() && dir.isDirectory) {
                dir.listFiles()?.forEach { file ->
                    if (file.isFile) file.delete()
                }
            }
        }
    }
}
