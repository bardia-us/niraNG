package dev.nirang.client.cores.aether

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.telephony.TelephonyManager
import dev.nirang.client.subscription.SecureSubscriptionCache
import org.json.JSONObject
import java.io.File

/** Permission-free network categories, not a claim to identify individual Wi-Fi SSIDs. */
internal data class EndpointNetwork(val bucket: String, val kind: String, val carrier: String, val handle: Long)

internal object AetherEndpointMemory {
    private val lock=Any()
    fun network(context: Context): EndpointNetwork? { return runCatching {
        val cm=context.getSystemService(ConnectivityManager::class.java)
        fun suitable(n: android.net.Network): Boolean = cm.getNetworkCapabilities(n)?.let {
            it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        } == true
        val n=cm.activeNetwork?.takeIf(::suitable) ?: cm.allNetworks.filter(::suitable)
            .sortedByDescending { cm.getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)==true }.firstOrNull() ?: return null
        val caps=cm.getNetworkCapabilities(n) ?: return null
        val kind=when { caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)->"wifi";caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)->"mobile";else->"other" }
        val baseTm=context.getSystemService(TelephonyManager::class.java)
        val tm=runCatching {
            val id=android.telephony.SubscriptionManager.getDefaultDataSubscriptionId()
            if(id>=0) baseTm.createForSubscriptionId(id) else baseTm
        }.getOrDefault(baseTm)
        val code=if(kind=="mobile") runCatching { tm.networkOperator }.getOrDefault("") else ""
        val carrier=if(kind=="mobile") runCatching { tm.networkOperatorName.take(40) }.getOrDefault("") else ""
        EndpointNetwork("$kind:$code",kind,carrier,n.networkHandle)
    }.getOrNull() }

    private fun file(context:Context)=File(context.noBackupFilesDir,"aether-endpoint-history.enc")
    private fun read(context:Context):JSONObject {
        val f=file(context)
        if(!f.exists()) return JSONObject()
        require(f.length() in 1..65536)
        return JSONObject(SecureSubscriptionCache.read(f).text)
    }

    fun record(context:Context,payload:String,path:Map<String,String>,expected:EndpointNetwork?) {
        val nowNetwork=network(context) ?: return
        if(expected==null || nowNetwork.handle!=expected.handle || nowNetwork.bucket!=expected.bucket) return
        val o=AetherOptions.parse(payload)
        if(o.psiphon=="only") return
        val endpoints=JSONObject()
        val outer=path["endpoint"] ?: return
        val nested=o.mode in setOf("wireguard-over-masque","warp-in-warp","masque-in-masque")
        endpoints.put(if(nested) "outerEndpoint" else "endpoint",outer)
        if(nested) path["innerEndpoint"]?.let { endpoints.put("innerEndpoint",it) }
        val validation=JSONObject(payload).apply {
            remove("endpoint");remove("outerEndpoint");remove("innerEndpoint");remove("endpointHistory")
            endpoints.keys().forEach { put(it,endpoints.get(it)) }
        }
        AetherOptions.parse(validation.toString())
        synchronized(lock) {
            val root = read(context)
            AetherHistory.add(root, endpoints, System.currentTimeMillis())
            SecureSubscriptionCache.writeAtomic(file(context),root.toString())
        }
    }

    fun suggestion(context: Context, payload: String): Map<String, Any?> {
        val options = AetherOptions.parse(payload)
        val entries = synchronized(lock) { read(context) }
        val candidates = AetherHistory.choices(entries, options)
        return mapOf("available" to candidates.isNotEmpty(), "candidates" to candidates,
            "endpoints" to candidates.firstOrNull())
    }
}

/** Retain the old encrypted entries too. Their keys were hashes of network and profile.
 * Only literal gateway addresses are offered, never the public exit IP. */
internal object AetherHistory {
    fun add(root: JSONObject, endpoints: JSONObject, at: Long) {
        val outer = endpoints.optString("endpoint").ifEmpty { endpoints.getString("outerEndpoint") }
        val id = "$outer/${endpoints.optString("innerEndpoint")}"
        root.put(id, JSONObject().put("at",at).put("endpoints",endpoints))
        // Bound encrypted file size without expiring entries when offline or changing SIM.
        while (root.length() > 128) {
            root.remove(root.keys().asSequence().minBy { root.optJSONObject(it)?.optLong("at") ?: 0L })
        }
    }

    fun choices(root: JSONObject, options: AetherOptions): List<Map<String,String>> {
        if (options.psiphon == "only") return emptyList()
        val nested = options.mode in setOf("wireguard-over-masque","warp-in-warp","masque-in-masque")
        return root.keys().asSequence().mapNotNull { root.optJSONObject(it) }
            .sortedByDescending { it.optLong("at") }.mapNotNull { entry ->
                val saved = entry.optJSONObject("endpoints") ?: return@mapNotNull null
                val outer = saved.optString("endpoint").ifEmpty { saved.optString("outerEndpoint") }
                val ipv6 = outer.startsWith("[")
                if (if (ipv6) options.ipFamily == "v4" || options.handshakeVia != "off"
                    else options.ipFamily == "v6") return@mapNotNull null
                val candidate = buildMap {
                    put(if (nested) "outerEndpoint" else "endpoint",outer)
                    if (nested && saved.has("innerEndpoint")) put("innerEndpoint", saved.optString("innerEndpoint"))
                }
                runCatching {
                    AetherOptions.parse(JSONObject(candidate).put("mode",options.mode).toString())
                    candidate
                }.getOrNull()
            }.distinct().toList()
    }
}
