package app.goonj

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.InputFilter
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.net.InetAddress
import kotlin.math.roundToInt

/** One screen: pick the Mac, tap Start. */
class MainActivity : Activity() {
    private companion object {
        const val REQ_PERMISSIONS = 1
        const val REQ_CAPTURE = 2
        const val REQ_BATTERY = 3
        val BG = Color.parseColor("#0E1116")
        val CARD = Color.parseColor("#171B22")
        val CARD_EDGE = Color.parseColor("#242A33")
        val FG = Color.parseColor("#F2F4F7")
        val MUTED = Color.parseColor("#8B95A3")
        val ACCENT = Color.parseColor("#2DD4BF")
        val STOP = Color.parseColor("#F87171")
    }

    private val main = Handler(Looper.getMainLooper())
    private lateinit var finder: MacFinder
    private var found: List<FoundMac> = emptyList()
    private var selected: FoundMac? = null
    private lateinit var macList: LinearLayout
    private lateinit var emptyText: TextView
    private lateinit var statusText: TextView
    private lateinit var startButton: TextView
    private lateinit var batteryLink: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        selected = Prefs.lastMac(this)
        setContentView(buildUi())
        finder = MacFinder(this) { list -> main.post { found = list; renderMacs() } }
    }

    override fun onResume() {
        super.onResume()
        StreamState.listener = { main.post { renderState() } }
        finder.start()
        renderMacs()
        renderState()
    }

    override fun onPause() {
        super.onPause()
        finder.stop()
        StreamState.listener = null
    }

    // ---- Layout ----

    private fun dp(v: Int) = (v * resources.displayMetrics.density).roundToInt()

    private fun rounded(color: Int, radius: Int, edge: Int? = null) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
        if (edge != null) setStroke(dp(2), edge)
    }

    private fun label(text: String, size: Float, color: Int, bold: Boolean = false) = TextView(this).apply {
        this.text = text
        textSize = size
        setTextColor(color)
        if (bold) typeface = Typeface.DEFAULT_BOLD
    }

    private fun buildUi(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(BG)
            setPadding(dp(24), dp(48), dp(24), dp(28))
        }
        root.addView(label("Goonj", 34f, FG, bold = true))
        root.addView(label("Your phone's sound, on your Mac", 15f, MUTED).apply { setPadding(0, dp(4), 0, dp(32)) })
        root.addView(label("YOUR MAC", 12f, MUTED, bold = true).apply { letterSpacing = 0.12f })

        macList = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(12), 0, 0)
        }
        root.addView(macList)

        emptyText = label(
            "Looking for Goonj on your Wi-Fi…\nOpen Goonj on the Mac and keep both on the same network.",
            14f, MUTED
        ).apply { setPadding(0, dp(4), 0, 0) }
        root.addView(emptyText)

        root.addView(label("Type the Mac's address instead", 14f, ACCENT).apply {
            setPadding(0, dp(16), 0, dp(16))
            setOnClickListener { askAddress() }
        })

        batteryLink = label("Sound cuts out with the screen off? Let Goonj run in the background", 14f, ACCENT).apply {
            setPadding(0, 0, 0, dp(8))
            setOnClickListener { openBatterySettings(null) }
        }
        root.addView(batteryLink)

        root.addView(View(this), LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        statusText = label("", 15f, FG).apply {
            gravity = Gravity.CENTER
            setPadding(0, 0, 0, dp(16))
        }
        root.addView(statusText)

        startButton = label("Start", 20f, Color.BLACK, bold = true).apply {
            gravity = Gravity.CENTER
            background = rounded(ACCENT, 32)
            setOnClickListener { onStartStop() }
        }
        root.addView(startButton, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(64)))

        root.addView(label(
            "Lowest delay: Mac on built-in speakers or wired headphones, both devices on the same 5 GHz Wi-Fi.",
            12f, MUTED
        ).apply {
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(14), dp(8), 0)
        })
        return root
    }

    private fun renderMacs() {
        macList.removeAllViews()
        val entries = LinkedHashMap<String, FoundMac>()
        for (m in found) entries[m.name] = m
        val chosen = selected
        if (chosen != null) {
            val live = entries[chosen.name]
            if (live != null && (live.host != chosen.host || live.port != chosen.port)) {
                // The Mac got a new address; follow it.
                selected = live
                Prefs.saveMac(this, live)
            } else if (live == null) {
                entries[chosen.name] = chosen
            }
        }
        if (selected == null && found.size == 1) {
            selected = found[0]
        }
        emptyText.visibility = if (found.isEmpty()) View.VISIBLE else View.GONE

        for (mac in entries.values) {
            val isSelected = selected?.name == mac.name
            val seen = found.any { it.name == mac.name }
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(16), dp(14), dp(16), dp(14))
                background = rounded(CARD, 16, if (isSelected) ACCENT else CARD_EDGE)
                setOnClickListener {
                    selected = mac
                    Prefs.saveMac(this@MainActivity, mac)
                    renderMacs()
                }
            }
            row.addView(label(mac.name, 17f, FG, bold = true))
            row.addView(label(
                if (seen) "${mac.host}:${mac.port}" else "${mac.host}:${mac.port} · not seen on this Wi-Fi right now",
                13f, MUTED
            ))
            macList.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) })
        }
    }

    private fun runsInBackground(): Boolean =
        getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)

    private fun renderState() {
        batteryLink.visibility = if (runsInBackground()) View.GONE else View.VISIBLE
        statusText.text = StreamState.text
        startButton.text = if (StreamState.running) "Stop" else "Start"
        startButton.background = rounded(if (StreamState.running) STOP else ACCENT, 32)
    }

    private fun showStatus(text: String) {
        StreamState.note(text)
        statusText.text = text
    }

    // ---- Start / stop ----

    private fun onStartStop() {
        if (StreamState.running) {
            startService(Intent(this, StreamService::class.java).setAction(StreamService.ACTION_STOP))
            return
        }
        if (selected == null) {
            Toast.makeText(this, "Pick your Mac first.", Toast.LENGTH_SHORT).show()
            return
        }
        val needed = mutableListOf<String>()
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            needed += Manifest.permission.RECORD_AUDIO
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            needed += Manifest.permission.POST_NOTIFICATIONS
        }
        if (needed.isEmpty()) continueStart() else requestPermissions(needed.toTypedArray(), REQ_PERMISSIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_PERMISSIONS) return
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            showStatus("Goonj needs the audio permission to share your phone's sound.")
            return
        }
        continueStart()
    }

    /**
     * The first time, asks to let Goonj run in the background: with the screen off, battery
     * saving can pause the app and cut the sound.
     */
    private fun continueStart() {
        if (!runsInBackground() && !Prefs.askedBattery(this)) {
            Prefs.setAskedBattery(this)
            AlertDialog.Builder(this)
                .setTitle("Keep the sound going")
                .setMessage("To save battery, your phone may pause Goonj while the screen is off, and the sound cuts out. Let Goonj run in the background?")
                .setPositiveButton("Allow") { _, _ -> openBatterySettings(REQ_BATTERY) }
                .setNegativeButton("Not now") { _, _ -> pair(null) }
                .setCancelable(false)
                .show()
            return
        }
        pair(null)
    }

    @SuppressLint("BatteryLife")
    private fun openBatterySettings(requestCode: Int?) {
        val ask = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
        try {
            if (requestCode != null) startActivityForResult(ask, requestCode) else startActivity(ask)
        } catch (e: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            } catch (e2: Exception) {
            }
            if (requestCode != null) pair(null)
        }
    }

    /** Checks the pairing with the Mac (asking for the code if needed) before Android's prompt. */
    private fun pair(code: Int?) {
        val mac = selected ?: return
        showStatus("Contacting ${mac.name}…")
        startButton.isEnabled = false
        val deviceId = Prefs.deviceId(this)
        Thread {
            val result = try {
                Handshake.run(
                    null, InetAddress.getByName(mac.host), mac.port, deviceId,
                    code, true, Prefs.phoneName(), Protocol.SAMPLE_RATE
                )
            } catch (e: Exception) {
                Handshake.Result.NoAnswer
            }
            main.post {
                startButton.isEnabled = true
                when (result) {
                    is Handshake.Result.Welcome -> {
                        if (mac.name == mac.host && result.macName.isNotBlank()) {
                            // Typed by address: now we know the Mac's name.
                            val named = mac.copy(name = result.macName)
                            selected = named
                            Prefs.saveMac(this, named)
                            renderMacs()
                        }
                        askCapture()
                    }
                    Handshake.Result.NeedCode -> askCode(wrong = false)
                    Handshake.Result.WrongCode -> askCode(wrong = true)
                    Handshake.Result.Unsupported -> showStatus("The Mac app doesn't match this version. Update both.")
                    Handshake.Result.NoAnswer -> showStatus("${mac.name} didn't answer. Is Goonj open on the Mac, on the same Wi-Fi?")
                }
            }
        }.start()
    }

    private fun askCode(wrong: Boolean) {
        val mac = selected ?: return
        val input = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_NUMBER
            filters = arrayOf<InputFilter>(InputFilter.LengthFilter(4))
            hint = "0000"
            textSize = 28f
            gravity = Gravity.CENTER
            letterSpacing = 0.3f
        }
        val box = FrameLayout(this).apply {
            setPadding(dp(24), dp(8), dp(24), 0)
            addView(input)
        }
        AlertDialog.Builder(this)
            .setTitle(if (wrong) "That code didn't match" else "Pair with ${mac.name}")
            .setMessage("Type the 4-digit code shown in Goonj on your Mac (click the speaker icon in the menu bar).")
            .setView(box)
            .setPositiveButton("Pair") { _, _ ->
                val code = input.text.toString()
                if (code.length == 4 && code.all { it.isDigit() }) pair(code.toInt())
                else showStatus("The code has 4 digits.")
            }
            .setNegativeButton("Cancel") { _, _ -> showStatus("Pick your Mac, then tap Start.") }
            .show()
        input.requestFocus()
    }

    private fun askCapture() {
        showStatus("Tap “Start now” to share your phone's sound.")
        val manager = getSystemService(MediaProjectionManager::class.java)
        val intent = if (Build.VERSION.SDK_INT >= 34) {
            // The whole phone, not one app: Goonj shares every app's sound.
            manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
        } else {
            manager.createScreenCaptureIntent()
        }
        startActivityForResult(intent, REQ_CAPTURE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_BATTERY) {
            renderState()
            pair(null)
            return
        }
        if (requestCode != REQ_CAPTURE) return
        val mac = selected
        if (resultCode != RESULT_OK || data == null || mac == null) {
            showStatus("Sharing wasn't allowed. Tap Start to try again.")
            return
        }
        val start = Intent(this, StreamService::class.java)
            .setAction(StreamService.ACTION_START)
            .putExtra(StreamService.EXTRA_RESULT_CODE, resultCode)
            .putExtra(StreamService.EXTRA_RESULT_DATA, data)
            .putExtra(StreamService.EXTRA_HOST, mac.host)
            .putExtra(StreamService.EXTRA_PORT, mac.port)
            .putExtra(StreamService.EXTRA_NAME, mac.name)
        startForegroundService(start)
    }

    private fun askAddress() {
        val input = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            hint = "192.168.1.20"
            setSingleLine()
        }
        val box = FrameLayout(this).apply {
            setPadding(dp(24), dp(8), dp(24), 0)
            addView(input)
        }
        AlertDialog.Builder(this)
            .setTitle("Mac's address")
            .setMessage("Goonj on the Mac shows it under the pairing code.")
            .setView(box)
            .setPositiveButton("Use it") { _, _ ->
                val text = input.text.toString().trim()
                val host = text.substringBefore(':')
                val port = text.substringAfter(':', "").toIntOrNull() ?: Protocol.PORT
                if (host.isNotEmpty()) {
                    val mac = FoundMac(host, host, port)
                    selected = mac
                    Prefs.saveMac(this, mac)
                    renderMacs()
                }
            }
            .setNegativeButton("Cancel", null)
            .show()
    }
}
