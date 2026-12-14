package com.khanweather.app

import com.khanweather.core.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.UUID

/**
 * "What's it doing now?" reports: this phone's own, kept for an hour in Prefs, and the relay's
 * (family phones nearby), as in ConditionReports.swift. POST /v1/report sends one, DELETE takes it
 * back, GET /v1/reports lists the last hour's within 15 km. A report that disagrees with what the
 * Now card showed gets a second look on the relay (tools/learn/recheck.py); [check] asks for it.
 */
object Reports {
    private const val KEY = "conditionReports"
    private const val HOST = "https://weather-relay.khanofmilton.ca"
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    @Serializable
    private data class Wire(
        val id: String, val kind: String, val t: Double, val lat: Double, val lon: Double,
        val shown: String? = null, val by: String? = null,
    )

    @Serializable
    private data class Listing(val reports: List<ReportWire> = emptyList())

    @Serializable
    private data class Answer(val recheck: String? = null)

    enum class SendResult {
        failed, sent,
        /** The relay is looking again at the spot; ask [check] in a few seconds. */
        checking,
    }

    /** An id this phone makes once and sends with its reports, so the relay can keep each
     *  reporter's track record (it keeps only a short hash of it). Nothing else about the phone
     *  is sent. */
    private val reporterId: String get() {
        Prefs.prefs.getString("reporterID", null)?.let { return it }
        val id = UUID.randomUUID().toString()
        Prefs.prefs.edit().putString("reporterID", id).apply()
        return id
    }

    fun mine(now: Epoch = nowEpoch()): List<ConditionReport> {
        val raw = runCatching { Prefs.prefs.getString(KEY, null) }.getOrNull() ?: return emptyList()
        val all = runCatching { json.decodeFromString(ListSerializer(ConditionReport.serializer()), raw) }.getOrNull() ?: return emptyList()
        return all.filter { now - it.time < 3600 }
    }

    private fun save(list: List<ConditionReport>) {
        Prefs.prefs.edit().putString(KEY, json.encodeToString(ListSerializer(ConditionReport.serializer()), list)).apply()
    }

    fun add(r: ConditionReport) = save(mine() + r)

    /** Keeps the relay's second look on this phone's report. */
    fun setCheck(check: ReportCheck?, id: String) =
        save(mine().map { if (it.id == id) it.copy(check = check) else it })

    /** Undo: forgets this phone's reports near `c` and returns their ids for the relay. */
    fun removeMine(c: Coordinate): List<String> {
        val all = mine()
        val gone = all.filter { distanceKm(it.coordinate, c) <= ConditionReport.MAX_KM }
        save(all - gone.toSet())
        return gone.map { it.id }
    }

    private fun round3(v: Double) = Math.round(v * 1000) / 1000.0

    suspend fun send(r: ConditionReport): SendResult = withContext(Dispatchers.IO) {
        runCatching {
            val body = json.encodeToString(Wire.serializer(),
                Wire(r.id, r.kind.name, r.time, round3(r.latitude), round3(r.longitude),
                     shown = r.shown?.name, by = reporterId))
            val conn = (URL("$HOST/v1/report").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"; doOutput = true; connectTimeout = 6000; readTimeout = 6000
                setRequestProperty("Content-Type", "application/json")
            }
            try {
                conn.outputStream.use { it.write(body.toByteArray()) }
                if (conn.responseCode != 200) SendResult.failed else {
                    val text = conn.inputStream.bufferedReader().readText()
                    val answer = runCatching { json.decodeFromString(Answer.serializer(), text) }.getOrNull()
                    if (answer?.recheck == "pending") SendResult.checking else SendResult.sent
                }
            } finally { conn.disconnect() }
        }.getOrDefault(SendResult.failed)
    }

    /** The relay's second look at report [id], once it's in the relay's list near [c]. */
    suspend fun check(id: String, c: Coordinate): ReportCheck? = nearby(c).firstOrNull { it.id == id }?.check

    suspend fun withdraw(ids: List<String>) = withContext(Dispatchers.IO) {
        for (id in ids) runCatching {
            val conn = (URL("$HOST/v1/report").openConnection() as HttpURLConnection).apply {
                requestMethod = "DELETE"; doOutput = true; connectTimeout = 6000; readTimeout = 6000
                setRequestProperty("Content-Type", "application/json")
            }
            try {
                conn.outputStream.use { it.write("""{"id":"$id"}""".toByteArray()) }
                conn.responseCode
            } finally { conn.disconnect() }
        }
    }

    /** Everyone's reports near `c` from the relay (this phone's come back too). */
    suspend fun nearby(c: Coordinate): List<ConditionReport> = withContext(Dispatchers.IO) {
        runCatching {
            val u = String.format(Locale.US, "$HOST/v1/reports?lat=%.3f&lon=%.3f", c.latitude, c.longitude)
            val conn = (URL(u).openConnection() as HttpURLConnection).apply { connectTimeout = 4000; readTimeout = 4000 }
            try {
                if (conn.responseCode != 200) return@runCatching emptyList()
                json.decodeFromString(Listing.serializer(), conn.inputStream.bufferedReader().readText()).reports.mapNotNull { it.report() }
            } finally { conn.disconnect() }
        }.getOrDefault(emptyList())
    }

    /** This phone's and the relay's, merged. */
    suspend fun all(c: Coordinate): List<ConditionReport> = ConditionReport.merged(mine(), nearby(c))
}
