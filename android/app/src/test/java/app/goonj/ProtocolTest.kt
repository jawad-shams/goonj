package app.goonj

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The golden bytes come from docs/protocol.md. The Mac tests check the same bytes. */
class ProtocolTest {
    private fun hex(s: String): ByteArray =
        s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    private val helloHex = "474A010101000102030405060708090A0B0C0D0E0F12D50000BB800207537061726B2038"
    private val audioHex = "474A010401020304000000050000000100000002000200010100FFFF000100FFFF7F0080"
    private val pongHex = "474A0106010203040102030405060708"
    private val welcomeHex = "474A0102A1B2C3D4074D6163426F6F6B"
    private val pingHex = "474A0105010203040102030405060708"
    private val deniedHex = "474A010302"
    private val byeHex = "474A010701020304"

    @Test
    fun helloMatchesTheGoldenBytes() {
        val id = ByteArray(16) { it.toByte() }
        assertArrayEquals(hex(helloHex), Protocol.hello(id, 4821, true, 48000, 2, "Spark 8"))
    }

    @Test
    fun audioMatchesTheGoldenBytes() {
        val cur = hex("0100FFFF000100FF")       // (1, -1), (256, -256)
        val prev = hex("FF7F0080")              // (32767, -32768)
        val out = ByteArray(Protocol.MAX_PACKET)
        val n = Protocol.writeAudio(out, 0x01020304, 5, 0x0000000100000002L, cur, 2, prev, 1)
        assertArrayEquals(hex(audioHex), out.copyOf(n))
    }

    @Test
    fun firstAudioPacketHasNoBackup() {
        val out = ByteArray(Protocol.MAX_PACKET)
        val n = Protocol.writeAudio(out, 1, 0, 0, ByteArray(Protocol.SLICE_BYTES), Protocol.SLICE_FRAMES, null, Protocol.SLICE_FRAMES)
        assertEquals(Protocol.AUDIO_HEADER + Protocol.SLICE_BYTES, n)
        assertEquals(0, out[22].toInt())
        assertEquals(0, out[23].toInt())
    }

    @Test
    fun fullAudioPacketStaysUnderOneWifiFrame() {
        assertEquals(984, Protocol.MAX_PACKET)
    }

    @Test
    fun pongMatchesTheGoldenBytes() {
        assertArrayEquals(hex(pongHex), Protocol.pong(0x01020304, 0x0102030405060708L))
    }

    @Test
    fun byeMatchesTheGoldenBytes() {
        assertArrayEquals(hex(byeHex), Protocol.bye(0x01020304))
    }

    @Test
    fun parsesWhatTheMacSends() {
        val w = hex(welcomeHex)
        assertEquals(Protocol.Message.Welcome(0xA1B2C3D4L.toInt(), "MacBook"), Protocol.parse(w, w.size))
        val p = hex(pingHex)
        assertEquals(Protocol.Message.Ping(0x01020304, 0x0102030405060708L), Protocol.parse(p, p.size))
        val d = hex(deniedHex)
        assertEquals(Protocol.Message.Denied(Protocol.DENIED_WRONG_CODE), Protocol.parse(d, d.size))
        val b = hex(byeHex)
        assertEquals(Protocol.Message.Bye(0x01020304), Protocol.parse(b, b.size))
    }

    @Test
    fun parsesFromALargerReceiveBuffer() {
        val buffer = ByteArray(1500)
        val w = hex(welcomeHex)
        w.copyInto(buffer)
        assertEquals(Protocol.Message.Welcome(0xA1B2C3D4L.toInt(), "MacBook"), Protocol.parse(buffer, w.size))
    }

    @Test
    fun rejectsJunk() {
        assertNull(Protocol.parse(ByteArray(0), 0))
        assertNull(Protocol.parse(hex("474A"), 2))
        assertNull(Protocol.parse(hex("474A0207"), 4))
        assertNull(Protocol.parse(hex("00000107"), 4))
        val w = hex(welcomeHex)
        assertNull(Protocol.parse(w, w.size - 1))
    }

    @Test
    fun namesAreCutWithoutSplittingCharacters() {
        val bytes = Protocol.utf8Prefix("é".repeat(40))
        assertEquals(64, bytes.size)
        assertEquals("é".repeat(32), String(bytes, Charsets.UTF_8))
    }
}
