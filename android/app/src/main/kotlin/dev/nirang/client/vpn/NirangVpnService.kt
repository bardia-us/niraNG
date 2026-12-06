package dev.nirang.client.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import dev.nirang.client.MainActivity
import dev.nirang.client.R
import dev.nirang.client.bridge.NativeEvents
import dev.nirang.client.logs.SafeLog
import dev.nirang.client.model.ConnectionState
import dev.nirang.client.model.ServerEligibility
import dev.nirang.client.network.ProxyIpChecker
import dev.nirang.client.ping.PingManager
import dev.nirang.client.settings.NativeSettings
import dev.nirang.client.subscription.SubscriptionRepository
import dev.nirang.client.xray.XrayConfigBuilder
import dev.nirang.client.xray.XrayCore
import dev.nirang.client.xray.IranCidrRepository
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicBoolean

class NirangVpnService : VpnService() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = VpnTaskRunner()
    private val startGuard = AtomicBoolean(false)
    private val foregroundActive = AtomicBoolean(false)
    private val operationGate = ConnectionOperationGate()
    private val tunnelLock = Any()
    private var blockingTunnel: ParcelFileDescriptor? = null
    private var blockedRetry: Runnable? = null
    private var blockedRetryCount = 0
    private val checkCoreHealth = object : Runnable {
        override fun run() {
            if (ConnectionStore.state() != ConnectionState.CONNECTED || !killSwitchEnabled()) return
            val operation = operationGate.current()
            val activeCore = connectionCore
            val running = activeCore?.isRunning() ?: XrayCore.isRunning()
            if (!running) {
                submit {
                    if (operationGate.isCurrent(operation) && ConnectionStore.state() == ConnectionState.CONNECTED &&
                        killSwitchEnabled() && !(connectionCore?.isRunning() ?: XrayCore.isRunning())
                    ) failAndStop("Connection core stopped", operation)
                }
            }
            mainHandler.postDelayed(this, CORE_HEALTH_INTERVAL_MS)
        }
    }
    private data class PublicIpRequest(val providerUrl: String, val serverId: String, val operation: Long,
        val network: dev.nirang.client.cores.aether.EndpointNetwork?)
    private val publicIpRefreshGate = PublicIpRefreshGate<PublicIpRequest>(SystemClock::elapsedRealtime)
    private val connectionListener: (ConnectionSnapshot) -> Unit = { snapshot ->
        mainHandler.post {
            val current = ConnectionStore.current()
            if (NotificationControlPolicy.shouldUpdateNotification(
                    foregroundActive.get(), snapshot.state, current.state, current.trafficBlocked,
                )) updateNotification(current)
            if (current.trafficBlocked) {
                scheduleBlockedReconnect(current)
            } else {
                cancelBlockedReconnect()
                if (current.state == ConnectionState.CONNECTED || current.state == ConnectionState.DISCONNECTED) {
                    blockedRetryCount = 0
                }
            }
            updateCoreHealthCheck()
            NirangTileService.requestRefresh(applicationContext)
        }
    }
    private var vpnInterface: ParcelFileDescriptor? = null
    private var currentConfig: String? = null
    @Volatile private var connectionCore: ConnectionCore? = null
    @Volatile private var fallbackCoreOwner: Any? = null
    @Volatile private var currentServerId: String? = null
    private var currentServerName: String? = null
    private var currentMode: String = "vpn"
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var activeNetwork: Network? = null
    @Volatile private var networkWasLost = false
    private val underlyingNetworks = UnderlyingNetworkTracker<Network>()

    override fun onCreate() {
        super.onCreate()
        SafeLog.initialize(this)
        ensureNotificationChannel()
        liveInstance = this
        ConnectionStore.addListener(connectionListener)
        if (
            !XrayCore.isRunning() &&
            ConnectionStore.state() !in setOf(ConnectionState.DISCONNECTED, ConnectionState.RESTARTING, ConnectionState.ERROR)
        ) {
            ConnectionStore.transition(ConnectionState.DISCONNECTED)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        runCatching {
        when (intent?.action) {
            ACTION_STOP -> stopImmediately(false)
            ACTION_STOP_PRESERVING_ERROR -> {
                if (ConnectionStore.state() != ConnectionState.ERROR) return@runCatching
                if (holdTraffic(operationGate.current())) {
                    operationGate.cancel()
                    stopCoreAsync()
                    val snapshot = ConnectionStore.current()
                    ConnectionStore.transition(ConnectionState.ERROR, snapshot.serverId, snapshot.serverName, snapshot.error, trafficBlocked = true)
                } else {
                    stopImmediately(true)
                }
            }
            ACTION_STOP_FOR_RESTART -> {
                val generation = intent.getLongExtra(EXTRA_RESTART_GENERATION, 0L)
                if (!VpnRestartCoordinator.isCurrentGeneration(generation)) return@runCatching
                val operation = operationGate.cancel()
                val serverId = intent.getStringExtra(EXTRA_SERVER_ID)
                val serverName = intent.getStringExtra(EXTRA_SERVER_NAME)
                // Aether can occupy the worker while registering/scanning. Detach
                // now; queuing stop behind it leaves restart uncancellable for minutes.
                stopForRestartInternal(generation, serverId, serverName, operation)
            }
            ACTION_START -> beginConnection(
                intent.getStringExtra(EXTRA_SERVER_ID),
                intent.getBooleanExtra(EXTRA_ALLOW_FALLBACK, true),
            )
            ACTION_SWITCH -> intent.getStringExtra(EXTRA_SERVER_ID)?.let {
                VpnRestartCoordinator.request(applicationContext, it)
            }
        }
        }.onFailure(::handleLifecycleFailure)
        return START_NOT_STICKY
    }

    private fun beginConnection(serverId: String?, allowFallback: Boolean) {
        if (ConnectionStore.state() in setOf(
                ConnectionState.CONNECTED,
                ConnectionState.PREPARING,
                ConnectionState.CONNECTING,
                ConnectionState.SWITCHING,
                ConnectionState.RECONNECTING,
                ConnectionState.STOPPING,
            )
        ) return
        val operation = operationGate.begin()
        val selected = SubscriptionRepository(this).run {
            serverId?.let(::server) ?: selectedServer()
        }
        ConnectionStore.transition(ConnectionState.PREPARING, selected?.id, selected?.name)
        foregroundActive.set(true)
        startForeground(NOTIFICATION_ID, buildNotification(ConnectionStore.current()))
        submit { startInternal(serverId, allowFallback, operation) }
    }

    override fun onRevoke() {
        SafeLog.warning(this, "VPN permission revoked")
        stopImmediately(false)
    }

    override fun onDestroy() {
        if (liveInstance === this) liveInstance = null
        publicIpRefreshGate.invalidate()
        operationGate.cancel()
        foregroundActive.set(false)
        mainHandler.removeCallbacks(checkCoreHealth)
        cancelBlockedReconnect()
        removeForegroundNotification()
        ConnectionStore.removeListener(connectionListener)
        closeTunnelAndCallbacks()
        closeBlockingTunnel()
        stopCoreAsync()
        val snapshot = ConnectionStore.current()
        if (snapshot.trafficBlocked) {
            ConnectionStore.transition(ConnectionState.ERROR, snapshot.serverId, snapshot.serverName, snapshot.error)
        } else if (snapshot.state !in setOf(ConnectionState.DISCONNECTED, ConnectionState.RESTARTING, ConnectionState.ERROR)) {
            ConnectionStore.transition(ConnectionState.DISCONNECTED)
        }
        NirangTileService.requestRefresh(applicationContext)
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun startInternal(requestedServerId: String?, allowFallback: Boolean, operation: Long) {
        if (!startGuard.compareAndSet(false, true)) return
        if (!operationGate.isCurrent(operation)) {
            startGuard.set(false)
            return
        }
        if (ConnectionStore.state() in setOf(ConnectionState.CONNECTING, ConnectionState.CONNECTED, ConnectionState.SWITCHING, ConnectionState.RECONNECTING)) {
            startGuard.set(false)
            return
        }
        val repository = SubscriptionRepository(this)
        val server = if (requestedServerId == null) repository.selectedServer() else repository.server(requestedServerId)
        if (server == null) {
            failAndStop("No server is available")
            return
        }
        ServerEligibility.rejectionReason(server)?.let { reason ->
            failAndStop(reason)
            return
        }
        repository.select(server.id)
        currentServerId = server.id
        currentServerName = server.name
        ConnectionStore.transition(ConnectionState.PREPARING, server.id, server.name)
        SafeLog.info(this, "Server selected")
        val settings = NativeSettings(this)
        currentMode = settings.connectionMode

        try {
            if (currentMode == "vpn" && settings.killSwitch) {
                holdTraffic(operation)
            }
            CoreTeardownFence.shared.awaitPreviousStops { operationGate.isCurrent(operation) }
            val iranCidrs = if(server.customProfile == null || server.customProfile.engine == "aether") routingCidrs(settings) else emptyList()
            if (currentMode == "vpn" && prepare(this) != null) error("VPN permission is not granted")
            val core=ConnectionCore(this,server,settings,iranCidrs) { operationGate.isCurrent(operation) }
            core.validate()
            connectionCore=core
            currentConfig=core.configuration
            core.prepare()
            check(operationGate.isCurrent(operation)) { CANCELLED_OPERATION }
            synchronized(tunnelLock) {
                check(operationGate.isCurrent(operation)) { CANCELLED_OPERATION }
                vpnInterface = if (currentMode == "vpn" && !core.ownsTunnel) {
                    (if(server.customProfile?.engine == "xray") buildCustomVpnInterface(server.name,core.tunMtu(),settings) else buildVpnInterface(server.name,settings))
                        ?: error("Android could not establish the VPN interface")
                } else {
                    null
                }
            }
            check(operationGate.isCurrent(operation)) { CANCELLED_OPERATION }
            ConnectionStore.transition(ConnectionState.CONNECTING, server.id, server.name)
            core.start(vpnInterface?.fd ?: if(core.ownsTunnel) -1 else 0)
            if (!operationGate.isCurrent(operation)) {
                cleanupResources()
                return
            }
            if(!core.ownsTunnel) registerNetworkCallback(operation)
            closeBlockingTunnel(operation)
            ConnectionStore.transition(ConnectionState.CONNECTED, server.id, server.name)
            markLastWorking(server.id)
            SafeLog.info(this, "VPN started")
            SafeLog.info(this, "Connection core started")
            requestPublicIpRefresh(settings.ipCheckUrl, server.id, operation)
            refreshConnectedServerPing(repository, server.id)
        } catch (error: Throwable) {
            if (!operationGate.isCurrent(operation) || error.message == CANCELLED_OPERATION) {
                cleanupResources()
                return
            }
            if (allowFallback && server.customProfile == null && tryStartLastWorkingServer(settings, repository, operation)) return
            failAndStop(if(server.customProfile != null) "Custom connection failed; verify this profile and its core compatibility" else error.message ?: "Connection failed", operation)
            return
        } finally {
            startGuard.set(false)
        }
    }

    private fun tryStartLastWorkingServer(
        settings: NativeSettings,
        repository: SubscriptionRepository,
        operation: Long,
    ): Boolean {
        if (!operationGate.isCurrent(operation)) return false
        val fallbackId = runCatching {
            getSharedPreferences(VPN_STATE_PREFS, MODE_PRIVATE).getString(LAST_WORKING_SERVER_ID, null)
        }.getOrNull() ?: return false
        val fallback = repository.server(fallbackId) ?: return false
        if(fallback.customProfile != null) return false
        val fd = vpnInterface?.fd ?: if (currentMode == "proxy") 0 else return false
        return runCatching {
            connectionCore?.stop() ?: fallbackCoreOwner?.let(XrayCore::stop)
            connectionCore=null
            check(operationGate.isCurrent(operation)) { CANCELLED_OPERATION }
            val fallbackConfig = if (currentMode == "vpn") {
                XrayConfigBuilder.buildSafeFallbackConfig(fallback)
            } else {
                XrayConfigBuilder.buildProxyConfig(fallback, settings, routingCidrs(settings))
            }
            ConnectionStore.transition(ConnectionState.CONNECTING, fallback.id, fallback.name)
            val fallbackOwner = Any()
            fallbackCoreOwner = fallbackOwner
            XrayCore.start(this, fallbackConfig, fd, fallbackOwner) { operationGate.isCurrent(operation) }
            if (!operationGate.isCurrent(operation)) {
                XrayCore.stop(fallbackOwner)
                return@runCatching false
            }
            currentServerId = fallback.id
            currentServerName = fallback.name
            currentConfig = fallbackConfig
            repository.select(fallback.id)
            NativeEvents.emit("servers", repository.safeServers())
            NativeSettings(this).also { safeSettings ->
                safeSettings.resetNetworkToSafeDefaults()
                NativeEvents.emit("settings", safeSettings.toMap())
            }
            registerNetworkCallback(operation)
            closeBlockingTunnel(operation)
            ConnectionStore.transition(
                ConnectionState.CONNECTED,
                fallback.id,
                fallback.name,
                "Selected configuration failed; safe network settings restored",
            )
            SafeLog.warning(this, "Previous working server restored")
            requestPublicIpRefresh(settings.ipCheckUrl, fallback.id, operation)
            refreshConnectedServerPing(repository, fallback.id)
            true
        }.getOrElse { false }
    }

    private fun markLastWorking(serverId: String) {
        getSharedPreferences(VPN_STATE_PREFS, MODE_PRIVATE)
            .edit().putString(LAST_WORKING_SERVER_ID, serverId).apply()
    }

    private fun refreshConnectedServerPing(repository: SubscriptionRepository, serverId: String) {
        lateinit var manager: PingManager
        manager = PingManager(applicationContext, repository)
        manager.testSingle(serverId, awaitReady = true) { manager.close() }
    }

    private fun buildVpnInterface(serverName: String, settings: NativeSettings): ParcelFileDescriptor? {
        val addressParts = settings.vpnInterfaceAddress.split('/', limit = 2)
        val interfaceAddress = addressParts[0]
        val interfacePrefix = addressParts[1].toInt()
        val builder = Builder()
            .setSession("niraNG · $serverName")
            .setMtu(settings.vpnMtu)
            .addAddress(interfaceAddress, interfacePrefix)
            .addRoute("0.0.0.0", 0)
            .setBlocking(true)
        applyPerAppPolicy(builder, settings)
        if (settings.enableIpv6) {
            builder
                .addAddress("fdfe:dcba:9877::1", 126)
                .addRoute("::", 0)
        }
        resolveVpnDns(settings)?.let { builder.addDnsServer(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false)
            if (settings.addHttpProxyToVpn) {
                builder.setHttpProxy(ProxyInfo.buildDirectProxy("127.0.0.1", XrayConfigBuilder.LOCAL_HTTP_PROXY_PORT))
            }
        }
        return builder.establish()
    }

    private fun buildCustomVpnInterface(name:String,mtu:Int,settings:NativeSettings):ParcelFileDescriptor? {
        // Only Android FD plumbing. No global DNS/routing/protocol settings are
        // copied into the full Xray JSON; its original core policies remain intact.
        val builder=Builder().setSession("niraNG · $name").setMtu(mtu)
            .addAddress("172.19.0.1",30).addRoute("0.0.0.0",0)
            .addAddress("fdfe:dcba:9877::1",126).addRoute("::",0)
            .addDnsServer("1.1.1.1").setBlocking(true)
        applyPerAppPolicy(builder,settings)
        if(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        return builder.establish()
    }

    private fun applyPerAppPolicy(builder: Builder, settings: NativeSettings) {
        val installedPackages = settings.perAppPackages.filter { candidate ->
            runCatching {
                packageManager.getApplicationInfo(candidate, 0)
            }.isSuccess
        }.toSet()
        val rules = PerAppPolicy.resolve(
            settings.perAppMode,
            settings.perAppPackages,
            installedPackages,
            packageName,
        )
        rules.allowed.forEach { candidate ->
            runCatching { builder.addAllowedApplication(candidate) }
        }
        rules.disallowed.forEach { candidate ->
            runCatching { builder.addDisallowedApplication(candidate) }
        }
        if (rules.fellBackToAllApps) {
            // Android has no "route no apps" builder mode. Keep the VPN usable
            // if every selected application was uninstalled.
            SafeLog.warning(this, "Per-app selection is empty; using all installed apps")
        }
    }

    private fun resolveVpnDns(settings: NativeSettings): InetAddress? {
        runCatching { return InetAddress.getByName(settings.vpnDns) }
        val manager = getSystemService(ConnectivityManager::class.java)
        val systemDns = manager?.activeNetwork?.let { manager.getLinkProperties(it) }?.dnsServers?.firstOrNull()
        return systemDns ?: runCatching { InetAddress.getByName("1.1.1.1") }.getOrNull()
    }

    private fun registerNetworkCallback(operation: Long) {
        unregisterNetworkCallback()
        val manager = getSystemService(ConnectivityManager::class.java) ?: return
        connectivityManager = manager
        networkCallback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                if (networkCallback !== this || !operationGate.isCurrent(operation)) return
                if (!capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) return
                val selected = underlyingNetworks.update(
                    network,
                    capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
                )
                updateUnderlyingNetwork(selected, operation)
            }

            override fun onLost(network: Network) {
                if (networkCallback !== this || !operationGate.isCurrent(operation)) return
                updateUnderlyingNetwork(underlyingNetworks.remove(network), operation)
            }
        }
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        manager.registerNetworkCallback(request, networkCallback!!)
    }

    private fun updateUnderlyingNetwork(network: Network?, operation: Long) {
        if (!operationGate.isCurrent(operation)) return
        val previous = activeNetwork
        if (previous != network) publicIpRefreshGate.invalidate()
        activeNetwork = network
        runCatching { setUnderlyingNetworks(network?.let { arrayOf(it) } ?: emptyArray()) }
        val state = ConnectionStore.state()
        if (previous != network && (previous != null || state == ConnectionState.RECONNECTING)) {
            networkWasLost = true
            if (state == ConnectionState.CONNECTED) {
                ConnectionStore.transition(ConnectionState.RECONNECTING, currentServerId, currentServerName)
            }
            SafeLog.info(this, "Underlying network changed")
        }
        if (network != null && networkWasLost && ConnectionStore.state() == ConnectionState.RECONNECTING) {
            val candidate = underlyingNetworks.snapshot()
            if (candidate.network != network) return
            networkWasLost = false
            submit { reconnectCore(operation, candidate) }
        } else if (previous == null && network != null && state == ConnectionState.CONNECTED) {
            currentServerId?.let { requestPublicIpRefresh(NativeSettings(this).ipCheckUrl, it, operation) }
        }
    }

    private fun reconnectCore(operation: Long, candidate: UnderlyingNetworkTracker.Snapshot<Network>) {
        if (!operationGate.isCurrent(operation) || !underlyingNetworks.isCurrent(candidate)) return
        val config = currentConfig ?: return
        val fd = vpnInterface?.fd ?: if (currentMode == "proxy") 0 else return
        val delays = longArrayOf(500L, 1_500L, 3_000L)
        for (delay in delays) {
            if (!operationGate.isCurrent(operation) || !underlyingNetworks.isCurrent(candidate)) return
            try {
                connectionCore?.stop() ?: fallbackCoreOwner?.let(XrayCore::stop)
                Thread.sleep(delay)
                if (!operationGate.isCurrent(operation) || !underlyingNetworks.isCurrent(candidate)) return
                connectionCore?.start(fd) ?: fallbackCoreOwner?.let { XrayCore.start(this, config, fd, it) { operationGate.isCurrent(operation) } }
                if (!operationGate.isCurrent(operation) || !underlyingNetworks.isCurrent(candidate)) {
                    connectionCore?.stop() ?: fallbackCoreOwner?.let(XrayCore::stop)
                    return
                }
                val completed = underlyingNetworks.completeReconnect(candidate) {
                    if (operationGate.isCurrent(operation)) {
                        ConnectionStore.transition(ConnectionState.CONNECTED, currentServerId, currentServerName)
                    }
                }
                if (!completed || !operationGate.isCurrent(operation)) {
                    connectionCore?.stop() ?: fallbackCoreOwner?.let(XrayCore::stop)
                    return
                }
                SafeLog.info(this, "VPN reconnected")
                currentServerId?.let { requestPublicIpRefresh(NativeSettings(this).ipCheckUrl, it, operation) }
                return
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return
            } catch (_: Throwable) {
                // Continue with bounded exponential backoff.
            }
        }
        if (!operationGate.isCurrent(operation) || !underlyingNetworks.isCurrent(candidate)) return
        failAndStop("Unable to reconnect after network change", operation)
    }

    private fun requestPublicIpRefresh(
        providerUrl: String,
        expectedServerId: String,
        operation: Long,
        manual: Boolean = false,
    ): Boolean {
        if (!operationGate.isCurrent(operation) || currentServerId != expectedServerId ||
            ConnectionStore.state() != ConnectionState.CONNECTED) return false
        if(connectionCore?.canCheckIp() == false) {
            ConnectionStore.setPublicIp(expectedServerId,null,null,null)
            SafeLog.info(this,"Public IP check unavailable: custom profile has no compatible local HTTP input")
            return false
        }
        val request = publicIpRefreshGate.tryBegin(
            manual,
            PublicIpRequest(providerUrl, expectedServerId, operation,dev.nirang.client.cores.aether.AetherEndpointMemory.network(this)),
        ) ?: return false
        return dispatchPublicIpRefresh(request)
    }

    private fun dispatchPublicIpRefresh(request: PublicIpRefreshGate.Request<PublicIpRequest>): Boolean {
        val parameters = request.payload
        if (!publicIpRefreshGate.commitIfCurrent(request) {
                isPublicIpRequestCurrent(parameters) && ConnectionStore.beginPublicIpRefresh(parameters.serverId)
            }) {
            publicIpRefreshGate.abandon(request)?.let(::dispatchPublicIpRefresh)
            return false
        }
        val accepted = submitDiagnostic {
            try {
                refreshPublicIp(request)
            } finally {
                publicIpRefreshGate.complete(request)?.let(::dispatchPublicIpRefresh)
            }
        }
        if (!accepted) {
            publicIpRefreshGate.commitIfCurrent(request) {
                isPublicIpRequestCurrent(parameters) && ConnectionStore.setPublicIp(parameters.serverId, null, null, null)
            }
            publicIpRefreshGate.invalidate()
            publicIpRefreshGate.abandon(request)
        }
        return accepted
    }

    private fun isPublicIpRequestCurrent(request: PublicIpRequest): Boolean =
        operationGate.isCurrent(request.operation) && currentServerId == request.serverId &&
            ConnectionStore.state() == ConnectionState.CONNECTED && !Thread.currentThread().isInterrupted

    private fun refreshPublicIp(request: PublicIpRefreshGate.Request<PublicIpRequest>) {
        val parameters = request.payload
        repeat(PUBLIC_IP_ATTEMPTS) { attempt ->
            if (!publicIpRefreshGate.commitIfCurrent(request) { isPublicIpRequestCurrent(parameters) }) return
            val result = runCatching { ProxyIpChecker.check(parameters.providerUrl) }.getOrNull()
            if (!publicIpRefreshGate.commitIfCurrent(request) { isPublicIpRequestCurrent(parameters) }) return
            if (result?.ip?.isNotBlank() == true) {
                if (publicIpRefreshGate.commitIfCurrent(request) {
                        isPublicIpRequestCurrent(parameters) &&
                            ConnectionStore.setPublicIp(parameters.serverId, result.ip, result.countryCode, result.city)
                    }) {
                    runCatching {
                        val core=connectionCore
                        if(core?.engine=="aether" && isPublicIpRequestCurrent(parameters)) core.rememberAetherEndpoint(parameters.network)
                    }
                    SafeLog.info(this, "Public IP refreshed")
                }
                return
            }
            if (attempt + 1 < PUBLIC_IP_ATTEMPTS) Thread.sleep(PUBLIC_IP_RETRY_DELAY_MS)
        }
        if (publicIpRefreshGate.commitIfCurrent(request) {
                isPublicIpRequestCurrent(parameters) && ConnectionStore.setPublicIp(parameters.serverId, null, null, null)
            }) SafeLog.warning(this, "Public IP check failed")
    }

    private fun routingCidrs(settings: NativeSettings): List<String> =
        if (settings.routingMode == "bypassIran") IranCidrRepository.load(applicationContext) else emptyList()

    private fun failAndStop(message: String, operation: Long = operationGate.current()) {
        if (!operationGate.isCurrent(operation) || ConnectionStore.state() == ConnectionState.DISCONNECTED) return
        val technicalMessage = message
            .replace(Regex("https?://\\S+", RegexOption.IGNORE_CASE), "endpoint")
            .replace(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F-]{27,}"), "identifier")
            .replace(Regex("(?i)(password|credential|uuid|publicKey|shortId|id)\\s*[:=]\\s*[^,}\\s]+"), "$1=[redacted]")
            .replace(Regex("[A-Za-z0-9_+/-]{48,}={0,2}"), "[redacted value]")
            .take(1_200)
        SafeLog.error(this, "Connection error: $technicalMessage")
        val held = holdTraffic(operation)
        if (!operationGate.isCurrent(operation)) return
        if (held) {
            operationGate.cancel()
            stopCoreAsync()
        }
        ConnectionStore.transition(
            ConnectionState.ERROR,
            currentServerId,
            currentServerName,
            technicalMessage.take(240),
            trafficBlocked = held,
        )
        if (!held) stopInternal(true)
        startGuard.set(false)
    }

    private fun submit(action: () -> Unit): Boolean = worker.submit {
        runCatching(action).onFailure { error ->
            handleUnexpectedWorkerFailure(error)
        }
    }

    private fun submitDiagnostic(action: () -> Unit): Boolean = worker.submitDiagnostic {
        runCatching(action).onFailure { error ->
            if (error is InterruptedException) Thread.currentThread().interrupt()
            else SafeLog.warning(this, "VPN diagnostic failed: ${error.javaClass.simpleName}")
        }
    }

    private fun handleUnexpectedWorkerFailure(error: Throwable) {
        val message = error.message ?: error.javaClass.simpleName
        SafeLog.error(this, "Unhandled VPN worker failure: ${error.javaClass.simpleName}")
        if (ConnectionStore.state() !in setOf(ConnectionState.DISCONNECTED, ConnectionState.ERROR)) {
            failAndStop(message)
        }
    }

    private fun handleLifecycleFailure(error: Throwable) {
        foregroundActive.set(false)
        SafeLog.error(this, "VPN service lifecycle failure: ${error.javaClass.simpleName}")
        ConnectionStore.transition(ConnectionState.ERROR, currentServerId, currentServerName, "VPN service could not start")
        runCatching { cleanupResources() }
        closeBlockingTunnel()
        removeForegroundNotification()
        stopSelf()
    }

    private fun stopInternal(preserveError: Boolean) {
        foregroundActive.set(false)
        operationGate.cancel()
        if (!preserveError) ConnectionStore.transition(ConnectionState.STOPPING, currentServerId, currentServerName)
        cleanupResources()
        closeBlockingTunnel()
        if (!preserveError) ConnectionStore.transition(ConnectionState.DISCONNECTED)
        SafeLog.info(this, "VPN stopped")
        removeForegroundNotification()
        stopSelf()
    }

    private fun stopImmediately(preserveError: Boolean) {
        AetherPreparationCoordinator.shared.cancel(AsyncNativeStop::execute)
        foregroundActive.set(false)
        operationGate.cancel()
        VpnRestartCoordinator.cancel()
        startGuard.set(false)
        if (!preserveError) ConnectionStore.transition(ConnectionState.DISCONNECTED)
        closeTunnelAndCallbacks()
        closeBlockingTunnel()
        currentConfig = null
        currentServerId = null
        currentServerName = null
        currentMode = "vpn"
        stopCoreAsync()
        SafeLog.info(this, "VPN stop requested")
        removeForegroundNotification()
        stopSelf()
    }

    private fun stopForRestartInternal(generation: Long, serverId: String?, serverName: String?, operation: Long) {
        if (!operationGate.isCurrent(operation)) return
        val held = holdTraffic(operation)
        if (!held) foregroundActive.set(false)
        closeTunnelAndCallbacks()
        if (!held) closeBlockingTunnel()
        currentConfig = null
        currentServerId = null
        currentServerName = null
        currentMode = "vpn"
        // Native close remains asynchronous and fenced before any later startup.
        stopCoreAsync()
        if (!operationGate.isCurrent(operation)) return
        ConnectionStore.transition(ConnectionState.RESTARTING, serverId, serverName)
        SafeLog.info(this, "VPN service stopped for restart")
        if (!held) removeForegroundNotification()
        VpnRestartCoordinator.onServiceStopped(generation)
        if (!held) stopSelf()
    }

    private fun killSwitchEnabled(): Boolean = NativeSettings(this).let {
        it.connectionMode == "vpn" && it.killSwitch
    }

    private fun updateCoreHealthCheck() {
        mainHandler.removeCallbacks(checkCoreHealth)
        if (ConnectionStore.state() == ConnectionState.CONNECTED && killSwitchEnabled()) {
            mainHandler.postDelayed(checkCoreHealth, CORE_HEALTH_INTERVAL_MS)
        }
    }

    private fun scheduleBlockedReconnect(snapshot: ConnectionSnapshot) {
        val serverId = snapshot.serverId ?: return
        if (blockedRetry != null || !foregroundActive.get() || !killSwitchEnabled()) return
        val operation = operationGate.current()
        val delay = BLOCKED_RETRY_DELAYS_MS[blockedRetryCount.coerceAtMost(BLOCKED_RETRY_DELAYS_MS.lastIndex)]
        blockedRetryCount = (blockedRetryCount + 1).coerceAtMost(BLOCKED_RETRY_DELAYS_MS.lastIndex)
        blockedRetry = Runnable {
            blockedRetry = null
            if (operationGate.isCurrent(operation) && foregroundActive.get() &&
                ConnectionStore.current().trafficBlocked && killSwitchEnabled()
            ) runCatching { beginConnection(serverId, allowFallback = false) }.onFailure(::handleLifecycleFailure)
        }.also { mainHandler.postDelayed(it, delay) }
    }

    private fun cancelBlockedReconnect() {
        blockedRetry?.let(mainHandler::removeCallbacks)
        blockedRetry = null
    }

    private fun holdTraffic(operation: Long): Boolean = synchronized(tunnelLock) {
        if (!foregroundActive.get() || !operationGate.isCurrent(operation) ||
            currentMode != "vpn" || !killSwitchEnabled()
        ) return@synchronized false
        // Establish the blocking routes before closing the active FD. Android
        // replaces the old VPN routes in the same handoff.
        val replacement = runCatching {
            Builder().setSession(getString(R.string.vpn_traffic_blocked))
                .addAddress("10.111.222.1", 32).addRoute("0.0.0.0", 0)
                .addAddress("fd00:111:222::1", 128).addRoute("::", 0)
                .addDnsServer("10.111.222.2")
                .addDisallowedApplication(packageName)
                .setUnderlyingNetworks(emptyArray())
                .establish()
        }.getOrNull()
        if (replacement == null) {
            SafeLog.warning(this, "Kill switch could not establish its blocking tunnel")
            return@synchronized false
        }
        runCatching { blockingTunnel?.close() }
        blockingTunnel = replacement
        closeTunnelAndCallbacks()
        true
    }

    private fun closeBlockingTunnel(operation: Long? = null) = synchronized(tunnelLock) {
        if (operation != null && !operationGate.isCurrent(operation)) return@synchronized
        runCatching { blockingTunnel?.close() }
        blockingTunnel = null
    }

    private fun cleanupResources() {
        runCatching { connectionCore?.stop() ?: fallbackCoreOwner?.let(XrayCore::stop) }
        connectionCore=null
        fallbackCoreOwner=null
        runCatching { vpnInterface?.close() }
        vpnInterface = null
        currentConfig = null
        currentServerId = null
        currentServerName = null
        currentMode = "vpn"
        unregisterNetworkCallback()
    }

    private fun closeTunnelAndCallbacks() = synchronized(tunnelLock) {
        val tunnel = vpnInterface
        vpnInterface = null
        runCatching { tunnel?.close() }
        unregisterNetworkCallback()
    }

    private fun stopCoreAsync() {
        val core=connectionCore
        connectionCore=null
        val fallbackOwner=fallbackCoreOwner
        fallbackCoreOwner=null
        core?.cancel()
        if(core == null && fallbackOwner == null) return
        runCatching {
            CoreTeardownFence.shared.schedule {
                runCatching { core?.stop() ?: fallbackOwner?.let(XrayCore::stop) }
                    .onFailure { SafeLog.warning(this, "Xray stop did not complete cleanly") }
            }
        }
    }

    private fun unregisterNetworkCallback() {
        publicIpRefreshGate.invalidate()
        networkCallback?.let { callback -> runCatching { connectivityManager?.unregisterNetworkCallback(callback) } }
        networkCallback = null
        connectivityManager = null
        activeNetwork = null
        networkWasLost = false
        underlyingNetworks.clear()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(CHANNEL_ID, getString(R.string.vpn_channel_name), NotificationManager.IMPORTANCE_LOW).apply {
            setShowBadge(true)
        }
        manager.createNotificationChannel(channel)
        if (manager.getNotificationChannel(LEGACY_CHANNEL_ID) != null) {
            manager.deleteNotificationChannel(LEGACY_CHANNEL_ID)
        }
    }

    private fun removeForegroundNotification() {
        val remove = {
            // Serialize removal with listener notifications. A queued worker
            // teardown must not remove a newly started foreground session.
            if (!foregroundActive.get()) {
                runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                runCatching { getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID) }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) remove() else mainHandler.post { remove() }
    }

    private fun updateNotification(snapshot: ConnectionSnapshot) {
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(snapshot))
    }

    private fun buildNotification(snapshot: ConnectionSnapshot): Notification {
        val status = getString(
            when (snapshot.state) {
                ConnectionState.CONNECTED -> R.string.vpn_connected
                ConnectionState.RECONNECTING -> R.string.vpn_reconnecting
                ConnectionState.STOPPING -> R.string.vpn_stopping
                ConnectionState.ERROR -> if (snapshot.trafficBlocked) R.string.vpn_traffic_blocked else R.string.vpn_error
                ConnectionState.DISCONNECTED -> R.string.vpn_disconnected
                else -> R.string.vpn_connecting
            },
        )
        val openIntent = PendingIntent.getActivity(
            this, REQUEST_OPEN_APP, Intent(this, MainActivity::class.java).setAction(ACTION_OPEN_APP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_nirang)
            .setContentTitle("niraNG")
            .setContentText(listOfNotNull(status, snapshot.serverName).joinToString(" · "))
            .setContentIntent(openIntent)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setBadgeIconType(NotificationCompat.BADGE_ICON_SMALL)
            .setNumber(NotificationControlPolicy.badgeCount(snapshot.state))
        if (NotificationControlPolicy.action(snapshot.state, snapshot.trafficBlocked) == NotificationControlAction.DISCONNECT) {
            val disconnectIntent = PendingIntent.getService(
                this,
                REQUEST_DISCONNECT,
                Intent(this, NirangVpnService::class.java).setAction(ACTION_STOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            builder.addAction(0, getString(R.string.vpn_disconnect), disconnectIntent)
        }
        return builder.build()
    }

    companion object {
        const val ACTION_START = "dev.nirang.client.action.START_VPN"
        const val ACTION_STOP = "dev.nirang.client.action.STOP_VPN"
        const val ACTION_STOP_PRESERVING_ERROR = "dev.nirang.client.action.STOP_VPN_PRESERVING_ERROR"
        const val ACTION_STOP_FOR_RESTART = "dev.nirang.client.action.STOP_VPN_FOR_RESTART"
        const val ACTION_SWITCH = "dev.nirang.client.action.SWITCH_VPN"
        private const val ACTION_OPEN_APP = "dev.nirang.client.action.OPEN_APP"
        const val EXTRA_SERVER_ID = "serverId"
        const val EXTRA_SERVER_NAME = "serverName"
        const val EXTRA_RESTART_GENERATION = "restartGeneration"
        const val EXTRA_ALLOW_FALLBACK = "allowFallback"
        // Android notification-channel behavior is immutable after creation. The legacy
        // channel explicitly disabled launcher badges, so a new channel is required.
        private const val CHANNEL_ID = "nirang_vpn_status"
        private const val LEGACY_CHANNEL_ID = "nirang_vpn"
        private const val NOTIFICATION_ID = 4107
        private const val REQUEST_OPEN_APP = 41070
        private const val REQUEST_DISCONNECT = 41072
        private const val VPN_STATE_PREFS = "nirang_vpn_state"
        private const val LAST_WORKING_SERVER_ID = "lastWorkingServerId"
        private const val PUBLIC_IP_ATTEMPTS = 3
        private const val PUBLIC_IP_RETRY_DELAY_MS = 700L
        private const val CANCELLED_OPERATION = "Connection operation was cancelled"
        private const val CORE_HEALTH_INTERVAL_MS = 1_500L
        private val BLOCKED_RETRY_DELAYS_MS = longArrayOf(2_000L, 5_000L, 10_000L, 20_000L, 30_000L)
        @Volatile private var liveInstance: NirangVpnService? = null

        internal fun diagnosticLockdown(): Boolean = android.os.Build.VERSION.SDK_INT>=29 &&
            runCatching { liveInstance?.isLockdownEnabled == true }.getOrDefault(false)

        internal fun diagnosticUnderlyingNetwork(): Network? = liveInstance?.activeNetwork

        internal fun activeServerId(): String? = liveInstance?.currentServerId

        internal fun diagnosticTarget(): Pair<String,ConnectionCore>? {
            val service=liveInstance ?: return null
            val id=service.currentServerId ?: return null
            val core=service.connectionCore ?: return null
            return id to core
        }

        fun refreshPublicIp(context: Context): Boolean {
            val service = liveInstance ?: return false
            val serverId = service.currentServerId ?: return false
            if (ConnectionStore.state() != ConnectionState.CONNECTED) return false
            return service.requestPublicIpRefresh(
                NativeSettings(context.applicationContext).ipCheckUrl,
                serverId,
                service.operationGate.current(),
                manual = true,
            )
        }

        fun start(context: Context, serverId: String, allowFallback: Boolean = true) {
            val intent = Intent(context, NirangVpnService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_SERVER_ID, serverId)
                .putExtra(EXTRA_ALLOW_FALLBACK, allowFallback)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent) else context.startService(intent)
        }

        fun stop(context: Context) {
            AetherPreparationCoordinator.shared.cancel(AsyncNativeStop::execute)
            VpnRestartCoordinator.cancel()
            ConnectionStore.transition(ConnectionState.DISCONNECTED)
            runCatching {
                context.startService(Intent(context, NirangVpnService::class.java).setAction(ACTION_STOP))
            }.onFailure {
                SafeLog.warning(context, "VPN stop command could not be delivered")
            }
        }

        internal fun onKillSwitchSettingsChanged() {
            val service = liveInstance ?: return
            service.mainHandler.post {
                if (liveInstance !== service) return@post
                service.updateCoreHealthCheck()
                if (!service.killSwitchEnabled() && ConnectionStore.current().trafficBlocked) {
                    service.stopImmediately(false)
                }
            }
        }

        internal fun stopPreservingError(context: Context) {
            context.startService(
                Intent(context, NirangVpnService::class.java).setAction(ACTION_STOP_PRESERVING_ERROR),
            )
        }

        internal fun stopForRestart(
            context: Context,
            generation: Long,
            serverId: String,
            serverName: String,
        ) {
            context.startService(
                Intent(context, NirangVpnService::class.java)
                    .setAction(ACTION_STOP_FOR_RESTART)
                    .putExtra(EXTRA_RESTART_GENERATION, generation)
                    .putExtra(EXTRA_SERVER_ID, serverId)
                    .putExtra(EXTRA_SERVER_NAME, serverName),
            )
        }

        fun restart(context: Context, serverId: String): Boolean =
            VpnRestartCoordinator.request(context, serverId)

        fun switchServer(context: Context, serverId: String) {
            restart(context, serverId)
        }
    }
}
