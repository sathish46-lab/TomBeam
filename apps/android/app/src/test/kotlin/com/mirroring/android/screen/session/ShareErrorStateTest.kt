package com.mirroring.android.screen.session

import java.io.IOException
import javax.net.ssl.SSLHandshakeException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class ShareErrorStateTest {
    private val pin = "49662e11" + "ab".repeat(28)

    @Test
    fun mapsMacConnectionFailedCodes() {
        assertEquals(
            ShareErrorKind.UnpairedDevice,
            ShareErrorClassifier.fromConnectionFailed("unpaired_device"),
        )
        assertEquals(
            ShareErrorKind.ProtocolRejected,
            ShareErrorClassifier.fromConnectionFailed("protocol_error"),
        )
        assertEquals(
            ShareErrorKind.ProtocolRejected,
            ShareErrorClassifier.fromConnectionFailed("negotiation_failed"),
        )
        assertEquals(
            ShareErrorKind.ConnectionFailed,
            ShareErrorClassifier.fromConnectionFailed("timeout"),
        )
        assertEquals(
            ShareErrorKind.ConnectionFailed,
            ShareErrorClassifier.fromConnectionFailed("peer_unreachable"),
        )
    }

    @Test
    fun matchingPinWithTlsHandshakeFailureMeansUnpaired() {
        val kind = ShareErrorClassifier.fromTlsConnectFailure(
            pinnedFingerprintSha256 = pin,
            observedFingerprint = pin.uppercase(),
            error = SSLHandshakeException("client certificate rejected"),
        )
        assertEquals(ShareErrorKind.UnpairedDevice, kind)
    }

    @Test
    fun mismatchedPinOrNonTlsFailureIsConnectionFailed() {
        assertEquals(
            ShareErrorKind.ConnectionFailed,
            ShareErrorClassifier.fromTlsConnectFailure(
                pinnedFingerprintSha256 = pin,
                observedFingerprint = "00" + "ab".repeat(31),
                error = SSLHandshakeException("pin mismatch"),
            ),
        )
        assertEquals(
            ShareErrorKind.ConnectionFailed,
            ShareErrorClassifier.fromTlsConnectFailure(
                pinnedFingerprintSha256 = pin,
                observedFingerprint = pin,
                error = IOException("network unreachable"),
            ),
        )
        assertEquals(
            ShareErrorKind.ConnectionFailed,
            ShareErrorClassifier.fromTlsConnectFailure(
                pinnedFingerprintSha256 = pin,
                observedFingerprint = null,
                error = SSLHandshakeException("no server certificate"),
            ),
        )
    }

    @Test
    fun macClosingSignalingAfterTlsIsProtocolRejected() {
        assertEquals(
            ShareErrorKind.ProtocolRejected,
            ShareErrorClassifier.fromSignalingClosed(),
        )
    }

    @Test
    fun statusStoresAndClearsRejection() {
        ShareSessionStatus.clear()
        assertNull(ShareSessionStatus.error.value)

        ShareSessionStatus.fail(ShareErrorKind.UnpairedDevice, "Mac does not recognise this phone. Pair again.")
        val state = ShareSessionStatus.error.value
        assertEquals(ShareErrorKind.UnpairedDevice, state?.kind)
        assertEquals("Mac does not recognise this phone. Pair again.", state?.detail)

        ShareSessionStatus.clear()
        assertNull(ShareSessionStatus.error.value)
    }
}
