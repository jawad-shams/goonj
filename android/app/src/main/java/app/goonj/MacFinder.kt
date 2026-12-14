package app.goonj

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo

/** Finds Macs running Goonj on the Wi-Fi (Bonjour, `_goonj._udp`). Calls back on any thread. */
class MacFinder(context: Context, private val onChange: (List<FoundMac>) -> Unit) {
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val found = LinkedHashMap<String, FoundMac>()
    private val waiting = ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    private var discovering = false

    private val discovery = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(serviceType: String) {}
        override fun onDiscoveryStopped(serviceType: String) {}
        override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
            synchronized(this@MacFinder) { discovering = false }
        }
        override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        override fun onServiceFound(info: NsdServiceInfo) {
            synchronized(this@MacFinder) {
                waiting.addLast(info)
                resolveNext()
            }
        }
        override fun onServiceLost(info: NsdServiceInfo) {
            synchronized(this@MacFinder) {
                found.remove(info.serviceName)
                publish()
            }
        }
    }

    // Older Android versions resolve one service at a time, so resolve in turn.
    @Suppress("DEPRECATION")
    private fun resolveNext() {
        if (resolving) return
        val info = waiting.removeFirstOrNull() ?: return
        resolving = true
        try {
            nsd.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    synchronized(this@MacFinder) {
                        resolving = false
                        resolveNext()
                    }
                }

                override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                    synchronized(this@MacFinder) {
                        resolving = false
                        val host = serviceInfo.host?.hostAddress
                        if (host != null) {
                            found[serviceInfo.serviceName] = FoundMac(serviceInfo.serviceName, host, serviceInfo.port)
                            publish()
                        }
                        resolveNext()
                    }
                }
            })
        } catch (e: IllegalArgumentException) {
            resolving = false
        }
    }

    private fun publish() {
        onChange(found.values.toList())
    }

    @Synchronized
    fun start() {
        if (discovering) return
        discovering = true
        try {
            nsd.discoverServices(Protocol.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discovery)
        } catch (e: IllegalArgumentException) {
            discovering = false
        }
    }

    @Synchronized
    fun stop() {
        if (!discovering) return
        discovering = false
        try {
            nsd.stopServiceDiscovery(discovery)
        } catch (e: IllegalArgumentException) {
            // Discovery had already stopped.
        }
        waiting.clear()
        resolving = false
    }
}
