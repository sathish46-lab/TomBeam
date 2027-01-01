package com.mirroring.android.domain

import android.content.Context
import android.os.Build
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.mirroring.android.BuildConfig
import com.mirroring.android.network.PairResult
import com.mirroring.android.network.PinnedTlsClient
import com.mirroring.android.network.ProtocolParser
import com.mirroring.android.network.QrPayload
import com.mirroring.android.screen.session.ClipboardSender
import com.mirroring.android.screen.session.ClipboardSyncService
import com.mirroring.android.ui.state.PairErrorKind
import com.mirroring.android.ui.state.PairUiState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** The phone only scans and sends. The Mac creates and checks pairing codes. */
class PairingViewModel private constructor(private val context: Context) : ViewModel() {
    private val store = PairingStore(context = context)
    private val _uiState = MutableStateFlow<PairUiState>(PairUiState.Empty)
    val uiState: StateFlow<PairUiState> = _uiState.asStateFlow()
    private val _pairedDevices = MutableStateFlow(emptyMap<String, PairedDevice>())
    val pairedDevices: StateFlow<Map<String, PairedDevice>> = _pairedDevices.asStateFlow()

    /// Fingerprint confirmation flow for manual check-code entry.
    /// null = idle, true = confirmed, false = cancelled.
    private val _fingerprintConfirm = MutableStateFlow<Boolean?>(null)
    val fingerprintConfirm: StateFlow<Boolean?> = _fingerprintConfirm.asStateFlow()

    init {
        _pairedDevices.value = store.pairedDevicesSnapshot
    }

    fun pair(host: String, port: Int, payload: QrPayload) {
        _uiState.value = PairUiState.Loading
        viewModelScope.launch {
            _uiState.value = try {
                // Step 1: Connect TLS and observe the server certificate fingerprint.
                val observed = withContext(Dispatchers.IO) {
                    connectAndObserve(host, port)
                }

                // Manual check-code entry is disabled by default (QR only).
                // A payload with empty fingerprintSha256 is a manual check-code
                // entry; reject it unless the build flag enables the legacy path.
                if (payload.fingerprintSha256.isEmpty()) {
                    if (!BuildConfig.MIRRORING_ALLOW_MANUAL_PAIRING) {
                        android.util.Log.w(
                            "MirroringPair",
                            "pair: manual check-code entry disabled (QR only)",
                        )
                        PairUiState.Error(PairErrorKind.InvalidCode)
                    } else {
                        _fingerprintConfirm.value = null
                        _uiState.value = PairUiState.VerifyingFingerprint(observed)
                        val confirmed = _fingerprintConfirm.first { it != null } == true
                        _fingerprintConfirm.value = null
                        if (!confirmed) {
                            android.util.Log.i("MirroringPair", "pair: fingerprint confirmation cancelled")
                            PairUiState.Empty
                        } else {
                            sendPairRequest(host, port, payload, observed)
                        }
                    }
                } else {
                    sendPairRequest(host, port, payload, observed)
                }
            } catch (e: Exception) {
                android.util.Log.e("MirroringPair", "pair: failed (${e.javaClass.simpleName})")
                PairUiState.Error(PairErrorKind.Failed)
            }
        }
    }

    /// Confirms the observed Mac certificate fingerprint during manual entry.
    fun confirmFingerprint() {
        _fingerprintConfirm.value = true
    }

    /// Cancels manual entry fingerprint verification.
    fun cancelFingerprint() {
        _fingerprintConfirm.value = false
    }

    private suspend fun connectAndObserve(host: String, port: Int): String {
        val client = PinnedTlsClient.createWithClientCert(null, CertificateStore.keyManagers())
        return try {
            android.util.Log.i("MirroringPair", "connectAndObserve: connecting to $host:$port")
            client.connect(host, port)
            val observed = client.observedServerFingerprint.orEmpty()
            if (observed.isEmpty()) {
                android.util.Log.e("MirroringPair", "connectAndObserve: missing server fingerprint")
                throw IllegalStateException("missing server fingerprint")
            }
            android.util.Log.i("MirroringPair", "connectAndObserve: TLS connected, observed fingerprint=$observed")
            observed
        } finally {
            client.close()
        }
    }

    private suspend fun sendPairRequest(host: String, port: Int, payload: QrPayload, observedFingerprint: String): PairUiState {
        return withContext(Dispatchers.IO) {
            val client = PinnedTlsClient.createWithClientCert(
                payload.fingerprintSha256.takeIf { it.isNotEmpty() },
                CertificateStore.keyManagers(),
            )
            try {
                android.util.Log.i("MirroringPair", "sendPairRequest: connecting to $host:$port")
                client.connect(host, port)
                val observed = client.observedServerFingerprint.orEmpty()
                val expectedMacId = payload.macDeviceId.ifEmpty { observed.take(32) }
                if (expectedMacId.length != 32 || observed.isEmpty()) {
                    android.util.Log.e("MirroringPair", "sendPairRequest: missing server identity")
                    throw IllegalStateException("missing server identity")
                }
                android.util.Log.i("MirroringPair", "sendPairRequest: TLS connected, sending pair_request")
                val request = JSONObject()
                    .put("type", "pair_request")
                    .put("version", ProtocolParser.VERSION)
                    .put("device_id", CertificateStore.ensureKeyPair(context))
                    .put("device_name", Build.MODEL)
                    .put("platform", "android")
                    .put("token", payload.token)
                    .put("device_cert_fingerprint", CertificateStore.deviceFingerprintHex(context))
                client.sendText(request.toString())
                val result = ProtocolParser.parsePairResult(checkNotNull(client.receiveText()))
                android.util.Log.i("MirroringPair", "sendPairRequest: pair_result received success=${result.success} reason=${result.reason ?: "null"} macName=${result.macName ?: "null"}")
                if (result.deviceId != expectedMacId) {
                    android.util.Log.e("MirroringPair", "sendPairRequest: pair_result device_id does not match expected Mac")
                    throw IllegalStateException("pair_result device_id mismatch")
                }
                if (result.success) {
                    val macName = result.macName ?: "Mac"
                    val manualEntry = payload.fingerprintSha256.isEmpty()
                    val checkCode = if (manualEntry) {
                        CheckCode.format(payload.token)
                    } else {
                        CheckCode.make(payload.token, payload.fingerprintSha256)
                    }
                    store.addPairedDevice(
                        deviceId = expectedMacId,
                        name = macName,
                        platform = "macos",
                        fingerprint = observed,
                        host = host,
                        port = port,
                    )
                    ClipboardSender.setCurrentMac(context, expectedMacId)
                    ClipboardSyncService.ensureRunningIfEnabled(context)
                    _pairedDevices.value = store.pairedDevicesSnapshot
                    PairUiState.Connected(macName, checkCode)
                } else {
                    PairUiState.Error(kindFromReason(result.reason))
                }
            } finally {
                client.close()
            }
        }
    }

    fun macNotFound() {
        _uiState.value = PairUiState.Error(PairErrorKind.Failed)
    }

    fun unpair(deviceId: String) {
        store.removePairedDevice(deviceId)
        _pairedDevices.value = store.pairedDevicesSnapshot
        _uiState.value = PairUiState.Empty
    }

    fun getPairedDevice(deviceId: String): PairedDevice? = store.pairedDevicesSnapshot[deviceId]

    fun getKeyManagers(): Array<javax.net.ssl.KeyManager> = CertificateStore.keyManagers()

    fun getMyDeviceId(): String = CertificateStore.ensureKeyPair(context)

    fun getMyDeviceName(): String = Build.MODEL

    fun done() {
        _uiState.value = PairUiState.Empty
    }

    private fun kindFromReason(reason: String?) = when (reason) {
        "expired_token" -> PairErrorKind.ExpiredCode
        "too_many_attempts" -> PairErrorKind.Locked
        "invalid_token" -> PairErrorKind.InvalidCode
        "identity_changed" -> PairErrorKind.IdentityChanged
        else -> PairErrorKind.Failed
    }

    companion object {
        fun create(context: Context) = PairingViewModel(context.applicationContext)
    }
}
