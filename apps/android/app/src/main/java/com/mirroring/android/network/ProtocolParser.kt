package com.mirroring.android.network

import java.util.Base64

sealed class Json {
    object Null : Json()
    data class Str(val s: String) : Json()
    data class Num(val n: Double) : Json()
    data class Bool(val b: Boolean) : Json()
    data class Arr(val list: List<Json>) : Json()
    data class Obj(val map: Map<String, Json>) : Json()
}

class JsonException(message: String) : Exception(message)

object JsonParser {
    fun parse(text: String): Json {
        val p = Parser(text)
        val value = p.value()
        p.skipWs()
        if (p.i < p.s.length) throw JsonException("unexpected trailing content at position ${p.i}")
        return value
    }

    private class Parser(val s: String) {
        var i = 0
        fun skipWs() {
            while (i < s.length && s[i].isWhitespace()) i++
        }
        private fun peek(): Char = s[i]
        private fun nextChar(): Char { val c = s[i]; i++; return c }
        private fun expect(c: Char) {
            if (peek() != c) throw JsonException("expected '$c' at position $i")
            i++
        }
        fun value(): Json {
            skipWs()
            return when (peek()) {
                '{' -> readObject()
                '[' -> readArray()
                '"' -> Json.Str(readString())
                't', 'f' -> readBool()
                'n' -> readNull()
                else -> readNumber()
            }
        }
        private fun readObject(): Json {
            expect('{')
            skipWs()
            val map = linkedMapOf<String, Json>()
            if (peek() == '}') { i++; return Json.Obj(map) }
            while (true) {
                skipWs()
                val key = readString()
                skipWs()
                expect(':')
                map[key] = value()
                skipWs()
                when (peek()) {
                    ',' -> { i++; continue }
                    '}' -> { i++; break }
                    else -> throw JsonException("expected ',' or '}' at position $i")
                }
            }
            return Json.Obj(map)
        }
        private fun readArray(): Json {
            expect('[')
            skipWs()
            val list = mutableListOf<Json>()
            if (peek() == ']') { i++; return Json.Arr(list) }
            while (true) {
                skipWs()
                list.add(value())
                skipWs()
                when (peek()) {
                    ',' -> { i++; continue }
                    ']' -> { i++; break }
                    else -> throw JsonException("expected ',' or ']' at position $i")
                }
            }
            return Json.Arr(list)
        }
        private fun readString(): String {
            expect('"')
            val sb = StringBuilder()
            while (true) {
                val c = nextChar()
                when {
                    c == '"' -> return sb.toString()
                    c == '\\' -> {
                        val e = nextChar()
                        sb.append(when (e) {
                            '"' -> '"'; '\\' -> '\\'; '/' -> '/'; 'b' -> '\u0008'; 'f' -> '\u000c'
                            'n' -> '\n'; 'r' -> '\r'; 't' -> '\t'
                            'u' -> {
                                val hex = s.substring(i, i + 4)
                                i += 4
                                Integer.parseInt(hex, 16).let { cp ->
                                    if (cp > 0xFFFF) {
                                        // surrogate pair (rare); best effort
                                        val high = 0xD800 + (cp - 0x10000) / 0x400
                                        val low = 0xDC00 + (cp - 0x10000) % 0x400
                                        Character.toChars(high).joinToString("") + Character.toChars(low).joinToString("")
                                    } else {
                                        Character.toChars(cp).joinToString("")
                                    }
                                }
                            }
                            else -> throw JsonException("invalid escape '\\$e'")
                        })
                    }
                    else -> sb.append(c)
                }
            }
        }
        private fun readNumber(): Json {
            val start = i
            if (peek() == '-') i++
            while (i < s.length && s[i].isDigit()) i++
            if (i < s.length && s[i] == '.') {
                i++
                while (i < s.length && s[i].isDigit()) i++
            }
            if (i < s.length && (s[i] == 'e' || s[i] == 'E')) {
                i++
                if (i < s.length && (s[i] == '+' || s[i] == '-')) i++
                while (i < s.length && s[i].isDigit()) i++
            }
            return Json.Num(s.substring(start, i).toDouble())
        }
        private fun readBool(): Json {
            val c = peek()
            val expected = if (c == 't') "true" else "false"
            for (idx in expected.indices) {
                if (i + idx >= s.length || s[i + idx] != expected[idx]) {
                    throw JsonException("invalid literal at position $i")
                }
            }
            i += expected.length
            return Json.Bool(c == 't')
        }
        private fun readNull(): Json {
            expect('n'); expect('u'); expect('l'); expect('l')
            return Json.Null
        }
    }
}

private fun requireObject(value: Json): Json.Obj {
    if (value !is Json.Obj) throw JsonException("expected object")
    return value
}
private fun requireString(obj: Json.Obj, name: String): String {
    val v = obj.map[name] ?: throw JsonException("missing field '$name'")
    if (v !is Json.Str) throw JsonException("field '$name' must be a string")
    return v.s
}
private fun requireInt(obj: Json.Obj, name: String): Int {
    val v = requireNumber(obj, name)
    if (v != v.toInt().toDouble() || v < Int.MIN_VALUE.toDouble() || v > Int.MAX_VALUE.toDouble())
        throw JsonException("field '$name' must be an integer")
    return v.toInt()
}
private fun requireIntInRange(obj: Json.Obj, name: String, min: Int, max: Int): Int {
    val v = requireInt(obj, name)
    if (v < min || v > max) throw JsonException("field '$name' out of range")
    return v
}
private fun requireIntArrayInRange(
    obj: Json.Obj, name: String, count: Int, min: Int, max: Int
): List<Int> {
    val raw = obj.map[name] ?: throw JsonException("missing field '$name'")
    if (raw !is Json.Arr) throw JsonException("field '$name' must be an array")
    if (raw.list.size != count) throw JsonException("field '$name' must have $count entries")
    return raw.list.map { item ->
        if (item !is Json.Num) throw JsonException("field '$name' must contain integers")
        val v = item.n
        if (v != v.toInt().toDouble() || v < min.toDouble() || v > max.toDouble()) {
            throw JsonException("field '$name' entry out of range")
        }
        v.toInt()
    }
}
private fun requireLongInRange(obj: Json.Obj, name: String, min: Long, max: Long): Long {
    val v = requireNumber(obj, name)
    if (v != Math.floor(v) || v < min.toDouble() || v > max.toDouble())
        throw JsonException("field '$name' out of range")
    return v.toLong()
}
private fun requireEnum(obj: Json.Obj, name: String, allowed: Set<String>): String {
    val v = requireString(obj, name)
    if (v !in allowed) throw JsonException("invalid $name '$v'")
    return v
}
private fun requireEnumInt(obj: Json.Obj, name: String, allowed: Set<Int>): Int {
    val v = requireInt(obj, name)
    if (v !in allowed) throw JsonException("invalid $name '$v'")
    return v
}
private fun requireObjectField(obj: Json.Obj, name: String): Json.Obj {
    val v = obj.map[name] ?: throw JsonException("missing field '$name'")
    if (v !is Json.Obj) throw JsonException("field '$name' must be an object")
    return v
}
private fun requireNumber(obj: Json.Obj, name: String): Double {
    val v = obj.map[name] ?: throw JsonException("missing field '$name'")
    if (v !is Json.Num) throw JsonException("field '$name' must be a number")
    return v.n
}
private fun requireBool(obj: Json.Obj, name: String): Boolean {
    val v = obj.map[name] ?: throw JsonException("missing field '$name'")
    if (v !is Json.Bool) throw JsonException("field '$name' must be a boolean")
    return v.b
}
private fun requireType(obj: Json.Obj, expected: String) {
    val v = requireString(obj, "type")
    if (v != expected) throw JsonException("unknown message type '$v'")
}
private fun requireVersion(obj: Json.Obj) {
    val v = requireInt(obj, "version")
    if (v != ProtocolParser.VERSION) throw JsonException("unsupported version $v")
}
private fun requireDeviceId(obj: Json.Obj) {
    val id = requireString(obj, "device_id")
    if (!deviceIdPattern.matches(id)) throw JsonException("invalid device_id")
}
private fun requireNoExtraFields(obj: Json.Obj, allowed: Set<String>) {
    val extra = obj.map.keys - allowed
    if (extra.isNotEmpty()) throw JsonException("unknown fields: ${extra.sorted()}")
}
private val deviceIdPattern = "^[A-Za-z0-9_-]{8,64}$".toRegex()
private val tokenPattern = "^[A-Za-z0-9_-]{32,256}$".toRegex()
private val pairRequestTokenPattern = "^([A-Za-z0-9_-]{32,256}|[0-9]{9})$".toRegex()
private val fingerprintPattern = "^[0-9a-f]{64}$".toRegex()
private fun requireFingerprint(obj: Json.Obj, name: String): String {
    val v = requireString(obj, name)
    if (!fingerprintPattern.matches(v)) throw JsonException("field '$name' must be a 64-char lowercase hex fingerprint")
    return v
}

data class PairRequest(
    val type: String,
    val version: Int,
    val deviceId: String,
    val deviceName: String,
    val platform: String,
    val token: String,
    val deviceCertFingerprint: String,
) : SignalingMessage

data class PairResult(
    val type: String,
    val version: Int,
    val deviceId: String,
    val success: Boolean,
    val macName: String?,
    val reason: String?,
) : SignalingMessage

data class VideoParams(
    val codec: String,
    val profile: String,
    val level: Int,
    val width: Int,
    val height: Int,
    val fps: Int,
    val bitrateBps: Int,
    val keyframeIntervalMs: Int,
)

data class AudioParams(
    val codec: String,
    val sampleRate: Int,
    val channels: Int,
    val bitrateBps: Int,
)

data class SessionSecurity(
    val ssrc: Long,
)

data class SessionAnswerSecurity(
    val token: String,
    val mediaSecretHex: String? = null,
)

data class SessionOffer(
    val type: String,
    val version: Int,
    val deviceId: String,
    val sessionId: String,
    val direction: String,
    val transport: String,
    val mediaPort: Int,
    val video: VideoParams,
    val audio: AudioParams,
    val security: SessionSecurity,
) : SignalingMessage

data class SessionAnswer(
    val type: String,
    val version: Int,
    val deviceId: String,
    val sessionId: String,
    val transport: String,
    val mediaPort: Int,
    val video: VideoParams,
    val audio: AudioParams,
    val security: SessionAnswerSecurity,
) : SignalingMessage

data class KeyframeRequest(
    val type: String,
    val version: Int,
    val deviceId: String,
    val sessionId: String,
    val ssrc: Long,
    val reason: String,
) : SignalingMessage

data class SessionStarted(
    val type: String,
    val version: Int,
    val deviceId: String,
    val sessionId: String,
    val direction: String,
) : SignalingMessage

data class SessionStopped(
    val type: String,
    val version: Int,
    val deviceId: String,
    val sessionId: String,
    val reason: String,
) : SignalingMessage

data class ConnectionFailed(
    val type: String,
    val version: Int,
    val deviceId: String,
    val sessionId: String,
    val code: String,
    val message: String,
) : SignalingMessage

data class ClipboardFormat(
    val mime: String,
    val size: Int,
    val sha256: String,
    val data: ByteArray? = null,
)

data class ClipboardSync(
    val type: String = "clipboard_sync",
    val version: Int,
    val deviceId: String,
    val sessionId: String?,
    val clipId: String,
    val origin: String,
    val formats: List<ClipboardFormat>,
    val chunkCounts: List<Int>,
) : SignalingMessage

data class ClipboardChunk(
    val type: String = "clipboard_chunk",
    val version: Int,
    val deviceId: String,
    val sessionId: String?,
    val clipId: String,
    val formatIndex: Int,
    val index: Int,
    val total: Int,
    val data: ByteArray,
    val sha256: String,
) : SignalingMessage

sealed interface SignalingMessage

data class QrPayload(
    val v: Int,
    val macDeviceId: String,
    val fingerprintSha256: String,
    val token: String,
    val expiresAt: String,
)

class ProtocolException(message: String) : Exception(message)

private val directions = setOf("android_to_mac", "mac_to_android")
private val transportTypes = setOf("wifi", "usb", "udp")
private val videoCodecs = setOf("h264", "hevc")
private val videoProfiles = setOf("constrained_baseline", "baseline", "main")
private val audioCodecs = setOf("aac_lc")
private val stopReasons = setOf(
    "user_stopped", "capture_stopped", "permission_revoked",
    "peer_disconnected", "connection_lost", "error",
)
private val failureCodes = setOf(
    "peer_unreachable", "media_failed", "negotiation_failed", "timeout",
    "capture_unavailable", "permission_denied", "protocol_error", "internal_error",
    "unpaired_device", "identity_changed",
)
private val keyframeReasons = setOf("packet_loss", "decode_error", "quality_change", "startup")
private val sessionIdPattern = "^[A-Za-z0-9_-]{8,64}$".toRegex()
private val clipboardMimes = setOf("text/plain", "text/html", "image/png")
private val clipboardOrigins = setOf("android", "macos")
private const val clipboardMaxFormats = 3
private val clipboardMaxTextBytes = 1_048_576L
private val clipboardMaxImageBytes = 10_485_760L
private val clipboardInlineMaxBytes = 262_144L
private val clipboardMaxChunkBytes = 65_536L
private val uuidPattern = "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$".toRegex()

private fun expectedChunkCount(size: Int): Int {
    if (size <= 0) return 0
    return ((size.toLong() + clipboardMaxChunkBytes - 1) / clipboardMaxChunkBytes).toInt()
}

private fun parseVideoParams(obj: Json.Obj): VideoParams {
    requireNoExtraFields(obj, setOf(
        "codec", "profile", "level", "width", "height", "fps", "bitrate_bps", "keyframe_interval_ms",
    ))
    return VideoParams(
        codec = requireEnum(obj, "codec", videoCodecs),
        profile = requireEnum(obj, "profile", videoProfiles),
        level = requireIntInRange(obj, "level", 30, 62),
        width = requireIntInRange(obj, "width", 16, 1920),
        height = requireIntInRange(obj, "height", 16, 1920),
        fps = requireIntInRange(obj, "fps", 1, 144),
        bitrateBps = requireIntInRange(obj, "bitrate_bps", 100_000, 50_000_000),
        keyframeIntervalMs = requireIntInRange(obj, "keyframe_interval_ms", 0, 5000),
    )
}

private fun parseAudioParams(obj: Json.Obj): AudioParams {
    requireNoExtraFields(obj, setOf("codec", "sample_rate", "channels", "bitrate_bps"))
    return AudioParams(
        codec = requireEnum(obj, "codec", audioCodecs),
        sampleRate = requireEnumInt(obj, "sample_rate", setOf(44100, 48000)),
        channels = requireIntInRange(obj, "channels", 1, 2),
        bitrateBps = requireIntInRange(obj, "bitrate_bps", 16_000, 512_000),
    )
}

private fun requireSessionId(obj: Json.Obj): String {
    val id = requireString(obj, "session_id")
    if (!sessionIdPattern.matches(id)) throw JsonException("invalid session_id")
    return id
}

object ProtocolParser {
    const val VERSION = 3

    fun parseSessionMessage(json: String): SignalingMessage {
        val obj = requireObject(JsonParser.parse(json))
        val type = requireString(obj, "type")
        return when (type) {
            "pair_request" -> parsePairRequest(json)
            "pair_result" -> parsePairResult(json)
            "session_offer" -> parseSessionOffer(json)
            "session_answer" -> parseSessionAnswer(json)
            "keyframe_request" -> parseKeyframeRequest(json)
            "session_started" -> parseSessionStarted(json)
            "session_stopped" -> parseSessionStopped(json)
            "connection_failed" -> parseConnectionFailed(json)
            "clipboard_sync" -> parseClipboardSync(json)
            "clipboard_chunk" -> parseClipboardChunk(json)
            else -> throw JsonException("unknown message type '$type'")
        }
    }

    fun parsePairRequest(json: String): PairRequest {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "pair_request")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf(
            "type", "version", "device_id", "device_name", "platform", "token", "device_cert_fingerprint"
        ))
        return PairRequest(
            type = "pair_request",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            deviceName = requireString(obj, "device_name"),
            platform = requireString(obj, "platform"),
            token = requireString(obj, "token").also {
                if (!pairRequestTokenPattern.matches(it)) throw JsonException("invalid token")
            },
            deviceCertFingerprint = requireFingerprint(obj, "device_cert_fingerprint"),
        )
    }

    fun parsePairResult(json: String): PairResult {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "pair_result")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf("type", "version", "device_id", "success", "mac_name", "reason"))
        val success = requireBool(obj, "success")
        val macName: String? = if (obj.map.containsKey("mac_name")) {
            val v = obj.map["mac_name"]!!
            if (v !is Json.Str) throw JsonException("mac_name must be a string")
            v.s.takeIf { it.isNotEmpty() }
        } else null
        var reason: String? = null
        if (obj.map.containsKey("reason")) {
            val v = obj.map["reason"]!!
            if (v !is Json.Str) throw JsonException("reason must be a string")
            reason = v.s
        }
        if (success) {
            if (macName == null || macName.isEmpty()) throw JsonException("pair_result success requires mac_name")
        } else {
            if (reason == null || reason.isEmpty())
                throw JsonException("pair_result failure requires reason")
        }
        return PairResult("pair_result", VERSION, requireString(obj, "device_id"), success, macName, reason)
    }

    fun parseSessionOffer(json: String): SessionOffer {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "session_offer")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf(
            "type", "version", "device_id", "session_id", "direction",
            "transport", "media_port", "video", "audio", "security",
        ))
        val security = requireObjectField(obj, "security")
        requireNoExtraFields(security, setOf("ssrc"))
        return SessionOffer(
            type = "session_offer",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = requireSessionId(obj),
            direction = requireEnum(obj, "direction", directions),
            transport = requireEnum(obj, "transport", transportTypes),
            mediaPort = requireIntInRange(obj, "media_port", 1024, 65535),
            video = parseVideoParams(requireObjectField(obj, "video")),
            audio = parseAudioParams(requireObjectField(obj, "audio")),
            security = SessionSecurity(
                ssrc = requireLongInRange(security, "ssrc", 1, 4_294_967_295L),
            ),
        )
    }

    fun parseSessionAnswer(json: String): SessionAnswer {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "session_answer")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf(
            "type", "version", "device_id", "session_id",
            "transport", "media_port", "video", "audio", "security",
        ))
        val security = requireObjectField(obj, "security")
        requireNoExtraFields(security, setOf("token", "media_secret_hex"))
        val token = requireString(security, "token")
        if (!tokenPattern.matches(token)) throw JsonException("invalid media token")
        var mediaSecretHex: String? = null
        if (security.map.containsKey("media_secret_hex")) {
            mediaSecretHex = requireString(security, "media_secret_hex")
            if (!fingerprintPattern.matches(mediaSecretHex)) {
                throw JsonException("field 'media_secret_hex' must be a 64-char lowercase hex secret")
            }
        }
        var transport = requireEnum(obj, "transport", transportTypes)
        if (transport == "udp" && mediaSecretHex == null) {
            throw JsonException("media_secret_hex is required for udp transport")
        }
        return SessionAnswer(
            type = "session_answer",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = requireSessionId(obj),
            transport = transport,
            mediaPort = requireIntInRange(obj, "media_port", 1024, 65535),
            video = parseVideoParams(requireObjectField(obj, "video")),
            audio = parseAudioParams(requireObjectField(obj, "audio")),
            security = SessionAnswerSecurity(token = token, mediaSecretHex = mediaSecretHex),
        )
    }

    fun parseKeyframeRequest(json: String): KeyframeRequest {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "keyframe_request")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf("type", "version", "device_id", "session_id", "ssrc", "reason"))
        return KeyframeRequest(
            type = "keyframe_request",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = requireSessionId(obj),
            ssrc = requireLongInRange(obj, "ssrc", 1, 4_294_967_295L),
            reason = requireEnum(obj, "reason", keyframeReasons),
        )
    }

    fun parseSessionStarted(json: String): SessionStarted {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "session_started")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf("type", "version", "device_id", "session_id", "direction"))
        return SessionStarted(
            type = "session_started",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = requireSessionId(obj),
            direction = requireEnum(obj, "direction", directions),
        )
    }

    fun parseSessionStopped(json: String): SessionStopped {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "session_stopped")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf("type", "version", "device_id", "session_id", "reason"))
        return SessionStopped(
            type = "session_stopped",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = requireSessionId(obj),
            reason = requireEnum(obj, "reason", stopReasons),
        )
    }

    fun parseConnectionFailed(json: String): ConnectionFailed {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "connection_failed")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf("type", "version", "device_id", "session_id", "code", "message"))
        val message = requireString(obj, "message")
        if (message.isBlank() || message.length > 256) throw JsonException("invalid message")
        return ConnectionFailed(
            type = "connection_failed",
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = requireSessionId(obj),
            code = requireEnum(obj, "code", failureCodes),
            message = message,
        )
    }

    fun parseClipboardSync(json: String): ClipboardSync {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "clipboard_sync")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf(
            "type", "version", "device_id", "session_id", "clip_id", "origin", "formats", "chunk_counts"
        ))
        val clipId = requireString(obj, "clip_id")
        if (!uuidPattern.matches(clipId)) throw JsonException("invalid clip_id")
        val origin = requireEnum(obj, "origin", clipboardOrigins)
        val sessionId: String? = if (obj.map.containsKey("session_id")) {
            val v = requireString(obj, "session_id")
            if (!sessionIdPattern.matches(v)) throw JsonException("invalid session_id")
            v
        } else null
        val formatsObj = obj.map["formats"] ?: throw JsonException("missing field 'formats'")
        if (formatsObj !is Json.Arr) throw JsonException("field 'formats' must be an array")
        val formatsList = formatsObj.list
        if (formatsList.isEmpty() || formatsList.size > clipboardMaxFormats) {
            throw JsonException("invalid formats length")
        }
        val seenMimes = mutableSetOf<String>()
        val formats = formatsList.map { fmt ->
            val fmtObj = requireObject(fmt)
            requireNoExtraFields(fmtObj, setOf("mime", "size", "sha256", "data"))
            val mime = requireString(fmtObj, "mime")
            if (!clipboardMimes.contains(mime) || !seenMimes.add(mime)) {
                throw JsonException("invalid or duplicate mime '$mime'")
            }
            val size = requireInt(fmtObj, "size")
            val mimeCap = if (mime == "image/png") clipboardMaxImageBytes else clipboardMaxTextBytes
            if (size < 0 || size > mimeCap) throw JsonException("size out of range for $mime")
            val sha256 = requireString(fmtObj, "sha256")
            if (!fingerprintPattern.matches(sha256)) throw JsonException("invalid sha256")
            var data: ByteArray? = null
            if (fmtObj.map.containsKey("data")) {
                if (mime == "image/png") throw JsonException("image/png must be chunked")
                if (size > clipboardInlineMaxBytes) throw JsonException("data too large for inline")
                val dataStr = requireString(fmtObj, "data")
                data = try {
                    Base64.getDecoder().decode(dataStr)
                } catch (e: IllegalArgumentException) {
                    throw JsonException("invalid data")
                }
                if (data.size != size) throw JsonException("invalid data")
            }
            ClipboardFormat(mime = mime, size = size, sha256 = sha256, data = data)
        }
        val chunkCounts = requireIntArrayInRange(
            obj, "chunk_counts", formats.size, 0, 10_000
        )
        var totalChunks = 0
        for (i in formats.indices) {
            val fmt = formats[i]
            if (fmt.data != null) {
                if (chunkCounts[i] != 0) throw JsonException("inline format must have 0 chunks")
            } else {
                val expected = expectedChunkCount(fmt.size)
                if (fmt.size <= 0 || chunkCounts[i] != expected) {
                    throw JsonException("chunk count does not match format size")
                }
                totalChunks += chunkCounts[i]
            }
        }
        if (totalChunks > 10_000) throw JsonException("too many chunks")
        return ClipboardSync(
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = sessionId,
            clipId = clipId,
            origin = origin,
            formats = formats,
            chunkCounts = chunkCounts,
        )
    }

    fun parseClipboardChunk(json: String): ClipboardChunk {
        val obj = requireObject(JsonParser.parse(json))
        requireType(obj, "clipboard_chunk")
        requireVersion(obj)
        requireDeviceId(obj)
        requireNoExtraFields(obj, setOf(
            "type", "version", "device_id", "session_id", "clip_id", "format_index", "index", "total", "data", "sha256"
        ))
        val clipId = requireString(obj, "clip_id")
        if (!uuidPattern.matches(clipId)) throw JsonException("invalid clip_id")
        val formatIndex = requireIntInRange(obj, "format_index", 0, clipboardMaxFormats - 1)
        val index = requireIntInRange(obj, "index", 0, 9999)
        val total = requireIntInRange(obj, "total", 1, 10000)
        if (index >= total) throw JsonException("index out of range")
        val dataStr = requireString(obj, "data")
        val data = Base64.getDecoder().decode(dataStr)
        if (data == null || data.isEmpty() || data.size > clipboardMaxChunkBytes) throw JsonException("invalid data")
        val sha256 = requireString(obj, "sha256")
        if (!fingerprintPattern.matches(sha256)) throw JsonException("invalid sha256")
        val sessionId: String? = if (obj.map.containsKey("session_id")) {
            val v = requireString(obj, "session_id")
            if (!sessionIdPattern.matches(v)) throw JsonException("invalid session_id")
            v
        } else null
        return ClipboardChunk(
            version = VERSION,
            deviceId = requireString(obj, "device_id"),
            sessionId = sessionId,
            clipId = clipId,
            formatIndex = formatIndex,
            index = index,
            total = total,
            data = data,
            sha256 = sha256,
        )
    }

    fun parseQrPayload(json: String): QrPayload {
        val obj = requireObject(JsonParser.parse(json))
        val v = requireInt(obj, "v")
        if (v != 1) throw JsonException("unsupported QR version $v")
        requireNoExtraFields(obj, setOf("v", "mac_device_id", "fingerprint_sha256", "token", "expires_at"))
        val macDeviceId = requireString(obj, "mac_device_id")
        if (!deviceIdPattern.matches(macDeviceId)) throw JsonException("invalid mac_device_id")
        return QrPayload(
            v = v,
            macDeviceId = macDeviceId,
            fingerprintSha256 = requireFingerprint(obj, "fingerprint_sha256"),
            token = requireString(obj, "token").also {
                if (!tokenPattern.matches(it)) throw JsonException("invalid token")
            },
            expiresAt = requireString(obj, "expires_at"),
        )
    }
}
