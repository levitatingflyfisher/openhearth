package com.openhearth.lucida

import android.media.MediaDataSource
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.math.BigInteger
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Seekable O(1)-RAM [MediaDataSource] for Lucida `KSL3` chunked
 * ChaCha20-Poly1305 AEAD vault videos.
 *
 * Reads and verifies only the 256 KiB chunks actually requested by Android's
 * `MediaPlayer` or `MediaMetadataRetriever`, keeping working RAM bounded at
 * ~512 KiB regardless of video file size, writing zero plaintext bytes to
 * disk, and requiring zero `INTERNET` permission.
 */
internal class ChunkedAeadMediaDataSource(
    private val filePath: String,
    keyBytes: ByteArray,
    private val assetId: String,
    private val maxCachedChunks: Int = 2,
) : MediaDataSource() {

    companion object {
        private val KSL3_MAGIC = byteArrayOf(0x4B, 0x53, 0x4C, 0x33)
        private const val KSL3_VERSION: Byte = 1
        private const val FIXED_PREFIX_LEN = 36
        private const val MAC_LEN = 16
        private const val NONCE_LEN = 12
        private const val NONCE_PREFIX_LEN = 8
        private const val MIN_CHUNK_SIZE = 4 * 1024
        private const val MAX_CHUNK_SIZE = 4 * 1024 * 1024
        private const val MAX_HEADER_BOX_LEN = 4 * 1024 * 1024
    }

    private val key: ByteArray = keyBytes.copyOf()
    private val lock = Any()
    private var raf: RandomAccessFile? = null
    private var closed = false

    private var chunkSize: Int = 0
    private var totalPlaintextSize: Long = 0L
    private var chunkCount: Int = 0
    private var chunksStartOffset: Long = 0L
    private var noncePrefix: ByteArray = ByteArray(NONCE_PREFIX_LEN)

    private val chunkCache = LinkedHashMap<Int, ByteArray>(4, 0.75f, true)

    init {
        if (key.size != 32) {
            key.fill(0)
            throw IllegalArgumentException("KSL3 key must be 32 bytes")
        }
        try {
            openAndAuthenticateHeader()
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    private fun openAndAuthenticateHeader() {
        val file = RandomAccessFile(filePath, "r")
        raf = file
        val diskLen = file.length()
        if (diskLen < FIXED_PREFIX_LEN + MAC_LEN) {
            throw IOException("KSL3 blob is truncated")
        }

        val prefix = ByteArray(FIXED_PREFIX_LEN)
        file.seek(0L)
        file.readFully(prefix)
        for (i in 0 until 4) {
            if (prefix[i] != KSL3_MAGIC[i]) {
                throw IOException("Invalid KSL3 magic header")
            }
        }
        if (prefix[4] != KSL3_VERSION) {
            throw IOException("Unsupported KSL3 version: ${prefix[4]}")
        }

        val bb = ByteBuffer.wrap(prefix).order(ByteOrder.BIG_ENDIAN)
        val parsedChunkSize = bb.getInt(8)
        val parsedPlainSize = bb.getLong(12)
        val parsedChunkCount = bb.getInt(20)
        val parsedHeaderBoxLen = bb.getInt(32)

        if (parsedChunkSize < MIN_CHUNK_SIZE || parsedChunkSize > MAX_CHUNK_SIZE) {
            throw IOException("Invalid KSL3 chunkSize: $parsedChunkSize")
        }
        if (parsedPlainSize < 0L) {
            throw IOException("Invalid KSL3 plaintext size")
        }
        if (parsedHeaderBoxLen < MAC_LEN || parsedHeaderBoxLen > MAX_HEADER_BOX_LEN) {
            throw IOException("Invalid KSL3 headerBoxLen: $parsedHeaderBoxLen")
        }

        val expectedChunks = if (parsedPlainSize == 0L) {
            0L
        } else {
            (parsedPlainSize + parsedChunkSize.toLong() - 1L) / parsedChunkSize.toLong()
        }
        if (parsedChunkCount.toLong() != expectedChunks) {
            throw IOException("KSL3 chunkCount mismatch")
        }

        val startOffset = FIXED_PREFIX_LEN.toLong() + parsedHeaderBoxLen.toLong()
        val expectedDiskLen =
            startOffset + (parsedChunkCount.toLong() * MAC_LEN.toLong()) + parsedPlainSize
        if (diskLen != expectedDiskLen) {
            throw IOException("KSL3 disk size mismatch")
        }

        val parsedNoncePrefix = prefix.copyOfRange(24, 32)
        val headerBox = ByteArray(parsedHeaderBoxLen)
        file.seek(FIXED_PREFIX_LEN.toLong())
        file.readFully(headerBox)

        val headerNonce = ByteArray(NONCE_LEN)
        System.arraycopy(parsedNoncePrefix, 0, headerNonce, 0, NONCE_PREFIX_LEN)
        headerNonce[8] = 0xFF.toByte()
        headerNonce[9] = 0xFF.toByte()
        headerNonce[10] = 0xFF.toByte()
        headerNonce[11] = 0xFF.toByte()

        val label = "lucida:locked:$assetId:ksl3:header".toByteArray(Charsets.UTF_8)
        val headerAad = ByteArray(label.size + FIXED_PREFIX_LEN)
        System.arraycopy(label, 0, headerAad, 0, label.size)
        System.arraycopy(prefix, 0, headerAad, label.size, FIXED_PREFIX_LEN)

        // Authenticates fixed prefix, totalPlaintextSize, chunkSize, noncePrefix, and assetId.
        val headerPlain = ChaCha20Poly1305Compat.decrypt(
            key = key,
            nonce = headerNonce,
            ciphertextWithTag = headerBox,
            aad = headerAad,
        )
        headerPlain.fill(0)

        chunkSize = parsedChunkSize
        totalPlaintextSize = parsedPlainSize
        chunkCount = parsedChunkCount
        chunksStartOffset = startOffset
        noncePrefix = parsedNoncePrefix
    }

    override fun getSize(): Long = totalPlaintextSize

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size <= 0) return 0
        if (position < 0L || position >= totalPlaintextSize) return -1
        synchronized(lock) {
            if (closed) return -1
            val remainingInFile = totalPlaintextSize - position
            val targetBytes = minOf(size.toLong(), remainingInFile).toInt()
            var copied = 0
            var cursor = position

            while (copied < targetBytes) {
                if (closed) return -1
                val chunkIdx = (cursor / chunkSize.toLong()).toInt()
                val inChunkOffset = (cursor % chunkSize.toLong()).toInt()
                val plainChunk = try {
                    getOrDecryptChunkLocked(chunkIdx)
                } catch (_: Exception) {
                    return -1
                }
                val available = plainChunk.size - inChunkOffset
                if (available <= 0) break
                val toCopy = minOf(targetBytes - copied, available)
                System.arraycopy(plainChunk, inChunkOffset, buffer, offset + copied, toCopy)
                copied += toCopy
                cursor += toCopy.toLong()
            }
            return if (copied > 0) copied else -1
        }
    }

    private fun getOrDecryptChunkLocked(chunkIdx: Int): ByteArray {
        val cached = chunkCache[chunkIdx]
        if (cached != null) return cached

        val file = raf ?: throw IOException("KSL3 file is closed")
        val plainLen = if (chunkIdx < chunkCount - 1) {
            chunkSize
        } else {
            (totalPlaintextSize - (chunkIdx.toLong() * chunkSize.toLong())).toInt()
        }
        val diskOffset =
            chunksStartOffset + (chunkIdx.toLong() * (chunkSize.toLong() + MAC_LEN.toLong()))
        val recordBytes = ByteArray(plainLen + MAC_LEN)
        file.seek(diskOffset)
        file.readFully(recordBytes)

        val nonce = ByteArray(NONCE_LEN)
        System.arraycopy(noncePrefix, 0, nonce, 0, NONCE_PREFIX_LEN)
        nonce[8] = ((chunkIdx ushr 24) and 0xFF).toByte()
        nonce[9] = ((chunkIdx ushr 16) and 0xFF).toByte()
        nonce[10] = ((chunkIdx ushr 8) and 0xFF).toByte()
        nonce[11] = (chunkIdx and 0xFF).toByte()

        val label = "lucida:locked:$assetId:ksl3:chunk:".toByteArray(Charsets.UTF_8)
        val aad = ByteArray(label.size + 17)
        System.arraycopy(label, 0, aad, 0, label.size)
        val aadBuf = ByteBuffer.wrap(aad, label.size, 17).order(ByteOrder.BIG_ENDIAN)
        aadBuf.putInt(chunkIdx)
        aadBuf.putLong(totalPlaintextSize)
        aadBuf.putInt(chunkSize)
        aadBuf.put(if (chunkIdx == chunkCount - 1) 1.toByte() else 0.toByte())

        val plain = ChaCha20Poly1305Compat.decrypt(
            key = key,
            nonce = nonce,
            ciphertextWithTag = recordBytes,
            aad = aad,
        )

        while (chunkCache.size >= maxCachedChunks && chunkCache.isNotEmpty()) {
            val iter = chunkCache.entries.iterator()
            val oldest = iter.next()
            iter.remove()
            oldest.value.fill(0)
        }
        chunkCache[chunkIdx] = plain
        return plain
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            for (buf in chunkCache.values) {
                buf.fill(0)
            }
            chunkCache.clear()
            key.fill(0)
            noncePrefix.fill(0)
            try {
                raf?.close()
            } catch (_: Exception) {
            }
            raf = null
        }
    }
}

/**
 * RFC 8439 ChaCha20-Poly1305 decryptor: uses Android BoringSSL hardware-backed
 * JCA `ChaCha20/Poly1305/NoPadding` on API 28+ with a verified pure-Kotlin
 * fallback for older Android API levels.
 */
internal object ChaCha20Poly1305Compat {
    private val jcaAlgorithm: String? by lazy {
        val candidates = listOf("ChaCha20/Poly1305/NoPadding", "ChaCha20-Poly1305")
        candidates.firstOrNull { name ->
            try {
                Cipher.getInstance(name)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    fun decrypt(
        key: ByteArray,
        nonce: ByteArray,
        ciphertextWithTag: ByteArray,
        aad: ByteArray,
    ): ByteArray {
        val alg = jcaAlgorithm
        if (alg != null) {
            val cipher = Cipher.getInstance(alg)
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(key, "ChaCha20"),
                IvParameterSpec(nonce),
            )
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            return cipher.doFinal(ciphertextWithTag)
        }
        return decryptPureKotlin(key, nonce, ciphertextWithTag, aad)
    }

    private fun decryptPureKotlin(
        key: ByteArray,
        nonce: ByteArray,
        ciphertextWithTag: ByteArray,
        aad: ByteArray,
    ): ByteArray {
        if (ciphertextWithTag.size < 16) {
            throw GeneralSecurityException("Ciphertext too short")
        }
        val ctLen = ciphertextWithTag.size - 16
        val ct = ciphertextWithTag.copyOfRange(0, ctLen)
        val tag = ciphertextWithTag.copyOfRange(ctLen, ciphertextWithTag.size)

        val polyKeyBlock = chacha20Block(key, 0, nonce)
        val polyKey = polyKeyBlock.copyOfRange(0, 32)
        polyKeyBlock.fill(0)

        val macInput = ByteArrayOutputStream(aad.size + ctLen + 48)
        macInput.write(aad)
        val aadPad = (16 - (aad.size % 16)) % 16
        if (aadPad > 0) macInput.write(ByteArray(aadPad))
        macInput.write(ct)
        val ctPad = (16 - (ctLen % 16)) % 16
        if (ctPad > 0) macInput.write(ByteArray(ctPad))
        val lengths = ByteArray(16)
        ByteBuffer.wrap(lengths).order(ByteOrder.LITTLE_ENDIAN)
            .putLong(aad.size.toLong())
            .putLong(ctLen.toLong())
        macInput.write(lengths)

        val computedTag = poly1305Mac(polyKey, macInput.toByteArray())
        polyKey.fill(0)

        var diff = 0
        for (i in 0 until 16) {
            diff = diff or (computedTag[i].toInt() xor tag[i].toInt())
        }
        if (diff != 0) {
            throw GeneralSecurityException("Poly1305 authentication failed")
        }

        val out = ByteArray(ctLen)
        var counter = 1
        var offset = 0
        while (offset < ctLen) {
            val block = chacha20Block(key, counter++, nonce)
            val n = minOf(64, ctLen - offset)
            for (i in 0 until n) {
                out[offset + i] = (ct[offset + i].toInt() xor block[i].toInt()).toByte()
            }
            block.fill(0)
            offset += n
        }
        return out
    }

    private fun chacha20Block(key: ByteArray, counter: Int, nonce: ByteArray): ByteArray {
        val state = IntArray(16)
        state[0] = 0x61707865
        state[1] = 0x3320646e
        state[2] = 0x79622d32
        state[3] = 0x6b206574
        for (i in 0 until 8) {
            state[4 + i] = leInt(key, i * 4)
        }
        state[12] = counter
        state[13] = leInt(nonce, 0)
        state[14] = leInt(nonce, 4)
        state[15] = leInt(nonce, 8)

        val working = state.copyOf()
        repeat(10) {
            quarterRound(working, 0, 4, 8, 12)
            quarterRound(working, 1, 5, 9, 13)
            quarterRound(working, 2, 6, 10, 14)
            quarterRound(working, 3, 7, 11, 15)
            quarterRound(working, 0, 5, 10, 15)
            quarterRound(working, 1, 6, 11, 12)
            quarterRound(working, 2, 7, 8, 13)
            quarterRound(working, 3, 4, 9, 14)
        }

        val out = ByteArray(64)
        val bb = ByteBuffer.wrap(out).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until 16) {
            bb.putInt(working[i] + state[i])
        }
        return out
    }

    private fun quarterRound(s: IntArray, a: Int, b: Int, c: Int, d: Int) {
        s[a] += s[b]; s[d] = Integer.rotateLeft(s[d] xor s[a], 16)
        s[c] += s[d]; s[b] = Integer.rotateLeft(s[b] xor s[c], 12)
        s[a] += s[b]; s[d] = Integer.rotateLeft(s[d] xor s[a], 8)
        s[c] += s[d]; s[b] = Integer.rotateLeft(s[b] xor s[c], 7)
    }

    private fun leInt(b: ByteArray, off: Int): Int {
        return (b[off].toInt() and 0xFF) or
            ((b[off + 1].toInt() and 0xFF) shl 8) or
            ((b[off + 2].toInt() and 0xFF) shl 16) or
            ((b[off + 3].toInt() and 0xFF) shl 24)
    }

    private fun poly1305Mac(otk: ByteArray, msg: ByteArray): ByteArray {
        val rBytes = otk.copyOfRange(0, 16)
        rBytes[3] = (rBytes[3].toInt() and 15).toByte()
        rBytes[7] = (rBytes[7].toInt() and 15).toByte()
        rBytes[11] = (rBytes[11].toInt() and 15).toByte()
        rBytes[15] = (rBytes[15].toInt() and 15).toByte()
        rBytes[4] = (rBytes[4].toInt() and 252).toByte()
        rBytes[8] = (rBytes[8].toInt() and 252).toByte()
        rBytes[12] = (rBytes[12].toInt() and 252).toByte()

        val r = leBytesToBigInt(rBytes)
        val s = leBytesToBigInt(otk.copyOfRange(16, 32))
        val p = BigInteger.ONE.shiftLeft(130).subtract(BigInteger.valueOf(5))

        var acc = BigInteger.ZERO
        var offset = 0
        while (offset < msg.size) {
            val blockLen = minOf(16, msg.size - offset)
            val block = ByteArray(blockLen + 1)
            System.arraycopy(msg, offset, block, 0, blockLen)
            block[blockLen] = 1
            val n = leBytesToBigInt(block)
            acc = acc.add(n).multiply(r).mod(p)
            offset += blockLen
        }
        acc = acc.add(s)

        val out = ByteArray(16)
        val mask = BigInteger.valueOf(0xFF)
        var tmp = acc
        for (i in 0 until 16) {
            out[i] = tmp.and(mask).toByte()
            tmp = tmp.shiftRight(8)
        }
        return out
    }

    private fun leBytesToBigInt(le: ByteArray): BigInteger {
        val be = ByteArray(le.size)
        for (i in le.indices) {
            be[le.size - 1 - i] = le[i]
        }
        return BigInteger(1, be)
    }
}
