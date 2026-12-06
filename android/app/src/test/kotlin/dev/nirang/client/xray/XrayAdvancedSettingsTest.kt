package dev.nirang.client.xray

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class XrayAdvancedSettingsTest {
    @Test
    fun `direct DNS uses local transport only for direct domain rules`() {
        val dns = XrayConfigBuilder.buildDnsSettings(
            remoteDns = "https://dns.google/dns-query",
            directDnsEnabled = true,
            directDns = "https://cloudflare-dns.com/dns-query",
            routingMode = "bypassIran",
            customDomains = "",
            fakeDns = false,
            enableIpv6 = true,
        )
        val direct = dns.getJSONArray("servers").getJSONObject(1)
        assertEquals("https+local://cloudflare-dns.com/dns-query", direct.getString("address"))
        assertTrue((0 until direct.getJSONArray("domains").length())
            .map { direct.getJSONArray("domains").getString(it) }.contains("domain:ir"))
        assertTrue(direct.getBoolean("skipFallback"))
        assertEquals("UseIP", dns.getString("queryStrategy"))
    }

    @Test
    fun `disabled optional direct DNS preserves remote and mandatory system local resolver`() {
        val dns = XrayConfigBuilder.buildDnsSettings(
            "1.1.1.1", false, "9.9.9.9", "global", "", false, false,
        )
        assertEquals("localhost", dns.getJSONArray("servers").getJSONObject(0).getString("address"))
        assertEquals("1.1.1.1", dns.getJSONArray("servers").getString(1))
        assertFalse(dns.has("enableParallelQuery"))
        assertFalse(dns.has("serveStale"))
    }

    @Test
    fun `optional DNS settings preserve LAN scope and validate only Iran direct DNS`() {
        fun build(mode: String, fake: Boolean = false) = XrayConfigBuilder.buildDnsSettings(
            "1.1.1.1,9.9.9.9", true, "https://resolver.example/dns-query",
            mode, "domain:example.net", fake, true,
            parallelQuery = true, serveStale = true,
            expectedIranIps = listOf("2.144.0.0/14", "2a01:5ec0::/29"),
        )
        val dns = build("bypassIran")
        assertTrue(dns.getBoolean("enableParallelQuery"))
        assertTrue(dns.getBoolean("serveStale"))
        assertEquals(300, dns.getInt("serveExpiredTTL"))
        val servers = dns.getJSONArray("servers")
        assertTrue(servers.getJSONObject(0).getBoolean("finalQuery"))
        val direct = servers.getJSONObject(1)
        assertEquals("domain:ir", direct.getJSONArray("domains").getString(0))
        assertEquals("2.144.0.0/14", direct.getJSONArray("expectedIPs").getString(0))
        assertEquals("2a01:5ec0::/29", direct.getJSONArray("expectedIPs").getString(1))
        assertTrue(direct.getBoolean("skipFallback"))
        assertEquals("1.1.1.1", servers.getString(2))
        assertFalse(build("custom").getJSONArray("servers").getJSONObject(1).has("expectedIPs"))
        assertFalse(build("bypassIran", fake = true).has("enableParallelQuery"))
    }

    @Test
    fun `observatory uses the supported leastPing and leastLoad schema`() {
        val sections = XrayConfigBuilder.buildObservatorySections("3m", "5m", "HEAD", 2, "30s")
        assertEquals("3m", sections.getJSONObject("observatory").getString("probeInterval"))
        val ping = sections.getJSONObject("burstObservatory").getJSONObject("pingConfig")
        assertEquals("5m", ping.getString("interval"))
        assertEquals("HEAD", ping.getString("httpMethod"))
        assertEquals(2, ping.getInt("sampling"))
        assertEquals("30s", ping.getString("timeout"))
    }
}
