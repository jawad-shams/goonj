package app.goonj

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException

/**
 * Captures what the phone's apps play and sends it to the Mac in 2.5 ms UDP packets.
 *
 * Low delay comes from: no compression, sending each slice the moment it is captured, a Wi-Fi
 * lock that stops power-saving pauses, voice-priority packets (DSCP EF), and an audio-priority
 * thread. Each packet also carries the slice before it, so a single lost packet leaves no gap.
 */
class StreamService : Service() {
    companion object {
        const val ACTION_START = "app.goonj.START"
        const val ACTION_STOP = "app.goonj.STOP"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_RESULT_DATA = "resultData"
        const val EXTRA_HOST = "host"
        const val EXTRA_PORT = "port"
        const val EXTRA_NAME = "name"
        private const val CHANNEL = "streaming"
        private const val NOTIFICATION_ID = 1
    }

    private val main = Handler(Looper.getMainLooper())
    private var projection: MediaProjection? = null
    private var worker: Thread? = null
    private var listenerThread: Thread? = null
    @Volatile private var running = false
    @Volatile private var record: AudioRecord? = null
    @Volatile private var socket: DatagramSocket? = null
    @Volatile private var session = 0
    @Volatile private var lastPingAt = 0L
    @Volatile private var macName = "your Mac"
    /** Where the Mac is listening. Changes if the Mac turns up at a new address. */
    @Volatile private var target: InetSocketAddress? = null
    @Volatile private var finder: MacFinder? = null
    @Volatile private var reconnects = 0
    private val wifiLocks = mutableListOf<WifiManager.WifiLock>()
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> start(intent)
            ACTION_STOP -> stopSelf()
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun start(intent: Intent) {
        if (running) return
        val host = intent.getStringExtra(EXTRA_HOST)
        val port = intent.getIntExtra(EXTRA_PORT, Protocol.PORT)
        macName = intent.getStringExtra(EXTRA_NAME) ?: "your Mac"
        val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
        val data: Intent? = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION") intent.getParcelableExtra(EXTRA_RESULT_DATA)
        }

        // Android needs the foreground service running before it hands out the capture token.
        goForeground("Connecting to $macName…")
        if (host == null || data == null) {
            fail("Something went wrong starting. Try again.")
            return
        }
        val manager = getSystemService(MediaProjectionManager::class.java)
        val proj = try {
            manager.getMediaProjection(resultCode, data)
        } catch (e: Exception) {
            null
        }
        if (proj == null) {
            fail("Android didn't allow sound capture. Tap Start and choose “Start now”.")
            return
        }
        projection = proj
        proj.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                main.post { stopSelf() }
            }
        }, main)

        running = true
        StreamState.update(true, "Connecting to $macName…")
        worker = Thread({ stream(host, port, proj) }, "goonj-stream").also { it.start() }
    }

    private fun goForeground(text: String) {
        val notification = buildNotification(text)
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(
                    NOTIFICATION_ID, notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                )
            } else {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            }
        } catch (e: SecurityException) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        }
    }

    private fun buildNotification(text: String): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Streaming", NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, StreamService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_goonj)
            .setContentTitle("Goonj")
            .setContentText(text)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_stat_goonj), "Stop", stop).build())
            .build()
    }

    private fun showNotification(text: String) {
        if (!running) return
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun fail(message: String) {
        StreamState.update(false, message)
        main.post { stopSelf() }
    }

    // ---- Streaming thread ----

    @SuppressLint("MissingPermission")
    private fun openRecorder(proj: MediaProjection): AudioRecord? {
        val config = AudioPlaybackCaptureConfiguration.Builder(proj)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
            .build()
        for (rate in intArrayOf(48000, 44100)) {
            val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) continue
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(rate)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .build()
            val rec = try {
                AudioRecord.Builder()
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(maxOf(min, Protocol.SLICE_BYTES * 16))
                    .setAudioPlaybackCaptureConfig(config)
                    .build()
            } catch (e: Exception) {
                null
            }
            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) return rec
            rec?.release()
        }
        return null
    }

    private fun stream(host: String, port: Int, proj: MediaProjection) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        var rec: AudioRecord? = null
        var sock: DatagramSocket? = null
        try {
            val address = try {
                InetAddress.getByName(host)
            } catch (e: IOException) {
                fail("Couldn't find $macName at $host.")
                return
            }
            target = InetSocketAddress(address, port)
            val udp = DatagramSocket()
            sock = udp
            socket = udp
            try {
                udp.trafficClass = 0xB8   // DSCP EF: Wi-Fi sends these in its fastest (voice) queue.
            } catch (e: Exception) {
            }

            val recorder = openRecorder(proj)
            if (recorder == null) {
                fail("Couldn't start sound capture on this phone.")
                return
            }
            rec = recorder
            record = recorder
            val rate = recorder.sampleRate

            val answer = Handshake.run(udp, address, port, Prefs.deviceId(this), null, false, Prefs.phoneName(), rate)
            if (answer !is Handshake.Result.Welcome) {
                fail(
                    when (answer) {
                        Handshake.Result.NeedCode, Handshake.Result.WrongCode -> "$macName asks for the pairing code again. Tap Start."
                        Handshake.Result.Unsupported -> "The Mac app doesn't match this version. Update both."
                        else -> "$macName didn't answer. Is Goonj open there, on the same Wi-Fi?"
                    }
                )
                return
            }
            session = answer.session
            if (answer.macName.isNotBlank()) macName = answer.macName
            lastPingAt = SystemClock.elapsedRealtime()
            acquireLocks()
            listenerThread = Thread({ listen(udp, rate) }, "goonj-listen").also { it.start() }

            recorder.startRecording()
            StreamState.update(true, "Streaming to $macName")
            showNotification("Streaming to $macName")
            sendLoop(recorder, udp)
        } catch (e: Exception) {
            if (running) fail("Streaming stopped: ${e.message ?: e.javaClass.simpleName}")
        } finally {
            try {
                val s = session
                val to = target
                if (s != 0 && to != null) sock?.send(DatagramPacket(Protocol.bye(s), 8, to))
            } catch (e: Exception) {
            }
            try { rec?.stop() } catch (e: Exception) {}
            rec?.release()
            record = null
            sock?.close()
        }
    }

    private fun sendLoop(rec: AudioRecord, sock: DatagramSocket) {
        var cur = ByteArray(Protocol.SLICE_BYTES)
        var prev = ByteArray(Protocol.SLICE_BYTES)
        var havePrev = false
        val out = ByteArray(Protocol.MAX_PACKET)
        var sentTo: InetSocketAddress = target ?: return
        val packet = DatagramPacket(out, out.size, sentTo)
        var pos = 0L
        var seq = 0
        while (running) {
            var filled = 0
            while (filled < Protocol.SLICE_BYTES && running) {
                val n = rec.read(cur, filled, Protocol.SLICE_BYTES - filled, AudioRecord.READ_BLOCKING)
                if (n < 0) throw IOException("capture error $n")
                filled += n
            }
            if (!running) break
            val to = target
            if (to != null && to !== sentTo) {
                // The Mac moved (new Wi-Fi address or port): follow it.
                packet.socketAddress = to
                sentTo = to
            }
            val length = Protocol.writeAudio(
                out, session, seq, pos, cur, Protocol.SLICE_FRAMES,
                if (havePrev) prev else null, Protocol.SLICE_FRAMES
            )
            packet.setData(out, 0, length)
            try {
                sock.send(packet)
            } catch (e: IOException) {
                // Wi-Fi blinked. Keep capturing; the Mac fills the gap and catches up.
            }
            val t = prev
            prev = cur
            cur = t
            havePrev = true
            seq++
            pos += Protocol.SLICE_FRAMES
        }
    }

    private fun sendTo(sock: DatagramSocket, bytes: ByteArray) {
        val to = target ?: return
        try {
            sock.send(DatagramPacket(bytes, bytes.size, to))
        } catch (e: IOException) {
        }
    }

    private fun streamingText(): String =
        if (reconnects == 0) "Streaming to $macName"
        else "Streaming to $macName · Wi-Fi dropped $reconnects×, picked up again"

    /**
     * Answers the Mac's pings and keeps the stream alive. If the Mac goes quiet, says hello
     * again every 2 s (the Mac resumes the same stream), and after 8 s looks for the Mac on the
     * Wi-Fi again in case its address changed.
     */
    private fun listen(sock: DatagramSocket, rate: Int) {
        val buf = ByteArray(2048)
        var lastHelloAt = 0L
        var waiting = false
        try {
            sock.soTimeout = 500
        } catch (e: Exception) {
        }
        while (running) {
            try {
                val packet = DatagramPacket(buf, buf.size)
                sock.receive(packet)
                when (val m = Protocol.parse(buf, packet.length)) {
                    is Protocol.Message.Ping -> {
                        if (m.session == session) {
                            lastPingAt = SystemClock.elapsedRealtime()
                            sendTo(sock, Protocol.pong(m.session, m.time))
                        }
                    }
                    is Protocol.Message.Welcome -> {
                        if (m.session != 0) {
                            session = m.session
                            lastPingAt = SystemClock.elapsedRealtime()
                        }
                    }
                    is Protocol.Message.Bye -> {
                        if (m.session == session) {
                            StreamState.update(false, "$macName ended the stream.")
                            session = 0
                            main.post { stopSelf() }
                        }
                    }
                    is Protocol.Message.Denied -> {
                        fail("$macName asks for the pairing code again. Tap Start.")
                    }
                    null -> Unit
                }
            } catch (e: SocketTimeoutException) {
            } catch (e: IOException) {
                if (!running) break
                SystemClock.sleep(200)
            }

            val now = SystemClock.elapsedRealtime()
            val quietFor = now - lastPingAt
            val quiet = quietFor > 4000
            if (quiet && !waiting) {
                waiting = true
                StreamState.note("Waiting for $macName…")
                showNotification("Waiting for $macName…")
            } else if (!quiet && waiting) {
                waiting = false
                reconnects++
                StreamState.note(streamingText())
                showNotification(streamingText())
            }
            if (quiet && now - lastHelloAt > 2000) {
                lastHelloAt = now
                sendTo(sock, Protocol.hello(Prefs.deviceId(this), Protocol.NO_CODE, false, rate, Protocol.CHANNELS, Prefs.phoneName()))
            }
            if (quietFor > 8000) startFinder() else if (!quiet) stopFinder()
        }
        stopFinder()
    }

    /** Looks for the Mac on the Wi-Fi again; if it shows up at a new address, streams there. */
    private fun startFinder() {
        if (finder != null) return
        val f = MacFinder(this) { macs ->
            val ipv4 = macs.filter { !it.host.contains(':') }
            val match = ipv4.firstOrNull { it.name == macName } ?: ipv4.singleOrNull()
            val now = target
            if (match != null && (now == null || now.port != match.port || now.address?.hostAddress != match.host)) {
                try {
                    target = InetSocketAddress(match.host, match.port)
                    Prefs.saveMac(this, match)
                } catch (e: Exception) {
                }
            }
        }
        finder = f
        f.start()
    }

    private fun stopFinder() {
        finder?.stop()
        finder = null
    }

    @Suppress("DEPRECATION")
    private fun acquireLocks() {
        val wifi = applicationContext.getSystemService(WifiManager::class.java)
        try {
            wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "goonj:wifi").apply {
                setReferenceCounted(false)
                acquire()
                wifiLocks += this
            }
            wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "goonj:lowlatency").apply {
                setReferenceCounted(false)
                acquire()
                wifiLocks += this
            }
        } catch (e: Exception) {
        }
        val power = getSystemService(PowerManager::class.java)
        wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "goonj:stream").apply {
            setReferenceCounted(false)
            acquire(6 * 60 * 60 * 1000L)
        }
    }

    private fun releaseLocks() {
        for (lock in wifiLocks) {
            try { if (lock.isHeld) lock.release() } catch (e: Exception) {}
        }
        wifiLocks.clear()
        try { wakeLock?.let { if (it.isHeld) it.release() } } catch (e: Exception) {}
        wakeLock = null
    }

    override fun onDestroy() {
        val wasRunning = running
        running = false
        // stop() wakes the capture thread out of its blocking read.
        try { record?.stop() } catch (e: Exception) {}
        worker?.join(700)
        listenerThread?.join(700)
        socket?.close()
        stopFinder()
        projection?.stop()
        projection = null
        releaseLocks()
        if (wasRunning && StreamState.running) StreamState.update(false, "Stopped.")
        else if (StreamState.running) StreamState.update(false, StreamState.text)
        super.onDestroy()
    }
}
