package me.notific.client

import io.ktor.http.ContentType
import io.ktor.http.HttpMethod
import java.security.MessageDigest
import java.text.Normalizer
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/** One line of a conversation captured with a notification (`messages` of a [MirrorItem]). */
@Serializable
public data class MirrorMessage(
    val sender: String = "",
    val text: String = "",
    /** RFC 3339. */
    val at: String = "",
)

/**
 * Where a capture rule sends what it caught (`target` of a [MirrorItem]):
 * [to] is `@handle` or `#group` of the organization [workspace] (a handle the
 * person is a member of). An empty [to], or no target at all, is "only me"
 * (the personal workspace, every device of the person).
 */
@Serializable
public data class MirrorTarget(
    val workspace: String = "",
    val to: String = "",
) {
    /** Whether this goes only to the person (no organization, nobody else). */
    public val onlyMe: Boolean get() = to.isBlank()
}

/**
 * A notification captured on the phone that mirrors (`POST /v0/me/mirror/notifications`).
 * [dedup] is the phone's own key (the notification key plus a hash of its
 * content); the server drops a repeat of it in the last 7 days.
 */
@Serializable
public data class MirrorItem(
    val dedup: String,
    @SerialName("package") val packageName: String,
    @SerialName("app_name") val appName: String? = null,
    val title: String? = null,
    val text: String? = null,
    val conversation: String? = null,
    val messages: List<MirrorMessage>? = null,
    /** The Android category (`msg`, `call`, `email`, …). */
    val category: String? = null,
    /** RFC 3339. */
    @SerialName("posted_at") val postedAt: String,
    @SerialName("can_reply") val canReply: Boolean? = null,
    /** Name of the capture rule that let it through. */
    val rule: String? = null,
    /** Stable id of that rule on the phone (the server's circuit breaker counts by it), up to 64. */
    @SerialName("rule_id") val ruleId: String? = null,
    /** Who spoke: the person in a group conversation, the contact in a direct one. Up to 200. */
    val sender: String? = null,
    /** SHA-256 (64 lowercase hex) of the app icon's PNG; upload it with [NotificClient.uploadMirrorIcon] when the server lists it in [MirrorResult.missingIcons]. */
    val icon: String? = null,
    /** Where it goes; null (or an empty `to`) = only me. */
    val target: MirrorTarget? = null,
)

/** An item the server refused for good (`blocked` of [MirrorResult]): never send it again. */
@Serializable
public data class MirrorBlocked(
    val dedup: String = "",
    /** One of [MirrorContract.Blocked]. */
    val reason: String = "",
)

/** A rule the server paused (circuit breaker): the phone turns it off and shows why; turning it on again is manual. */
@Serializable
public data class MirrorPausedRule(
    @SerialName("rule_id") val ruleId: String? = null,
    val rule: String? = null,
    /** RFC 3339: when the server stops refusing it. */
    val until: String? = null,
)

/** `POST /v0/me/mirror/notifications`: what was delivered, repeated or refused, and what the server still needs. */
@Serializable
public data class MirrorResult(
    val accepted: List<String> = emptyList(),
    val duplicates: List<String> = emptyList(),
    /** Final refusals (like [duplicates], never retried). */
    val blocked: List<MirrorBlocked> = emptyList(),
    /** Icon hashes the server does not have yet ([NotificClient.uploadMirrorIcon]). */
    @SerialName("missing_icons") val missingIcons: List<String> = emptyList(),
    /** Rules paused by the circuit breaker in this upload. */
    @SerialName("paused_rules") val pausedRules: List<MirrorPausedRule> = emptyList(),
)

/** `POST /v0/me/mirror/heartbeat`: sent every 15 minutes while mirroring is on, and once with [enabled] false when it is turned off. */
@Serializable
public data class MirrorHeartbeat(
    val enabled: Boolean,
    val battery: Int? = null,
    val charging: Boolean? = null,
    @SerialName("rules_count") val rulesCount: Int = 0,
    @SerialName("listener_connected") val listenerConnected: Boolean = false,
    @SerialName("app_version") val appVersion: String? = null,
)

/** A phone that mirrors its notifications (`GET /v0/me/mirror/sources`). */
@Serializable
public data class MirrorSource(
    @SerialName("device_id") val deviceId: String,
    @SerialName("device_name") val deviceName: String = "",
    val enabled: Boolean = false,
    @SerialName("last_heartbeat_at") val lastHeartbeatAt: String? = null,
    val battery: Int? = null,
    val charging: Boolean? = null,
    @SerialName("listener_connected") val listenerConnected: Boolean? = null,
    /** No heartbeat for longer than the server's limit (45 minutes by default). */
    val silent: Boolean = false,
)

/**
 * A "mute this conversation" asked from another device (`GET /v0/me/mirror/mutes`):
 * the phone that mirrors turns it into a block rule at the top and confirms
 * it with [NotificClient.ackMirrorMutes]. [conversation] or [sender] says what to block.
 */
@Serializable
public data class MirrorMute(
    val id: String,
    @SerialName("package") val packageName: String = "",
    val conversation: String? = null,
    val sender: String? = null,
    @SerialName("created_at") val createdAt: String? = null,
)

/** An organization's mirroring setting (`GET/PUT /v0/workspaces/{handle}/mirror`). */
@Serializable
public data class WorkspaceMirror(
    /** Whether it accepts notifications forwarded by its members' phones (default true). */
    val inbound: Boolean = true,
)

/** Who forwarded a mirrored notification to others ([MirrorInfo.forwardedBy]). */
@Serializable
public data class MirrorForwardedBy(
    val handle: String = "",
    val name: String = "",
)

/**
 * What a mirrored notification says about where it came from (`content.mirror`,
 * read with [Notification.mirror]). Every field may be missing (an older
 * server, phase 1): read it as "unknown", never fail.
 */
@Serializable(with = MirrorInfoSerializer::class)
public data class MirrorInfo(
    val appName: String? = null,
    val packageName: String? = null,
    /** Key of the app icon (`avatars/<hex>.png`); a path for [NotificClient.urlOf] with [iconPath]. */
    val icon: String? = null,
    val deviceId: String? = null,
    val deviceName: String? = null,
    /** `phone` (default), `watch` or `tablet`. */
    val deviceKind: String? = null,
    val sender: String? = null,
    val conversation: String? = null,
    val canReply: Boolean = false,
    val ruleId: String? = null,
    val rule: String? = null,
    /** Who forwarded it to others; null = the person's own mirror ("only me"). */
    val forwardedBy: MirrorForwardedBy? = null,
    /** The app ("only me") or who forwarded it. */
    val sourceName: String? = null,
    /** The app icon ("only me") or the photo of who forwarded it, as a key like [icon]. */
    val sourceIcon: String? = null,
) {
    /** Forwarded by someone (to me as a member of an organization), not my own mirror. */
    val forwarded: Boolean get() = forwardedBy != null

    /** The kind of the source device, `phone` when unknown. */
    val kind: String get() = deviceKind?.takeIf { it.isNotBlank() } ?: "phone"

    /** [icon] as an API path (`/v0/avatars/…`), or null when it is not a valid key. */
    val iconPath: String? get() = MirrorContract.avatarPath(icon)

    /** [sourceIcon] as an API path, or null. */
    val sourceIconPath: String? get() = MirrorContract.avatarPath(sourceIcon)
}

/** Reads `content.mirror` field by field, so a missing or odd value never breaks the notification. */
internal object MirrorInfoSerializer : KSerializer<MirrorInfo> {
    override val descriptor: SerialDescriptor = JsonElement.serializer().descriptor

    override fun deserialize(decoder: Decoder): MirrorInfo {
        val o = ((decoder as? JsonDecoder)?.decodeJsonElement() ?: return MirrorInfo()) as? JsonObject ?: return MirrorInfo()
        fun s(k: String) = (o[k] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull?.takeIf { it.isNotBlank() }
        val by = (o["forwarded_by"] as? JsonObject)?.let { f ->
            MirrorForwardedBy(
                handle = (f["handle"] as? JsonPrimitive)?.contentOrNull.orEmpty(),
                name = (f["name"] as? JsonPrimitive)?.contentOrNull.orEmpty(),
            )
        }
        return MirrorInfo(
            appName = s("app_name"),
            packageName = s("package"),
            icon = s("icon"),
            deviceId = s("device_id"),
            deviceName = s("device_name"),
            deviceKind = s("device_kind"),
            sender = s("sender"),
            conversation = s("conversation"),
            canReply = (o["can_reply"] as? JsonPrimitive)?.booleanOrNull ?: false,
            ruleId = s("rule_id"),
            rule = s("rule"),
            forwardedBy = by,
            sourceName = s("source_name"),
            sourceIcon = s("source_icon"),
        )
    }

    override fun serialize(encoder: Encoder, value: MirrorInfo) {
        val o = buildJsonObject {
            fun p(k: String, v: String?) {
                if (v != null) put(k, v)
            }
            p("app_name", value.appName)
            p("package", value.packageName)
            p("icon", value.icon)
            p("device_id", value.deviceId)
            p("device_name", value.deviceName)
            p("device_kind", value.deviceKind)
            p("sender", value.sender)
            p("conversation", value.conversation)
            put("can_reply", value.canReply)
            p("rule_id", value.ruleId)
            p("rule", value.rule)
            value.forwardedBy?.let { f -> put("forwarded_by", buildJsonObject { put("handle", f.handle); put("name", f.name) }) }
            p("source_name", value.sourceName)
            p("source_icon", value.sourceIcon)
        }
        (encoder as? JsonEncoder)?.encodeJsonElement(o) ?: encoder.encodeString(o.toString())
    }
}

/** `content.mirror` of a mirrored notification; null for anything else (or from a phase-1 server). */
public val Notification.mirror: MirrorInfo? get() = content?.mirror

/** Whether [this] is a mirrored notification (type `mirror.…` or a `content.mirror`). */
public val Notification.isMirror: Boolean
    get() = content?.mirror != null || (type.startsWith(MirrorContract.TYPE_PREFIX) && source.startsWith(MirrorContract.SOURCE_PREFIX))

@Serializable
internal data class MirrorBatch(val items: List<MirrorItem>)

@Serializable
internal data class MirrorSources(val sources: List<MirrorSource> = emptyList())

@Serializable
internal data class MirrorMutes(val mutes: List<MirrorMute> = emptyList())

@Serializable
internal data class MirrorMuteCreated(val id: String = "")

/** Constants and pure rules of the mirroring contract (server/docs/api-espelhamento.md). */
public object MirrorContract {
    /** The prefix of `Notification.source` for what a phone mirrored: `mirror:<device_id>[:<package>]`. */
    public const val SOURCE_PREFIX: String = "mirror:"

    /** The prefix of the `type` of mirroring notifications (`mirror.notification`, `mirror.call`, `mirror.silent`, `mirror.paused`). */
    public const val TYPE_PREFIX: String = "mirror."

    /** Most items per upload. */
    public const val MAX_BATCH: Int = 50

    /** Longest side of an uploaded icon, and its largest size. */
    public const val ICON_MAX_SIDE: Int = 256
    public const val ICON_MAX_BYTES: Int = 64 * 1024

    /** How long the phone remembers a content fingerprint and drops the same message ([fingerprint]). */
    public const val REPEAT_WINDOW_MS: Long = 10 * 60_000L

    /** `blocked[].reason` values. */
    public object Blocked {
        public const val OWN_APP: String = "own_app"
        public const val ECHO: String = "echo"
        public const val REPEAT: String = "repeat"
        public const val PAUSED: String = "paused"
        public const val TARGET_INVALID: String = "target_invalid"
        public const val TARGET_DISABLED: String = "target_disabled"
        public const val QUOTA: String = "quota"
    }

    /** The phase-1 `source` of the notifications mirrored by the device [deviceId] (`mirror:<device_id>`). */
    public fun sourceOf(deviceId: String): String = SOURCE_PREFIX + deviceId

    /** The phase-1.5 `source`: `mirror:<device_id>:<package>` (one stack per app and device). */
    public fun sourceOf(deviceId: String, packageName: String): String = "$SOURCE_PREFIX$deviceId:$packageName"

    /** Whether [source] is what the device [deviceId] mirrored, in either form. */
    public fun isFromDevice(source: String, deviceId: String?): Boolean {
        if (deviceId.isNullOrBlank()) return false
        val mine = sourceOf(deviceId)
        return source == mine || source.startsWith("$mine:")
    }

    /**
     * The text as the loop locks compare it: lowercase, without accents, only
     * letters and digits, runs of anything else as one space, trimmed.
     */
    public fun normalize(text: String): String {
        val plain = Normalizer.normalize(text, Normalizer.Form.NFD)
        val out = StringBuilder(plain.length)
        var space = false
        var i = 0
        while (i < plain.length) {
            val cp = plain.codePointAt(i)
            i += Character.charCount(cp)
            if (Character.getType(cp) == Character.NON_SPACING_MARK.toInt()) continue
            if (Character.isLetterOrDigit(cp)) {
                if (space && out.isNotEmpty()) out.append(' ')
                space = false
                out.appendCodePoint(Character.toLowerCase(cp))
            } else {
                space = true
            }
        }
        return out.toString()
    }

    /**
     * The content fingerprint of a message: hex SHA-256 of
     * `package \n conversation \n sender \n normalize(text)` (empty for what is missing).
     * The same message within [REPEAT_WINDOW_MS] is not sent again.
     */
    public fun fingerprint(packageName: String, conversation: String?, sender: String?, text: String?): String {
        val s = listOf(packageName, conversation?.trim().orEmpty(), sender?.trim().orEmpty(), normalize(text.orEmpty())).joinToString("\n")
        return MessageDigest.getInstance("SHA-256").digest(s.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    private val AVATAR_KEY = Regex("^avatars/[0-9a-f]{32}\\.(png|jpg|webp)$")
    private val SHA256 = Regex("^[0-9a-f]{64}$")

    /** `avatars/<hex>.png` as the API path `/v0/avatars/<hex>.png`; a path given already passes; anything else is null. */
    public fun avatarPath(key: String?): String? {
        val k = key?.trim().orEmpty()
        if (k.startsWith("/v0/avatars/")) return k
        return if (AVATAR_KEY.matches(k)) "/v0/$k" else null
    }

    /** Whether [hash] is 64 lowercase hex characters (an icon id). */
    public fun isIconHash(hash: String): Boolean = SHA256.matches(hash)
}

/**
 * Sends 1 to [MirrorContract.MAX_BATCH] captured notifications. The session needs a
 * device (`409 device_required` otherwise). An invalid item fails the whole
 * batch with `422` (`details.index`).
 */
public suspend fun NotificClient.mirrorNotifications(items: List<MirrorItem>): MirrorResult {
    require(items.size in 1..MirrorContract.MAX_BATCH) { "1 to ${MirrorContract.MAX_BATCH} items per upload" }
    return call(
        HttpMethod.Post, "/v0/me/mirror/notifications", MirrorResult.serializer(),
        body = Wire.json.encodeToJsonElement(MirrorBatch.serializer(), MirrorBatch(items)),
    )
}

/** Tells the server this phone is still mirroring (204; clears its silence warning). */
public suspend fun NotificClient.mirrorHeartbeat(heartbeat: MirrorHeartbeat) {
    call(
        HttpMethod.Post, "/v0/me/mirror/heartbeat", JsonElement.serializer(),
        body = Wire.json.encodeToJsonElement(MirrorHeartbeat.serializer(), heartbeat),
    )
}

/** The person's phones that mirror, with their last heartbeat. */
public suspend fun NotificClient.mirrorSources(): List<MirrorSource> =
    call(HttpMethod.Get, "/v0/me/mirror/sources", MirrorSources.serializer()).sources

/**
 * Uploads an app icon (`PUT /v0/me/mirror/icons/{sha256}`): [png] is the PNG,
 * up to 64 KiB and 256×256, and [sha256] its hash (64 lowercase hex). Content
 * addressed: uploading the same icon again is harmless (`204`). `422` when
 * the image is invalid or the hash differs; `429` past 300 new icons a day.
 */
public suspend fun NotificClient.uploadMirrorIcon(sha256: String, png: ByteArray) {
    require(MirrorContract.isIconHash(sha256)) { "sha256 must be 64 lowercase hex characters" }
    require(png.size <= MirrorContract.ICON_MAX_BYTES) { "icon larger than ${MirrorContract.ICON_MAX_BYTES} bytes" }
    call(HttpMethod.Put, "/v0/me/mirror/icons/$sha256", JsonElement.serializer(), raw = RawBody(png, ContentType.Image.PNG))
}

/** "Mute this conversation" asked for this phone from another device (the session of the phone that mirrors). */
public suspend fun NotificClient.mirrorMutes(): List<MirrorMute> =
    call(HttpMethod.Get, "/v0/me/mirror/mutes", MirrorMutes.serializer()).mutes

/** Confirms the mutes this phone turned into rules (`204`). */
public suspend fun NotificClient.ackMirrorMutes(ids: List<String>) {
    if (ids.isEmpty()) return
    call(
        HttpMethod.Post, "/v0/me/mirror/mutes/ack", JsonElement.serializer(),
        body = buildJsonObject { putJsonArray("ids") { ids.forEach { add(JsonPrimitive(it)) } } },
    )
}

/**
 * Asks the phone that mirrored [notificationId] to stop sending that
 * conversation (only for the person's own mirror; `404` otherwise). Returns
 * the id of the request.
 */
public suspend fun NotificClient.createMirrorMute(notificationId: String): String =
    call(
        HttpMethod.Post, "/v0/me/mirror/mutes", MirrorMuteCreated.serializer(),
        body = buildJsonObject { put("notification_id", notificationId) },
    ).id

/** Whether the organization [workspaceHandle] accepts notifications forwarded by its members' phones. */
public suspend fun NotificClient.workspaceMirror(workspaceHandle: String): WorkspaceMirror =
    call(HttpMethod.Get, "/v0/workspaces/${mirrorPath(workspaceHandle)}/mirror", WorkspaceMirror.serializer())

/** Turns forwarding into the organization on or off (owner or admin). */
public suspend fun NotificClient.updateWorkspaceMirror(workspaceHandle: String, inbound: Boolean): WorkspaceMirror {
    val r = call(
        HttpMethod.Put, "/v0/workspaces/${mirrorPath(workspaceHandle)}/mirror", JsonElement.serializer(),
        body = Wire.json.encodeToJsonElement(WorkspaceMirror.serializer(), WorkspaceMirror(inbound)),
    )
    // The server may answer the setting or nothing (204).
    return (r as? JsonObject)?.let { runCatching { Wire.json.decodeFromJsonElement(WorkspaceMirror.serializer(), it) }.getOrNull() } ?: WorkspaceMirror(inbound)
}

private fun mirrorPath(handle: String): String =
    java.net.URLEncoder.encode(handle.removePrefix("@"), Charsets.UTF_8).replace("+", "%20")
