package app.goonj

import android.content.Context
import android.os.Build
import java.security.SecureRandom

/** A Mac running Goonj, found on the Wi-Fi or typed in by hand. */
data class FoundMac(val name: String, val host: String, val port: Int)

object Prefs {
    private fun prefs(c: Context) = c.getSharedPreferences("goonj", Context.MODE_PRIVATE)

    /** 16 random bytes made once. The Mac remembers this phone by them after pairing. */
    fun deviceId(c: Context): ByteArray {
        val p = prefs(c)
        val saved = p.getString("device_id", null)
        if (saved != null && saved.length == 32) {
            return ByteArray(16) { saved.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        }
        val id = ByteArray(16).also { SecureRandom().nextBytes(it) }
        p.edit().putString("device_id", id.joinToString("") { "%02x".format(it) }).apply()
        return id
    }

    fun lastMac(c: Context): FoundMac? {
        val p = prefs(c)
        val host = p.getString("mac_host", null) ?: return null
        return FoundMac(p.getString("mac_name", host) ?: host, host, p.getInt("mac_port", Protocol.PORT))
    }

    fun saveMac(c: Context, mac: FoundMac) {
        prefs(c).edit()
            .putString("mac_name", mac.name)
            .putString("mac_host", mac.host)
            .putInt("mac_port", mac.port)
            .apply()
    }

    fun askedBattery(c: Context) = prefs(c).getBoolean("asked_battery", false)

    fun setAskedBattery(c: Context) {
        prefs(c).edit().putBoolean("asked_battery", true).apply()
    }

    /** "TECNO KG8" rather than "TECNO TECNO KG8". */
    fun phoneName(): String {
        val maker = Build.MANUFACTURER ?: ""
        val model = Build.MODEL ?: "Android phone"
        return if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model".trim()
    }
}

/** What the streaming service is doing, for the screen to show. */
object StreamState {
    @Volatile var running = false
        private set
    @Volatile var text = "Pick your Mac, then tap Start."
        private set
    @Volatile var listener: (() -> Unit)? = null

    fun update(running: Boolean, text: String) {
        this.running = running
        this.text = text
        listener?.invoke()
    }

    fun note(text: String) {
        this.text = text
        listener?.invoke()
    }
}
