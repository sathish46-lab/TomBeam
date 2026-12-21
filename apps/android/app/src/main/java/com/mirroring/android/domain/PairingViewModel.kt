package com.mirroring.android.domain

import android.content.Context
import android.os.Build
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.mirroring.android.network.PinnedTlsClient
import com.mirroring.android.network.ProtocolParser
import com.mirroring.android.network.QrPayload
import com.mirroring.android.ui.state.PairErrorKind
import com.mirroring.android.ui.state.PairUiState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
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

    init {
        _pairedDevices.value = store.pairedDevicesSnapshot
    }

    fun pair(host: String, port: Int, payload: QrPayload) {
        _uiState.value = PairUiState.Loading
        viewModelScope.launch {
            _uiState.value = try {
                val result = withContext(Dispatchers.IO) { exchange(host, port, payload) }
                if (result.success) {
                    val macName = result.macName ?: "Mac"
                    store.addPairedDevice(
                        deviceId = payload.macDeviceId,
                        name = macName,
                        platform = "macos",
                        fingerprint = payload.fingerprintSha256,
                    )
                    _pairedDevices.value = store.pairedDevicesSnapshot
                    PairUiState.Connected(macName)
                } else {
                    PairUiState.Error(kindFromReason(result.reason))
                }
            } catch (e: Exception) {
                PairUiState.Error(PairErrorKind.Failed)
            }
        }
    }

    private fun exchange(host: String, port: Int, payload: QrPayload) =
        PinnedTlsClient
            .createWithClientCert(payload.fingerprintSha256, CertificateStore.keyManagers())
            .let { client ->
                try {
                    client.connect(host, port)
                    val request = JSONObject()
                        .put("type", "pair_request")
                        .put("version", ProtocolParser.VERSION)
                        .put("device_id", CertificateStore.ensureKeyPair(context))
                        .put("device_name", Build.MODEL)
                        .put("platform", "android")
                        .put("token", payload.token)
                        .put("device_cert_fingerprint", CertificateStore.deviceFingerprintHex(context))
                    client.sendText(request.toString())
                    ProtocolParser.parsePairResult(checkNotNull(client.receiveText()))
                } finally {
                    client.close()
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
        else -> PairErrorKind.Failed
    }

    companion object {
        fun create(context: Context) = PairingViewModel(context.applicationContext)
    }
}
