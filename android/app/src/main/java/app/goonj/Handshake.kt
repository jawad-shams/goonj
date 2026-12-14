package app.goonj

import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.SocketTimeoutException

/** Sends HELLO and waits for the Mac's answer. Blocking: call it off the main thread. */
object Handshake {
    sealed class Result {
        data class Welcome(val session: Int, val macName: String) : Result()
        object NeedCode : Result()
        object WrongCode : Result()
        object Unsupported : Result()
        object NoAnswer : Result()
    }

    fun run(
        socket: DatagramSocket?, address: InetAddress, port: Int, deviceId: ByteArray,
        code: Int?, probe: Boolean, name: String, sampleRate: Int
    ): Result {
        val own = socket == null
        val s = socket ?: try {
            DatagramSocket()
        } catch (e: IOException) {
            return Result.NoAnswer
        }
        try {
            val hello = Protocol.hello(deviceId, code ?: Protocol.NO_CODE, probe, sampleRate, Protocol.CHANNELS, name)
            val buf = ByteArray(2048)
            s.soTimeout = 250
            for (attempt in 0 until 5) {
                s.send(DatagramPacket(hello, hello.size, address, port))
                val deadline = System.nanoTime() + 600_000_000L
                while (System.nanoTime() < deadline) {
                    val packet = DatagramPacket(buf, buf.size)
                    try {
                        s.receive(packet)
                    } catch (e: SocketTimeoutException) {
                        continue
                    }
                    when (val m = Protocol.parse(buf, packet.length)) {
                        is Protocol.Message.Welcome -> return Result.Welcome(m.session, m.macName)
                        is Protocol.Message.Denied -> return when (m.reason) {
                            Protocol.DENIED_NEED_CODE -> Result.NeedCode
                            Protocol.DENIED_WRONG_CODE -> Result.WrongCode
                            else -> Result.Unsupported
                        }
                        else -> Unit
                    }
                }
            }
            return Result.NoAnswer
        } catch (e: IOException) {
            return Result.NoAnswer
        } finally {
            if (own) s.close()
        }
    }
}
