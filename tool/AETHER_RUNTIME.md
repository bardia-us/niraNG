# Aether Android runtime

The Android app uses the official [Aether v2.5.0 release](https://github.com/CluvexStudio/Aether/releases/tag/v2.5.0),
commit `88393a60b4976f334446ce59f125fa7426fa4ec7`. The common HTTPS code in
`aether/src/https.rs` applies the fingerprint before enabling peer verification
and binds the host or IP to the certificate verifier. Keep `--tls-verify` and
the private Android trust bundle. The old 2.4.0 patch and its test report apply
only to that historical source tree.

## Build and provenance

1. Download the three archives specified by `tool/aether-artifacts.lock.json`
   to `build/aether-250`. Keep the existing authenticated bootstrap data.
2. Run `python tool/stage_aether_release.py`. It verifies archive hashes,
   architecture, helper revision and bootstrap hash, stages the executables and
   notices, and regenerates the runtime manifest.
3. Build the APK. Compare the packaged executables against the manifest and
   check the app signature before an in-place update.

Psiphon source is `https://github.com/CluvexStudio/psiphon-tunnel-core` at
`83aa73b9b982e7421e00117f5b0c5aceb5dda452`, which both upstream build scripts and
the official binaries' Go build metadata identify. Aether starts that executable
with `AETHER_PSIPHON_BIN`; adding a Psiphon JSON property is not a native runtime.
Tor and lyrebird modes are not exposed by this integration.

Gradle must preserve `libaether_nira.so` and `libpsiphon_nira.so` through its strip
task (`keepDebugSymbols`) so packaging cannot invalidate their integrity hashes.
The binaries are already release-stripped. Missing/incompatible artifacts or a
missing security manifest cause validation to fail before any registration.

## Session boundary

`AetherSession(context, protectedUpstreamPort=0, socksPort=10819,
psiphonPort=10821, onProgress={})` exposes `validate`, `prepare`, `scan`,
`start(VpnService, config, tunFd)`, `stop`, `isRunning` and `outputSocksPort`.
The service owns TUN and the Xray local-SOCKS adapter. Keep the existing service
PerAppPolicy exclusion of the application's own UID. An optional nonzero direct
SOCKS upstream must support UDP ASSOCIATE and protected network egress.

`prepare(config, upstreamHttpPort)` may run before stopping an existing VPN; its
HTTP proxy override is for secure registration only. Registration is staged in
private no-backup storage; failed/cancelled registration retains old identities.
Valid retained identities skip repeated registration. MASQUE, WG and gool inner
WG have independent files. Runtime native renewal also uses the upstream verifier.

`scan(config)` starts a bounded temporary local proxy, probes real verified HTTPS
traffic, and keeps the proxy until its caller stops it in `finally`. It ignores
the saved endpoint for that run. Normal startup checks SOCKS5 negotiation. Scans and cold probes require
end-to-end HTTPS through the output SOCKS port.
WARP-only paths additionally require `warp=on` in Cloudflare's authenticated trace.
Cold latency checks use the same path verification with the saved endpoint,
then measure HTTPS latency. Their time limit accounts for identity registration
and path setup as well as the latency request.

Progress values are closed app strings: `registering`, `finding_endpoint`, `ready`.
Native output is drained without logging credential/device/endpoint details.
Stop invalidates generation ownership and terminates marked native descendants,
including Psiphon. No shell is used for runtime process arguments.

An omitted `masqueSni` retains the legacy default. An explicit empty field
uses automatic selection. MASQUE accepts a comma-separated list. The regional
preset uses HTTP/3, FI and tgju.org. Direct uses HTTP/2 and grok.com.
The helper is required for regional handshakes even when chaining is off.
Stored endpoints are numeric gateway paths. A successful scan, helper ping or
validated connection check adds a path to the encrypted recent history (128
unique paths). Profile and carrier changes do not clear that history.

Typed keys: mode, psiphon, psiphonMode, psiphonRegion, scan, carrier, ipFamily,
endpoint, keepalive, dns, masqueSni, startupTimeoutSeconds, handshakeVia, opener, nat64, outerEndpoint, innerEndpoint, fingerprint, endpointHistory. Exact values/ranges live in
`AetherOptions.kt`; unknown keys fail. No MTU flag is exposed because the pinned
upstream CLI has no such option. Android 10/API29 is required for this runtime;
the application's minimum SDK can remain unchanged.

## Verification boundaries

Check the Android unit tests, the Flutter Aether UI tests, APK hashes, and a
real-device connection separately. The October 2026 verification report is
specific to the historical patched 2.4.0 binaries.
