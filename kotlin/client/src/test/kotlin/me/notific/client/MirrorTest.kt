package me.notific.client

import io.ktor.client.HttpClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.HttpRequestData
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import io.ktor.http.content.TextContent
import io.ktor.http.headersOf
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** Notification mirroring (server/docs/api-espelhamento.md) against a mocked server. */
class MirrorTest {
    private val requests = CopyOnWriteArrayList<HttpRequestData>()

    private fun client(status: HttpStatusCode = HttpStatusCode.OK, body: String): NotificClient {
        val engine = MockEngine { req ->
            requests += req
            respond(body, status, headersOf(HttpHeaders.ContentType, "application/json"))
        }
        return NotificClient(TokenProvider { "nm_ses_test" }, NotificClient.Config(baseUrl = "https://api.test", httpClient = HttpClient(engine)))
    }

    private fun HttpRequestData.json(): JsonObject = Wire.json.parseToJsonElement((body as TextContent).text).jsonObject

    @Test
    fun uploadMatchesTheContract() = runBlocking {
        val c = client(body = """{"accepted":["a"],"duplicates":["b"]}""")
        val item = MirrorItem(
            dedup = "0|com.whatsapp|12|null|10123:5f3a9c",
            packageName = "com.whatsapp",
            appName = "WhatsApp",
            title = "Maria Silva",
            text = "Chego em 10 minutos",
            conversation = "Equipe Loja",
            messages = listOf(MirrorMessage("Maria Silva", "Chego em 10 minutos", "2026-11-27T14:02:11Z")),
            category = "msg",
            postedAt = "2026-11-27T14:02:11Z",
            canReply = true,
            rule = "Equipe da loja",
        )
        val r = c.mirrorNotifications(listOf(item))
        assertEquals(listOf("a"), r.accepted)
        assertEquals(listOf("b"), r.duplicates)
        val req = requests.single()
        assertEquals(HttpMethod.Post, req.method)
        assertEquals("/v0/me/mirror/notifications", req.url.encodedPath)
        val sent = req.json()["items"]!!.jsonArray.single().jsonObject
        assertEquals("com.whatsapp", sent["package"]!!.jsonPrimitive.content)
        assertEquals("WhatsApp", sent["app_name"]!!.jsonPrimitive.content)
        assertEquals("2026-11-27T14:02:11Z", sent["posted_at"]!!.jsonPrimitive.content)
        assertTrue(sent["can_reply"]!!.jsonPrimitive.boolean)
        assertEquals("Equipe da loja", sent["rule"]!!.jsonPrimitive.content)
        val m = sent["messages"]!!.jsonArray.single().jsonObject
        assertEquals("Maria Silva", m["sender"]!!.jsonPrimitive.content)
        assertEquals("2026-11-27T14:02:11Z", m["at"]!!.jsonPrimitive.content)
    }

    @Test
    fun emptyOptionalFieldsAreOmitted() = runBlocking {
        val c = client(body = """{"accepted":[],"duplicates":[]}""")
        c.mirrorNotifications(listOf(MirrorItem(dedup = "k", packageName = "p", postedAt = "2026-11-27T14:02:11Z")))
        val sent = requests.single().json()["items"]!!.jsonArray.single().jsonObject
        assertFalse("title" in sent)
        assertFalse("messages" in sent)
    }

    @Test
    fun batchSizeIsChecked() {
        val c = client(body = "{}")
        val item = MirrorItem(dedup = "k", packageName = "p", postedAt = "2026-11-27T14:02:11Z")
        assertFailsWith<IllegalArgumentException> { runBlocking { c.mirrorNotifications(emptyList()) } }
        assertFailsWith<IllegalArgumentException> { runBlocking { c.mirrorNotifications(List(51) { item }) } }
    }

    @Test
    fun heartbeatMatchesTheContract() = runBlocking {
        val c = client(HttpStatusCode.NoContent, "")
        c.mirrorHeartbeat(MirrorHeartbeat(true, 64, false, 3, true, "1.42.0"))
        val req = requests.single()
        assertEquals("/v0/me/mirror/heartbeat", req.url.encodedPath)
        val b = req.json()
        assertTrue(b["enabled"]!!.jsonPrimitive.boolean)
        assertEquals("64", b["battery"]!!.jsonPrimitive.content)
        assertFalse(b["charging"]!!.jsonPrimitive.boolean)
        assertEquals("3", b["rules_count"]!!.jsonPrimitive.content)
        assertTrue(b["listener_connected"]!!.jsonPrimitive.boolean)
        assertEquals("1.42.0", b["app_version"]!!.jsonPrimitive.content)
    }

    @Test
    fun sourcesAreRead() = runBlocking {
        val c = client(
            body = """{"sources":[{"device_id":"d1","device_name":"Pixel de casa","enabled":true,"last_heartbeat_at":"2026-11-27T14:00:00Z","battery":64,"charging":false,"listener_connected":true,"silent":false}]}""",
        )
        val s = c.mirrorSources().single()
        assertEquals("d1", s.deviceId)
        assertEquals("Pixel de casa", s.deviceName)
        assertEquals(64, s.battery)
        assertFalse(s.silent)
        assertEquals(HttpMethod.Get, requests.single().method)
        assertEquals("mirror:d1", MirrorContract.sourceOf(s.deviceId))
        assertNull(MirrorSource(deviceId = "x").lastHeartbeatAt)
    }

    @Test
    fun phaseOneDotFiveFieldsAndAnswer() = runBlocking {
        val hash = "e".repeat(64)
        val c = client(
            body = """{"accepted":["a"],"duplicates":[],"blocked":[{"dedup":"b","reason":"echo"}],"missing_icons":["$hash"],"paused_rules":[{"rule_id":"r1","rule":"WhatsApp · Carlos","until":"2026-11-27T20:30:00Z"}]}""",
        )
        val item = MirrorItem(
            dedup = "k", packageName = "com.whatsapp", postedAt = "2026-11-27T14:02:11Z",
            ruleId = "r1", sender = "Carlos", icon = hash, target = MirrorTarget("acme", "#financeiro"),
        )
        val r = c.mirrorNotifications(listOf(item))
        assertEquals(MirrorBlocked("b", MirrorContract.Blocked.ECHO), r.blocked.single())
        assertEquals(listOf(hash), r.missingIcons)
        assertEquals("r1", r.pausedRules.single().ruleId)
        assertEquals("2026-11-27T20:30:00Z", r.pausedRules.single().until)
        val sent = requests.single().json()["items"]!!.jsonArray.single().jsonObject
        assertEquals("r1", sent["rule_id"]!!.jsonPrimitive.content)
        assertEquals("Carlos", sent["sender"]!!.jsonPrimitive.content)
        assertEquals(hash, sent["icon"]!!.jsonPrimitive.content)
        val t = sent["target"]!!.jsonObject
        assertEquals("acme", t["workspace"]!!.jsonPrimitive.content)
        assertEquals("#financeiro", t["to"]!!.jsonPrimitive.content)
        // A phase-1 answer still reads.
        val old = Wire.json.decodeFromString(MirrorResult.serializer(), """{"accepted":[],"duplicates":[]}""")
        assertTrue(old.blocked.isEmpty() && old.missingIcons.isEmpty() && old.pausedRules.isEmpty())
    }

    @Test
    fun noTargetIsOmitted() = runBlocking {
        val c = client(body = """{"accepted":[],"duplicates":[]}""")
        c.mirrorNotifications(listOf(MirrorItem(dedup = "k", packageName = "p", postedAt = "2026-11-27T14:02:11Z")))
        val sent = requests.single().json()["items"]!!.jsonArray.single().jsonObject
        assertFalse("target" in sent)
        assertFalse("rule_id" in sent)
        assertTrue(MirrorTarget("acme", "").onlyMe)
    }

    @Test
    fun iconUploadSendsThePng(): Unit = runBlocking {
        val c = client(HttpStatusCode.Created, "")
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47)
        val hash = "a".repeat(64)
        c.uploadMirrorIcon(hash, png)
        val req = requests.single()
        assertEquals(HttpMethod.Put, req.method)
        assertEquals("/v0/me/mirror/icons/$hash", req.url.encodedPath)
        assertEquals("image/png", req.body.contentType.toString())
        assertTrue(png.contentEquals((req.body as OutgoingContent.ByteArrayContent).bytes()))
        assertFailsWith<IllegalArgumentException> { runBlocking { c.uploadMirrorIcon("XYZ", png) } }
    }

    @Test
    fun mutesRoundTrip() = runBlocking {
        val c = client(body = """{"mutes":[{"id":"m1","package":"com.whatsapp","conversation":"Equipe","sender":null,"created_at":"2026-11-27T14:00:00Z"}]}""")
        val m = c.mirrorMutes().single()
        assertEquals("m1", m.id)
        assertEquals("com.whatsapp", m.packageName)
        assertEquals("Equipe", m.conversation)
        assertNull(m.sender)
        assertEquals("/v0/me/mirror/mutes", requests.last().url.encodedPath)
        c.ackMirrorMutes(listOf("m1"))
        assertEquals("/v0/me/mirror/mutes/ack", requests.last().url.encodedPath)
        assertEquals("m1", requests.last().json()["ids"]!!.jsonArray.single().jsonPrimitive.content)
        val before = requests.size
        c.ackMirrorMutes(emptyList())
        assertEquals(before, requests.size)
    }

    @Test
    fun muteIsCreated() = runBlocking {
        val c = client(HttpStatusCode.Created, """{"id":"m9"}""")
        assertEquals("m9", c.createMirrorMute("n1"))
        assertEquals("n1", requests.single().json()["notification_id"]!!.jsonPrimitive.content)
    }

    @Test
    fun workspaceSetting() = runBlocking {
        val c = client(body = """{"inbound":false}""")
        assertFalse(c.workspaceMirror("@acme").inbound)
        assertEquals("/v0/workspaces/acme/mirror", requests.last().url.encodedPath)
        val c2 = client(HttpStatusCode.NoContent, "")
        assertTrue(c2.updateWorkspaceMirror("acme", true).inbound)
        assertEquals(HttpMethod.Put, requests.last().method)
        assertTrue(requests.last().json()["inbound"]!!.jsonPrimitive.boolean)
    }

    @Test
    fun contentMirrorIsRead() {
        val n = Wire.json.decodeFromString(
            Notification.serializer(),
            """{"id":"n1","source":"mirror:d1:com.whatsapp","type":"mirror.notification","content":{"summary":"oi","mirror":{
              "app_name":"WhatsApp","package":"com.whatsapp","icon":"avatars/0123456789abcdef0123456789abcdef.png",
              "device_id":"d1","device_name":"motorola razr 50 ultra","device_kind":"phone","sender":"Carlos","conversation":"",
              "can_reply":true,"rule_id":"r1","rule":"WhatsApp · Carlos","forwarded_by":{"handle":"jimmy","name":"Jimmy"},
              "source_name":"Jimmy","source_icon":"avatars/ffffffffffffffffffffffffffffffff.jpg"}}}""",
        )
        val m = n.mirror!!
        assertTrue(n.isMirror)
        assertEquals("WhatsApp", m.appName)
        assertEquals("com.whatsapp", m.packageName)
        assertEquals("/v0/avatars/0123456789abcdef0123456789abcdef.png", m.iconPath)
        assertEquals("/v0/avatars/ffffffffffffffffffffffffffffffff.jpg", m.sourceIconPath)
        assertEquals("motorola razr 50 ultra", m.deviceName)
        assertNull(m.conversation)
        assertTrue(m.canReply)
        assertTrue(m.forwarded)
        assertEquals("jimmy", m.forwardedBy!!.handle)
        // Round trip through the cache.
        val again = Wire.json.decodeFromString(Notification.serializer(), Wire.json.encodeToString(Notification.serializer(), n))
        assertEquals(m, again.mirror)
    }

    @Test
    fun contentMirrorToleratesAbsenceAndOddValues() {
        val n = Wire.json.decodeFromString(Notification.serializer(), """{"id":"n1","source":"mirror:d1","type":"mirror.notification","content":{"summary":"oi"}}""")
        assertNull(n.mirror)
        assertTrue(n.isMirror)
        val odd = Wire.json.decodeFromString(
            Notification.serializer(),
            """{"id":"n2","content":{"mirror":{"app_name":7,"can_reply":"x","forwarded_by":"no","icon":"../etc/passwd","device_kind":null}}}""",
        )
        val m = odd.mirror!!
        assertEquals("7", m.appName)
        assertFalse(m.canReply)
        assertNull(m.forwardedBy)
        assertNull(m.iconPath)
        assertEquals("phone", m.kind)
        val notMirror = Wire.json.decodeFromString(Notification.serializer(), """{"id":"n3","source":"erp","type":"mirror.like"}""")
        assertFalse(notMirror.isMirror)
    }

    @Test
    fun sourceForms() {
        assertEquals("mirror:d1:com.whatsapp", MirrorContract.sourceOf("d1", "com.whatsapp"))
        assertTrue(MirrorContract.isFromDevice("mirror:d1", "d1"))
        assertTrue(MirrorContract.isFromDevice("mirror:d1:com.whatsapp", "d1"))
        assertFalse(MirrorContract.isFromDevice("mirror:d10:com.whatsapp", "d1"))
        assertFalse(MirrorContract.isFromDevice("mirror:d1", null))
    }

    @Test
    fun normalizationAndFingerprint() {
        assertEquals("chego em 10 minutos", MirrorContract.normalize("  Chego   em 10 minutos!!! "))
        assertEquals("acao coracao", MirrorContract.normalize("Ação & Coração"))
        assertEquals("ok", MirrorContract.normalize("ok 👍"))
        val a = MirrorContract.fingerprint("com.whatsapp", "Equipe", "Maria", "Chego em 10 minutos!")
        val b = MirrorContract.fingerprint("com.whatsapp", "Equipe", "Maria", "chego em 10 MINUTOS")
        val c = MirrorContract.fingerprint("com.whatsapp", "Equipe", "João", "chego em 10 minutos")
        assertEquals(a, b)
        assertTrue(a != c)
        assertEquals(64, a.length)
    }
}
