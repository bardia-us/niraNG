package dev.nirang.client.vpn

/** Separates user selection from the asynchronous service/connection state. */
object ServerSelection {
    fun select(
        id: String,
        requiresSwitch: Boolean,
        persist: (String) -> Unit,
        queueSwitch: (String) -> Unit,
        validateCandidate: () -> Unit = {},
    ) {
        // A disconnected tap is a local choice. The service validates the
        // full profile on Connect. Only a live switch risks a working tunnel.
        if (requiresSwitch) validateCandidate()
        // Requested configuration and verified live connection are different
        // states. Publish the choice before the restart queue touches Xray.
        persist(id)
        if (requiresSwitch) queueSwitch(id)
    }
}
