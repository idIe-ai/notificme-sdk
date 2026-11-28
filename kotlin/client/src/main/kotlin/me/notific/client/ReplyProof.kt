package me.notific.client

import java.time.Instant
import java.util.Base64
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

/**
 * The device proof of [AuthMethod.Biometric]: the answer signed by the
 * device key (ES256 in the Android Keystore, registered with
 * [Envelopes.registerSigningKey]), which only signs after the person's
 * biometrics. The server checks the signature, so a level 2 question is
 * answered with the fingerprint alone, without an authenticator code.
 * Only where [QuestionSet.answerableWithBiometrics] is true. Both fields
 * are base64url without padding.
 */
@Serializable
public data class ReplyDeviceProof(val payload: String, val signature: String) {
    public companion object {
        /** The proof of [payload] (the exact bytes of [payloadOf] that were signed) and its ECDSA DER [signature]. */
        public fun of(payload: ByteArray, signature: ByteArray): ReplyDeviceProof {
            val b64 = Base64.getUrlEncoder().withoutPadding()
            return ReplyDeviceProof(b64.encodeToString(payload), b64.encodeToString(signature))
        }

        /**
         * The bytes the device key signs (`SHA256withECDSA`) for [answers]
         * to [questionSet]: what the person saw ([QuestionSet.contentHash]),
         * what they answered, and the device ([deviceId], [keyId]) that
         * signs. Send the same [answers] in [NotificClient.reply].
         */
        public fun payloadOf(
            questionSet: QuestionSet,
            answers: List<Answer>,
            deviceId: String,
            keyId: String,
            signedAt: Instant = Instant.now(),
        ): ByteArray = buildJsonObject {
            put("type", JsonPrimitive("notificme.reply_signature"))
            put("v", JsonPrimitive(1))
            put("alg", JsonPrimitive("ES256"))
            put("question_set_id", JsonPrimitive(questionSet.id))
            put("version", JsonPrimitive(questionSet.version))
            put("content_hash", JsonPrimitive(questionSet.contentHash))
            put("answers", Wire.json.encodeToJsonElement(ListSerializer(Answer.serializer()), answers))
            put("device_id", JsonPrimitive(deviceId))
            put("key_id", JsonPrimitive(keyId))
            put("signed_at", JsonPrimitive(signedAt.toString()))
        }.toString().toByteArray(Charsets.UTF_8)
    }
}
