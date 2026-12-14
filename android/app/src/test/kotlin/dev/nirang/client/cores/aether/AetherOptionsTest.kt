package dev.nirang.client.cores.aether

import java.io.File
import org.junit.Assert.*
import org.junit.Test

class AetherOptionsTest {
    @Test fun `MASQUE server name reaches normal and scan launches with TLS verification`() {
        for (rescan in listOf(false, true)) {
            for (carrier in listOf("h2", "h3")) {
                for (value in listOf("", " Alternative.Example. ")) {
                    val args = AetherOptions.parse("""{"carrier":"$carrier","masqueSni":"$value","scan":"turbo"}""")
                        .arguments(File("private"), 10819, 10821, 0, rescan = rescan)
                    assertEquals(if (value.isBlank()) "auto" else "alternative.example", args[args.indexOf("--masque-sni") + 1])
                    assertEquals("turbo", args[args.indexOf("--scan") + 1])
                    assertTrue("--tls-verify" in args)
                }
            }
        }
        assertEquals("chatgpt.com", AetherOptions.parse("{}").masqueSni)
    }

    @Test fun `MASQUE server name accepts domains only and is unused outside MASQUE`() {
        for (value in listOf("https://example.com", "example.com:443", "127.0.0.1", "localhost", "-bad.example", "bad..example")) {
            assertThrows(IllegalArgumentException::class.java) {
                AetherOptions.parse("""{"masqueSni":"$value"}""")
            }
        }
        for (payload in listOf("""{"mode":"wireguard"}""", """{"mode":"warp-in-warp"}""", """{"psiphon":"only"}""")) {
            assertFalse("--masque-sni" in AetherOptions.parse(payload).arguments(File("private"), 10819, 10821, 0))
        }
    }

    @Test fun `cold probe budget includes registration path verification and latency measurement`() {
        assertEquals(75L, AetherOptions.parse("""{"startupTimeoutSeconds":30}""").coldProbeTimeoutSeconds)
        assertEquals(375L, AetherOptions.parse("{}").coldProbeTimeoutSeconds)
        assertEquals(45L, AetherOptions.parse("""{"startupTimeoutSeconds":30,"psiphon":"only"}""").coldProbeTimeoutSeconds)
    }

    @Test fun `official regions beyond the old shortlist are supported`() {
        for(region in listOf("JP","AU","BR","SG","ZA")) {
            val args=AetherOptions.parse("{\"psiphon\":\"chain\",\"psiphonRegion\":\"$region\"}").arguments(File("private"),10819,10821,0)
            assertEquals(region,args[args.indexOf("--psiphon-region")+1])
        }
    }
    @Test fun `Psiphon shape is a typed upstream option`() {
        val args = AetherOptions.parse("{\"psiphon\":\"chain\",\"psiphonMode\":\"cdn\"}")
            .arguments(File("private"), 10819,10821,0)
        assertEquals("cdn", args[args.indexOf("--psiphon-mode") + 1])
        assertThrows(IllegalArgumentException::class.java) { AetherOptions.parse("{\"psiphonMode\":\"arbitrary\"}") }
    }

    @Test fun `Psiphon region is bounded and auto leaves country unset`() {
        val args = AetherOptions.parse("{\"psiphon\":\"chain\",\"psiphonRegion\":\"DE\"}")
            .arguments(File("private"),10819,10821,0)
        assertEquals("DE", args[args.indexOf("--psiphon-region") + 1])
        assertFalse("--psiphon-region" in AetherOptions.parse("{}").arguments(File("private"),10819,10821,0))
        assertThrows(IllegalArgumentException::class.java) { AetherOptions.parse("{\"psiphonRegion\":\"ZZ\"}") }
    }
    @Test fun `unknown or process control fields are rejected`() {
        for (value in listOf("{\"args\":[\"--tls-verify\"]}", "{\"tlsVerify\":false}",
            "{\"apiAddress\":\"evil.invalid\"}", "{\"mode\":\"masque\",\"mtu\":1400}")) {
            assertThrows(IllegalArgumentException::class.java) { AetherOptions.parse(value) }
        }
    }

    @Test fun `strict types ranges and protocol combinations are checked`() {
        for (value in listOf("{\"keepalive\":\"5\"}", "{\"keepalive\":5.5}",
            "{\"startupTimeoutSeconds\":301}", "{\"endpoint\":\"127.0.0.1:443\"}",
            "{\"endpoint\":\"evil.invalid:443\"}",
            "{\"mode\":\"wireguard\",\"psiphon\":\"reverse\"}",
            "{\"mode\":\"wireguard\",\"carrier\":\"h2\"}")) {
            assertThrows(value, IllegalArgumentException::class.java) { AetherOptions.parse(value) }
        }
    }

    @Test fun `real modes build argument arrays with pinned security and local listeners`() {
        for ((mode, flag) in mapOf("masque" to "--masque", "wireguard" to "--wg",
            "wireguard-over-masque" to "--gool")) {
            val options = AetherOptions.parse("{\"mode\":\"$mode\",\"endpoint\":\"162.159.198.3:443\"}")
            val args = options.arguments(File("private"), 10819, 10821, 10823)
            assertTrue(flag in args)
            assertTrue("--tls-verify" in args)
            assertEquals("socks5://127.0.0.1:10823", args[args.indexOf("--upstream") + 1])
            assertEquals("127.0.0.1:10819", args[args.indexOf("--bind") + 1])
            assertFalse(args.any { it.contains(';') || it.contains('\n') })
        }
    }

    @Test fun `provision uses separate native identity files and chain output reaches Psiphon`() {
        assertEquals(listOf("aether-masque.toml"), AetherOptions.parse("{}").identityFiles)
        assertEquals(listOf("aether-wg.toml"), AetherOptions.parse("{\"mode\":\"wireguard\"}").identityFiles)
        assertEquals(listOf("aether-masque.toml", "aether-masque-gool.toml"),
            AetherOptions.parse("{\"mode\":\"wireguard-over-masque\"}").identityFiles)
        assertEquals(emptyList<String>(), AetherOptions.parse("{\"psiphon\":\"only\"}").identityFiles)
        assertEquals(10821, AetherOptions.parse("{\"psiphon\":\"chain\"}").outputPort(10819,10821))
        assertEquals(10819, AetherOptions.parse("{\"psiphon\":\"reverse\"}").outputPort(10819,10821))
    }

    @Test fun regionalAndNestedArguments() {
        val options = AetherOptions.parse("""{"handshakeVia":"FI","masqueSni":"One.example, two.example","opener":"stun"}""")
        assertTrue(options.needsHelper)
        for (rescan in listOf(true,false)) {
            val args = options.arguments(File("private"),10819,10821,0,rescan=rescan)
            assertEquals("FI",args[args.indexOf("--handshake-via")+1])
            assertEquals("one.example,two.example",args[args.indexOf("--masque-sni")+1])
            assertEquals("stun",args[args.indexOf("--opener")+1])
        }
        assertFalse("--handshake-via" in options.arguments(File("private"),10819,10821,0,registerOnly=true))
        val gool = AetherOptions.parse("""{"mode":"wireguard-over-masque","nat64":"GB"}""")
        val args = gool.arguments(File("private"),10819,10821,0)
        assertEquals("GB",args[args.indexOf("--nat64")+1])
        for (bad in listOf("""{"handshakeVia":"FI","carrier":"h2"}""","""{"handshakeVia":"DE","ipFamily":"v6"}""",
            """{"nat64":"GB"}""","""{"masqueSni":"one.example,,two.example"}""")) {
            assertThrows(IllegalArgumentException::class.java) { AetherOptions.parse(bad) }
        }
    }

    @Test fun sharedHistorySurvivesNetworkChangesAndRestarts() {
        val root = org.json.JSONObject()
        fun add(value:String, time:Long) = AetherHistory.add(root, org.json.JSONObject().put("endpoint",value),time)
        add("162.159.199.65:443",1)
        add("162.159.199.66:443",2)
        add("162.159.199.65:443",3)
        add("127.0.0.1:8080",4)
        add("[2606:4700:100::1]:443",5)
        for (payload in listOf("""{"carrier":"h2"}""","""{"handshakeVia":"FI","ipFamily":"both"}""","""{"mode":"wireguard"}""")) {
            val rows = AetherHistory.choices(org.json.JSONObject(root.toString()),AetherOptions.parse(payload))
            assertEquals(listOf("162.159.199.65:443","162.159.199.66:443"),rows.map { it["endpoint"] })
        }
    }
}
