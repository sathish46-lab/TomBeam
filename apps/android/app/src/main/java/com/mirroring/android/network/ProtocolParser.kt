package com.mirroring.android.network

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
)

data class PairResult(
    val type: String,
    val version: Int,
    val deviceId: String,
    val success: Boolean,
    val macName: String?,
    val reason: String?,
)

data class QrPayload(
    val v: Int,
    val macDeviceId: String,
    val fingerprintSha256: String,
    val token: String,
    val expiresAt: String,
)

class ProtocolException(message: String) : Exception(message)

object ProtocolParser {
    const val VERSION = 1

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
                if (!tokenPattern.matches(it)) throw JsonException("invalid token")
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
