package app.goonj

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets

/**
 * The Goonj wire protocol, version 1. See docs/protocol.md; the Mac app follows the same file.
 * Header integers are big-endian; samples are 16-bit little-endian interleaved stereo.
 * Pure Kotlin (no Android classes), so it runs in plain JVM unit tests.
 */
object Protocol {
    const val PORT = 47390
    const val SERVICE_TYPE = "_goonj._udp"
    const val VERSION = 1

    const val HELLO = 1
    const val WELCOME = 2
    const val DENIED = 3
    const val AUDIO = 4
    const val PING = 5
    const val PONG = 6
    const val BYE = 7

    const val NO_CODE = 0xFFFF
    const val DENIED_NEED_CODE = 1
    const val DENIED_WRONG_CODE = 2
    const val DENIED_UNSUPPORTED = 3

    const val SAMPLE_RATE = 48000
    const val CHANNELS = 2
    const val BYTES_PER_FRAME = 4
    /** 2.5 ms at 48 kHz. Two slices (this one and the backup) fit in one Wi-Fi frame. */
    const val SLICE_FRAMES = 120
    const val SLICE_BYTES = SLICE_FRAMES * BYTES_PER_FRAME
    const val AUDIO_HEADER = 24
    const val MAX_PACKET = AUDIO_HEADER + 2 * SLICE_BYTES
    const val MAX_NAME = 64

    sealed class Message {
        data class Welcome(val session: Int, val macName: String) : Message()
        data class Denied(val reason: Int) : Message()
        data class Ping(val session: Int, val time: Long) : Message()
        data class Bye(val session: Int) : Message()
    }

    private fun header(b: ByteBuffer, type: Int) {
        b.put(0x47.toByte())
        b.put(0x4A.toByte())
        b.put(VERSION.toByte())
        b.put(type.toByte())
    }

    /** UTF-8 bytes of [s], cut to [max] bytes without splitting a character. */
    fun utf8Prefix(s: String, max: Int = MAX_NAME): ByteArray {
        val bytes = s.toByteArray(StandardCharsets.UTF_8)
        if (bytes.size <= max) return bytes
        var end = max
        while (end > 0 && (bytes[end].toInt() and 0xC0) == 0x80) end--
        return bytes.copyOf(end)
    }

    fun hello(deviceId: ByteArray, code: Int, probe: Boolean, sampleRate: Int, channels: Int, name: String): ByteArray {
        require(deviceId.size == 16) { "device id must be 16 bytes" }
        val nameBytes = utf8Prefix(name)
        val b = ByteBuffer.allocate(29 + nameBytes.size).order(ByteOrder.BIG_ENDIAN)
        header(b, HELLO)
        b.put((if (probe) 1 else 0).toByte())
        b.put(deviceId)
        b.putShort(code.toShort())
        b.putInt(sampleRate)
        b.put(channels.toByte())
        b.put(nameBytes.size.toByte())
        b.put(nameBytes)
        return b.array()
    }

    /**
     * Writes an AUDIO packet into [out] and returns its length. [cur] holds [frames] frames;
     * [prev] holds the previous slice ([prevFrames] frames), or is null for the first packet.
     */
    fun writeAudio(
        out: ByteArray, session: Int, seq: Int, pos: Long,
        cur: ByteArray, frames: Int, prev: ByteArray?, prevFrames: Int
    ): Int {
        val backupFrames = if (prev == null) 0 else prevFrames
        val b = ByteBuffer.wrap(out).order(ByteOrder.BIG_ENDIAN)
        header(b, AUDIO)
        b.putInt(session)
        b.putInt(seq)
        b.putLong(pos)
        b.putShort(frames.toShort())
        b.putShort(backupFrames.toShort())
        b.put(cur, 0, frames * BYTES_PER_FRAME)
        if (prev != null && backupFrames > 0) b.put(prev, 0, backupFrames * BYTES_PER_FRAME)
        return AUDIO_HEADER + (frames + backupFrames) * BYTES_PER_FRAME
    }

    fun pong(session: Int, time: Long): ByteArray {
        val b = ByteBuffer.allocate(16).order(ByteOrder.BIG_ENDIAN)
        header(b, PONG)
        b.putInt(session)
        b.putLong(time)
        return b.array()
    }

    fun bye(session: Int): ByteArray {
        val b = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN)
        header(b, BYE)
        b.putInt(session)
        return b.array()
    }

    private fun u8(d: ByteArray, i: Int) = d[i].toInt() and 0xFF
    private fun i32(d: ByteArray, i: Int) =
        (u8(d, i) shl 24) or (u8(d, i + 1) shl 16) or (u8(d, i + 2) shl 8) or u8(d, i + 3)
    private fun i64(d: ByteArray, i: Int) =
        (i32(d, i).toLong() shl 32) or (i32(d, i + 4).toLong() and 0xFFFFFFFFL)

    /** Parses what the Mac sends. Returns null for anything else or anything malformed. */
    fun parse(data: ByteArray, length: Int): Message? {
        if (length < 4 || length > data.size) return null
        if (data[0] != 0x47.toByte() || data[1] != 0x4A.toByte() || u8(data, 2) != VERSION) return null
        return when (u8(data, 3)) {
            WELCOME -> {
                if (length < 9) return null
                val n = u8(data, 8)
                if (length < 9 + n) return null
                Message.Welcome(i32(data, 4), String(data, 9, n, StandardCharsets.UTF_8))
            }
            DENIED -> if (length < 5) null else Message.Denied(u8(data, 4))
            PING -> if (length < 16) null else Message.Ping(i32(data, 4), i64(data, 8))
            BYE -> if (length < 8) null else Message.Bye(i32(data, 4))
            else -> null
        }
    }
}
