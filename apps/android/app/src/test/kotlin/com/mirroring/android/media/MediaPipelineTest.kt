package com.mirroring.android.media

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MediaPipelineTest {
    private val keyHex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    private val saltHex = "a1b2c3d4"
    private val ssrc = 0x12345678L

    private fun header(
        type: Int = MediaWire.TYPE_VIDEO,
        flags: Int = 0,
        codec: Int = MediaWire.CODEC_H264,
        sequence: Long = 1,
        timestamp: Long = 90000,
        frameSequence: Long = 1,
        fragmentIndex: Int = 0,
        fragmentCount: Int = 1,
        payloadLength: Int = 0,
    ) = MediaHeader(
        type = type,
        flags = flags,
        codec = codec,
        sequence = sequence,
        timestamp = timestamp,
        ssrc = ssrc,
        frameSequence = frameSequence,
        fragmentIndex = fragmentIndex,
        fragmentCount = fragmentCount,
        payloadLength = payloadLength,
    )

    @Test
    fun headerRoundTripAndRejectsBadVersion() {
        val original = header(flags = MediaWire.FLAG_KEYFRAME or MediaWire.FLAG_END_OF_FRAME, payloadLength = 1156)
        val encoded = original.encode()
        assertEquals(MediaWire.HEADER_SIZE, encoded.size)
        assertEquals(original, MediaHeader.decode(encoded))
        encoded[0] = 2
        assertFailsWith<MediaWireException> { MediaHeader.decode(encoded) }
    }

    @Test
    fun cryptoRoundTripAndTamperDetection() {
        val crypto = MediaCrypto(keyHex, saltHex)
        val payload = ByteArray(321) { (it and 0xFF).toByte() }
        val h = header(payloadLength = payload.size)
        val sealed = crypto.seal(h, payload)
        assertEquals(MediaWire.HEADER_SIZE + payload.size + MediaWire.TAG_SIZE, sealed.size)
        val opened = crypto.open(sealed)
        assertEquals(h, opened.header)
        assertContentEquals(payload, opened.payload)

        val tampered = sealed.copyOf()
        tampered[tampered.size - 1] = (tampered[tampered.size - 1].toInt() xor 1).toByte()
        assertFailsWith<MediaCryptoException> { crypto.open(tampered) }

        val wrongKey = MediaCrypto("ff".repeat(32), saltHex)
        assertFailsWith<MediaCryptoException> { wrongKey.open(sealed) }
    }

    @Test
    fun nonceUsesSequenceAndSsrc() {
        val crypto = MediaCrypto(keyHex, saltHex)
        val payload = byteArrayOf(1, 2, 3)
        val first = crypto.seal(header(sequence = 1, payloadLength = payload.size), payload)
        val second = crypto.seal(header(sequence = 2, payloadLength = payload.size), payload)
        assertFalse(first.contentEquals(second))
        // Reusing the same header/sequence must produce the same ciphertext deterministically.
        val repeat = crypto.seal(header(sequence = 1, payloadLength = payload.size), payload)
        assertTrue(first.contentEquals(repeat))
    }

    @Test
    fun replayWindowRejectsDuplicatesAndOldPackets() {
        val window = ReplayWindow(8)
        assertTrue(window.accept(10))
        assertFalse(window.accept(10))
        assertTrue(window.accept(12))
        assertTrue(window.accept(11)) // out of order but in window
        assertFalse(window.accept(11))
        assertTrue(window.accept(20))
        assertFalse(window.accept(11)) // now too old
        assertTrue(window.accept(19))
    }

    @Test
    fun annexBSplitterHandlesThreeAndFourByteStartCodes() {
        val data = byteArrayOf(
            0, 0, 0, 1, 0x67, 1, 2,
            0, 0, 1, 0x68, 3, 4,
            0, 0, 0, 1, 0x65, 5, 6, 7,
        )
        val nals = H264Nal.splitAnnexB(data)
        assertEquals(3, nals.size)
        assertContentEquals(byteArrayOf(0x67, 1, 2), nals[0])
        assertContentEquals(byteArrayOf(0x68, 3, 4), nals[1])
        assertContentEquals(byteArrayOf(0x65, 5, 6, 7), nals[2])
    }

    private fun depacketize(
        fragments: List<H264Fragment>,
        startSequence: Long,
        frameSequence: Long,
        timestamp: Long = 90000,
    ): Pair<List<DepacketizeResult>, Long> {
        val depacketizer = H264Depacketizer()
        var sequence = startSequence
        val results = ArrayList<DepacketizeResult>()
        for (fragment in fragments) {
            val h = header(
                flags = fragment.flags,
                sequence = sequence,
                timestamp = timestamp,
                frameSequence = frameSequence,
                fragmentIndex = fragment.fragmentIndex,
                fragmentCount = fragment.fragmentCount,
                payloadLength = fragment.payload.size,
            )
            results.add(depacketizer.push(h, fragment.payload))
            sequence++
        }
        return results to sequence
    }

    @Test
    fun singleNalRoundTrip() {
        val nal = byteArrayOf(0x41, 9, 8, 7, 6)
        val fragments = H264Packetizer().packetize(listOf(nal), keyframe = false)
        assertEquals(1, fragments.size)
        assertEquals(MediaWire.FLAG_END_OF_FRAME, fragments[0].flags)
        val (results, _) = depacketize(fragments, 1, 1)
        val frame = results.single().frame
        assertNotNull(frame)
        assertFalse(frame.keyframe)
        assertEquals(1, frame.nals.size)
        assertContentEquals(nal, frame.nals[0])
    }

    @Test
    fun stapAAndFuaRoundTrip() {
        val sps = byteArrayOf(0x67, 0x42, 0xC0.toByte(), 0x1F)
        val pps = byteArrayOf(0x68, 0xCE.toByte(), 0x3C, 0x80.toByte())
        val idr = ByteArray(3000) { i -> if (i == 0) 0x65 else (i and 0xFF).toByte() }
        val packetizer = H264Packetizer()
        val fragments = packetizer.packetize(listOf(sps, pps, idr), keyframe = true)
        assertTrue(fragments.size > 2)
        assertTrue(fragments.all { it.payload.size <= MediaWire.MAX_PAYLOAD_SIZE })
        assertTrue(fragments.all { it.flags and MediaWire.FLAG_KEYFRAME != 0 })
        assertTrue(fragments.last().flags and MediaWire.FLAG_END_OF_FRAME != 0)

        val (results, _) = depacketize(fragments, 1, 1)
        val frame = results.last().frame
        assertNotNull(frame)
        assertTrue(frame.keyframe)
        assertEquals(3, frame.nals.size)
        assertContentEquals(sps, frame.nals[0])
        assertContentEquals(pps, frame.nals[1])
        assertContentEquals(idr, frame.nals[2])
    }

    @Test
    fun missingFragmentOrFrameGapRequiresKeyframe() {
        val sps = byteArrayOf(0x67, 0x42)
        val pps = byteArrayOf(0x68, 0xCE.toByte())
        val idr = ByteArray(300) { i -> if (i == 0) 0x65 else (i and 0xFF).toByte() }
        val fragments = H264Packetizer(80).packetize(listOf(sps, pps, idr), keyframe = true)
        assertTrue(fragments.size >= 4)

        val depacketizer = H264Depacketizer()
        // Push only the first two fragments of frame 1, then start frame 3 (also a gap).
        var seq = 1L
        for (f in fragments.take(2)) {
            val h = header(flags = f.flags, sequence = seq++, frameSequence = 1, fragmentIndex = f.fragmentIndex, fragmentCount = f.fragmentCount, payloadLength = f.payload.size)
            assertNull(depacketizer.push(h, f.payload).frame)
        }
        val next = H264Packetizer().packetize(listOf(byteArrayOf(0x41, 1, 2, 3)), keyframe = false).first()
        val result = depacketizer.push(
            header(flags = next.flags, sequence = seq, frameSequence = 3, fragmentIndex = 0, fragmentCount = 1, payloadLength = next.payload.size),
            next.payload,
        )
        assertTrue(result.needsKeyframe)
    }

    @Test
    fun emptyNalsProduceNoFragments() {
        assertTrue(H264Packetizer().packetize(emptyList(), keyframe = true).isEmpty())
        assertTrue(H264Packetizer().packetize(listOf(ByteArray(0)), keyframe = true).isEmpty())
    }
}
