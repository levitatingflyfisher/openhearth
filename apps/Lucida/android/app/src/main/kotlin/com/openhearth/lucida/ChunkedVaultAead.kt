package com.openhearth.lucida

import android.media.MediaDataSource
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.math.BigInteger
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.security.GeneralSecurityException
import java.security.SecureRandom
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Pure-JVM seekable O(1)-RAM reader for Lucida `KSL3` chunked
 * ChaCha20-Poly1305 AEAD vault videos.
 *
 * Design highlights:
 * - Stateless `FileChannel.read(ByteBuffer, pos)` (`pread64`) so disk I/O and
 *   BoringSSL AEAD decryption never block `cacheLock`, cancellation, or
 *   concurrent read-ahead prefetch.
 * - Bounded LRU cache (default 8 chunks = 2 MiB max for 256 KiB chunks) so
 *   `MediaExtractor` header probes and interleaved video/audio track reads
 *   never thrash or re-decrypt the same chunk.
 * - Optional 1-chunk background sequential read-ahead prefetch with in-flight
 *   request deduplication.
 * - Lock-free `AtomicBoolean` cancellation so UI-thread teardown (`onPause`,
 *   `onStop`, `dispose`) aborts in-flight reads immediately in < 1 ms.
 * - All cached plaintext buffers and key material are zeroized on eviction and
 *   on [close].
 */
internal class Ksl3ChunkReader(
    private val filePath: String,
    keyBytes: ByteArray,
    private val assetId: String,
    private val maxCachedChunks: Int = DEFAULT_MAX_CACHED_CHUNKS,
    private val prefetchExecutor: ExecutorService? = null,
    private val externalCancelCheck: (() -> Boolean)? = null,
) {
    companion object {
        const val DEFAULT_MAX_CACHED_CHUNKS = 8
        val KSL3_MAGIC = byteArrayOf(0x4B, 0x53, 0x4C, 0x33)
        const val KSL3_VERSION: Byte = 1
        const val FIXED_PREFIX_LEN = 36
        const val MAC_LEN = 16
        const val NONCE_LEN = 12
        const val NONCE_PREFIX_LEN = 8
        const val MIN_CHUNK_SIZE = 4 * 1024
        const val MAX_CHUNK_SIZE = 4 * 1024 * 1024
        const val MAX_HEADER_BOX_LEN = 4 * 1024 * 1024
    }

    private class InFlightChunk {
        val done = CountDownLatch(1)

        @Volatile
        var error: Throwable? = null

        @Volatile
        var aborted: Boolean = false
    }

    private val effectiveMaxCachedChunks: Int = maxCachedChunks.coerceAtLeast(1)
    private val key: ByteArray = keyBytes.copyOf()
    private val cacheLock = Any()
    private val cancelled = AtomicBoolean(false)

    @Volatile
    private var closed = false

    private var raf: RandomAccessFile? = null
    private var fileChannel: FileChannel? = null
    private var secretKeySpec: SecretKeySpec? = null

    private var chunkSize: Int = 0
    private var totalPlaintextSize: Long = 0L
    private var chunkCount: Int = 0
    private var chunksStartOffset: Long = 0L
    private var noncePrefix: ByteArray = ByteArray(NONCE_PREFIX_LEN)
    private val chunkLabelBytes: ByteArray =
        "lucida:locked:$assetId:ksl3:chunk:".toByteArray(Charsets.UTF_8)

    private val chunkCache = LinkedHashMap<Int, ByteArray>(
        effectiveMaxCachedChunks * 2,
        0.75f,
        true,
    )
    private val inFlightChunks = HashMap<Int, InFlightChunk>()

    val decryptCount = AtomicInteger(0)
    val cacheHitCount = AtomicInteger(0)
    val prefetchCount = AtomicInteger(0)

    init {
        if (key.size != 32) {
            key.fill(0)
            throw IllegalArgumentException("KSL3 key must be 32 bytes")
        }
        secretKeySpec = SecretKeySpec(key, "ChaCha20")
        try {
            openAndAuthenticateHeader()
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    val size: Long
        get() = totalPlaintextSize

    val isCancelledOrClosed: Boolean
        get() = closed || cancelled.get() || (externalCancelCheck?.invoke() == true)

    fun cachedChunkCount(): Int = synchronized(cacheLock) { chunkCache.size }

    private fun openAndAuthenticateHeader() {
        val file = RandomAccessFile(filePath, "r")
        raf = file
        val ch = file.channel
        fileChannel = ch

        val diskLen = file.length()
        if (diskLen < FIXED_PREFIX_LEN + MAC_LEN) {
            throw IOException("KSL3 blob is truncated")
        }

        val prefix = ByteArray(FIXED_PREFIX_LEN)
        readFullyAt(ch, 0L, prefix)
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
        readFullyAt(ch, FIXED_PREFIX_LEN.toLong(), headerBox)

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

        val headerPlain = ChaCha20Poly1305Compat.decrypt(
            key = key,
            keySpec = secretKeySpec,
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

    /**
     * Lock-free immediate cancellation safe to call from the Android UI thread
     * during `onPause`, `onStop`, or `dispose`.
     */
    fun cancel() {
        if (!cancelled.compareAndSet(false, true)) return
        val waiters: List<InFlightChunk>
        synchronized(cacheLock) {
            waiters = inFlightChunks.values.toList()
            inFlightChunks.clear()
        }
        for (flight in waiters) {
            flight.aborted = true
            flight.done.countDown()
        }
    }

    fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (isCancelledOrClosed) return -1
        if (size <= 0) return 0
        if (position < 0L || position >= totalPlaintextSize) return -1

        val remainingInFile = totalPlaintextSize - position
        val targetBytes = minOf(size.toLong(), remainingInFile).toInt()
        var copied = 0
        var cursor = position
        var lastChunkIdx = -1

        while (copied < targetBytes) {
            if (isCancelledOrClosed) return -1
            val chunkIdx = (cursor / chunkSize.toLong()).toInt()
            val inChunkOffset = (cursor % chunkSize.toLong()).toInt()
            val toCopy = copyFromChunk(
                chunkIdx = chunkIdx,
                inChunkOffset = inChunkOffset,
                dst = buffer,
                dstOffset = offset + copied,
                maxLen = targetBytes - copied,
            )
            if (toCopy <= 0) {
                return if (copied > 0 && !isCancelledOrClosed) copied else -1
            }
            copied += toCopy
            cursor += toCopy.toLong()
            lastChunkIdx = chunkIdx
        }

        if (lastChunkIdx >= 0 && !isCancelledOrClosed) {
            schedulePrefetchIfNeeded(lastChunkIdx + 1)
        }
        return if (copied > 0) copied else -1
    }

    private fun copyFromChunk(
        chunkIdx: Int,
        inChunkOffset: Int,
        dst: ByteArray,
        dstOffset: Int,
        maxLen: Int,
    ): Int {
        while (!isCancelledOrClosed) {
            var existingFlight: InFlightChunk? = null
            var ownFlight: InFlightChunk? = null

            synchronized(cacheLock) {
                if (isCancelledOrClosed) return -1
                val cached = chunkCache[chunkIdx]
                if (cached != null) {
                    cacheHitCount.incrementAndGet()
                    val available = cached.size - inChunkOffset
                    if (available <= 0) return 0
                    val n = minOf(maxLen, available)
                    System.arraycopy(cached, inChunkOffset, dst, dstOffset, n)
                    return n
                }
                existingFlight = inFlightChunks[chunkIdx]
                if (existingFlight == null) {
                    ownFlight = InFlightChunk()
                    inFlightChunks[chunkIdx] = ownFlight!!
                }
            }

            if (existingFlight != null) {
                try {
                    existingFlight!!.done.await()
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return -1
                }
                if (isCancelledOrClosed || existingFlight!!.aborted || existingFlight!!.error != null) {
                    return -1
                }
                // Loop back to read from chunkCache.
                continue
            }

            val flight = ownFlight!!
            var decrypted: ByteArray? = null
            try {
                decrypted = decryptChunkFromDisk(chunkIdx)
                synchronized(cacheLock) {
                    if (inFlightChunks[chunkIdx] === flight) {
                        inFlightChunks.remove(chunkIdx)
                    }
                    if (isCancelledOrClosed) {
                        decrypted.fill(0)
                        flight.aborted = true
                        return -1
                    }
                    insertIntoCacheLocked(chunkIdx, decrypted)
                    val available = decrypted.size - inChunkOffset
                    val n = if (available > 0) minOf(maxLen, available) else 0
                    if (n > 0) {
                        System.arraycopy(decrypted, inChunkOffset, dst, dstOffset, n)
                    }
                    return n
                }
            } catch (t: Throwable) {
                decrypted?.fill(0)
                flight.error = t
                synchronized(cacheLock) {
                    if (inFlightChunks[chunkIdx] === flight) {
                        inFlightChunks.remove(chunkIdx)
                    }
                }
                return -1
            } finally {
                flight.done.countDown()
            }
        }
        return -1
    }

    private fun schedulePrefetchIfNeeded(nextChunkIdx: Int) {
        val exec = prefetchExecutor ?: return
        if (nextChunkIdx < 0 || nextChunkIdx >= chunkCount || isCancelledOrClosed) return
        val flight: InFlightChunk
        synchronized(cacheLock) {
            if (isCancelledOrClosed) return
            if (chunkCache.containsKey(nextChunkIdx) || inFlightChunks.containsKey(nextChunkIdx)) {
                return
            }
            flight = InFlightChunk()
            inFlightChunks[nextChunkIdx] = flight
        }
        try {
            exec.execute {
                runPrefetch(nextChunkIdx, flight)
            }
        } catch (_: RejectedExecutionException) {
            synchronized(cacheLock) {
                if (inFlightChunks[nextChunkIdx] === flight) {
                    inFlightChunks.remove(nextChunkIdx)
                }
            }
            flight.aborted = true
            flight.done.countDown()
        }
    }

    private fun runPrefetch(chunkIdx: Int, flight: InFlightChunk) {
        var decrypted: ByteArray? = null
        try {
            if (isCancelledOrClosed) {
                flight.aborted = true
                return
            }
            decrypted = decryptChunkFromDisk(chunkIdx)
            synchronized(cacheLock) {
                if (inFlightChunks[chunkIdx] === flight) {
                    inFlightChunks.remove(chunkIdx)
                }
                if (isCancelledOrClosed) {
                    decrypted.fill(0)
                    flight.aborted = true
                    return
                }
                insertIntoCacheLocked(chunkIdx, decrypted)
                prefetchCount.incrementAndGet()
            }
        } catch (t: Throwable) {
            decrypted?.fill(0)
            flight.error = t
            synchronized(cacheLock) {
                if (inFlightChunks[chunkIdx] === flight) {
                    inFlightChunks.remove(chunkIdx)
                }
            }
        } finally {
            flight.done.countDown()
        }
    }

    private fun insertIntoCacheLocked(chunkIdx: Int, plain: ByteArray) {
        val prev = chunkCache.remove(chunkIdx)
        if (prev != null && prev !== plain) {
            prev.fill(0)
        }
        while (chunkCache.size >= effectiveMaxCachedChunks && chunkCache.isNotEmpty()) {
            val iter = chunkCache.entries.iterator()
            val oldest = iter.next()
            iter.remove()
            oldest.value.fill(0)
        }
        chunkCache[chunkIdx] = plain
    }

    private fun decryptChunkFromDisk(chunkIdx: Int): ByteArray {
        val ch: FileChannel
        val localKeySpec: SecretKeySpec?
        val localKeyCopy: ByteArray?
        val localNoncePrefix: ByteArray
        synchronized(cacheLock) {
            if (isCancelledOrClosed) throw IOException("KSL3 reader cancelled")
            ch = fileChannel ?: throw IOException("KSL3 file is closed")
            localKeySpec = secretKeySpec
            localKeyCopy = if (ChaCha20Poly1305Compat.usesNativeJca) null else key.copyOf()
            localNoncePrefix = noncePrefix.copyOf()
        }

        try {
            val plainLen = if (chunkIdx < chunkCount - 1) {
                chunkSize
            } else {
                (totalPlaintextSize - (chunkIdx.toLong() * chunkSize.toLong())).toInt()
            }
            val diskOffset =
                chunksStartOffset + (chunkIdx.toLong() * (chunkSize.toLong() + MAC_LEN.toLong()))
            val recordBytes = ByteArray(plainLen + MAC_LEN)
            readFullyAt(ch, diskOffset, recordBytes)
            if (isCancelledOrClosed) {
                throw IOException("KSL3 reader cancelled")
            }

            val nonce = ByteArray(NONCE_LEN)
            System.arraycopy(localNoncePrefix, 0, nonce, 0, NONCE_PREFIX_LEN)
            nonce[8] = ((chunkIdx ushr 24) and 0xFF).toByte()
            nonce[9] = ((chunkIdx ushr 16) and 0xFF).toByte()
            nonce[10] = ((chunkIdx ushr 8) and 0xFF).toByte()
            nonce[11] = (chunkIdx and 0xFF).toByte()

            val aad = ByteArray(chunkLabelBytes.size + 17)
            System.arraycopy(chunkLabelBytes, 0, aad, 0, chunkLabelBytes.size)
            val aadBuf = ByteBuffer.wrap(aad, chunkLabelBytes.size, 17).order(ByteOrder.BIG_ENDIAN)
            aadBuf.putInt(chunkIdx)
            aadBuf.putLong(totalPlaintextSize)
            aadBuf.putInt(chunkSize)
            aadBuf.put(if (chunkIdx == chunkCount - 1) 1.toByte() else 0.toByte())

            val plain = ChaCha20Poly1305Compat.decrypt(
                key = localKeyCopy,
                keySpec = localKeySpec,
                nonce = nonce,
                ciphertextWithTag = recordBytes,
                aad = aad,
            )
            decryptCount.incrementAndGet()
            return plain
        } finally {
            localKeyCopy?.fill(0)
            localNoncePrefix.fill(0)
        }
    }

    private fun readFullyAt(channel: FileChannel, startPosition: Long, dst: ByteArray) {
        val bb = ByteBuffer.wrap(dst)
        var pos = startPosition
        while (bb.hasRemaining()) {
            if (isCancelledOrClosed) {
                throw IOException("KSL3 read cancelled")
            }
            val n = channel.read(bb, pos)
            if (n < 0) {
                throw IOException("Unexpected EOF reading KSL3 blob at $pos")
            }
            pos += n.toLong()
        }
    }

    fun close() {
        cancel()
        val fileToClose: RandomAccessFile?
        synchronized(cacheLock) {
            if (closed) return
            closed = true
            for (flight in inFlightChunks.values) {
                flight.aborted = true
                flight.done.countDown()
            }
            inFlightChunks.clear()
            for (buf in chunkCache.values) {
                buf.fill(0)
            }
            chunkCache.clear()
            key.fill(0)
            noncePrefix.fill(0)
            secretKeySpec = null
            fileChannel = null
            fileToClose = raf
            raf = null
        }
        try {
            fileToClose?.close()
        } catch (_: Exception) {
        }
    }
}

/**
 * Android [MediaDataSource] adapter backed by [Ksl3ChunkReader] for Lucida
 * `KSL3` chunked ChaCha20-Poly1305 AEAD vault videos.
 */
internal class ChunkedAeadMediaDataSource(
    filePath: String,
    keyBytes: ByteArray,
    assetId: String,
    maxCachedChunks: Int = Ksl3ChunkReader.DEFAULT_MAX_CACHED_CHUNKS,
    prefetchExecutor: ExecutorService? = null,
    externalCancelCheck: (() -> Boolean)? = null,
) : MediaDataSource() {

    private val reader = Ksl3ChunkReader(
        filePath = filePath,
        keyBytes = keyBytes,
        assetId = assetId,
        maxCachedChunks = maxCachedChunks,
        prefetchExecutor = prefetchExecutor,
        externalCancelCheck = externalCancelCheck,
    )

    fun cancel() {
        reader.cancel()
    }

    override fun getSize(): Long = reader.size

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int =
        reader.readAt(position, buffer, offset, size)

    override fun close() {
        reader.close()
    }
}

/**
 * Native hardware-accelerated BoringSSL / JCA `KSL3` vault sealer and legacy
 * `KSL1`/`KSL2` -> `KSL3` upgrader so large videos never stall on pure-Dart
 * ChaCha20-Poly1305.
 */
internal object Ksl3NativeVaultCodec {
    private val KSL1_MAGIC = byteArrayOf(0x4B, 0x53, 0x4C, 0x31)
    private val KSL2_MAGIC = byteArrayOf(0x4B, 0x53, 0x4C, 0x32)
    private val KSL3_MAGIC = Ksl3ChunkReader.KSL3_MAGIC
    private const val NONCE_LEN = 12
    private const val MAC_LEN = 16
    private const val STREAM_BUFFER_SIZE = 256 * 1024
    private val secureRandom = SecureRandom()
    private val contentB64Regex = Regex("\"contentBytesB64\"\\s*:\\s*\"([^\"]+)\"")

    /**
     * Atomically upgrades a legacy `KSL1` or `KSL2` `.lclock` video blob on
     * disk to seekable chunked `KSL3` using hardware-accelerated BoringSSL
     * ChaCha20-Poly1305. Returns `true` if the file is now `KSL3`.
     */
    fun upgradeLegacyBlobToKsl3(
        blobFilePath: String,
        keyBytes: ByteArray,
        assetId: String,
        enrichedMetaJson: String,
        chunkSize: Int = 256 * 1024,
    ): Boolean {
        if (keyBytes.size != 32) return false
        val blobFile = File(blobFilePath)
        if (!blobFile.exists() || !blobFile.isFile) return false
        val fileLen = blobFile.length()
        if (fileLen < 4L) return false

        val magic = ByteArray(4)
        FileInputStream(blobFile).use { fis ->
            if (readExact(fis, magic, 0, 4) < 4) return false
        }
        if (magic.contentEquals(KSL3_MAGIC)) return true
        val isV1 = magic.contentEquals(KSL1_MAGIC)
        val isV2 = magic.contentEquals(KSL2_MAGIC)
        if (!isV1 && !isV2) return false
        if (fileLen < (4 + NONCE_LEN + MAC_LEN).toLong()) return false

        val keyCopy = keyBytes.copyOf()
        var plaintextFrame: ByteArray? = null
        var decodedV1Bytes: ByteArray? = null
        try {
            val aad = "lucida:locked:$assetId".toByteArray(Charsets.UTF_8)
            plaintextFrame = decryptLegacyBlobFile(blobFile, keyCopy, aad)

            val videoBytes: ByteArray
            val videoOffset: Int
            val videoLength: Int
            if (isV2) {
                if (plaintextFrame.size < 4) return false
                val metaLen = ByteBuffer.wrap(plaintextFrame, 0, 4)
                    .order(ByteOrder.BIG_ENDIAN)
                    .int
                if (metaLen < 0 || 4 + metaLen > plaintextFrame.size) return false
                videoBytes = plaintextFrame
                videoOffset = 4 + metaLen
                videoLength = plaintextFrame.size - videoOffset
            } else {
                val jsonText = String(plaintextFrame, Charsets.UTF_8)
                val match = contentB64Regex.find(jsonText) ?: return false
                val b64 = match.groupValues[1]
                decodedV1Bytes = decodeBase64(b64)
                videoBytes = decodedV1Bytes
                videoOffset = 0
                videoLength = decodedV1Bytes.size
            }
            if (videoLength <= 0) return false

            val headerMetaJson = injectKsl3TotalSize(enrichedMetaJson, videoLength.toLong(), chunkSize)
            val tmpFile = File("$blobFilePath.ksl3tmp")
            try {
                sealBytesToKsl3File(
                    destFile = tmpFile,
                    assetId = assetId,
                    headerMetaJson = headerMetaJson,
                    plaintext = videoBytes,
                    plaintextOffset = videoOffset,
                    plaintextLength = videoLength,
                    key = keyCopy,
                    chunkSize = chunkSize,
                )
                replaceFileAtomically(tmpFile, blobFile)
            } finally {
                if (tmpFile.exists()) {
                    tmpFile.delete()
                }
            }
            return true
        } finally {
            plaintextFrame?.fill(0)
            decodedV1Bytes?.fill(0)
            keyCopy.fill(0)
        }
    }

    /**
     * Streams a local plaintext video file directly into a `KSL3` chunked AEAD
     * file on disk in O(chunkSize) RAM using native BoringSSL ChaCha20-Poly1305.
     */
    fun sealFileToKsl3(
        sourceFilePath: String,
        destFilePath: String,
        keyBytes: ByteArray,
        assetId: String,
        headerMetaJson: String,
        chunkSize: Int = 256 * 1024,
    ): Boolean {
        if (keyBytes.size != 32) return false
        if (chunkSize < Ksl3ChunkReader.MIN_CHUNK_SIZE ||
            chunkSize > Ksl3ChunkReader.MAX_CHUNK_SIZE
        ) {
            return false
        }
        val sourceFile = File(sourceFilePath)
        if (!sourceFile.exists() || !sourceFile.isFile) return false
        val totalSize = sourceFile.length()
        if (totalSize < 0L) return false

        val destFile = File(destFilePath)
        destFile.parentFile?.mkdirs()
        val tmpFile = File("$destFilePath.ksl3tmp")
        val keyCopy = keyBytes.copyOf()
        val keySpec = SecretKeySpec(keyCopy, "ChaCha20")
        val staging = ByteArray(chunkSize)
        val noncePrefix = ByteArray(Ksl3ChunkReader.NONCE_PREFIX_LEN)
        secureRandom.nextBytes(noncePrefix)

        try {
            val resolvedHeaderJson = injectKsl3TotalSize(headerMetaJson, totalSize, chunkSize)
            val chunkCount = if (totalSize == 0L) {
                0
            } else {
                ((totalSize + chunkSize.toLong() - 1L) / chunkSize.toLong()).toInt()
            }

            FileOutputStream(tmpFile).use { fos ->
                writeKsl3Header(
                    fos = fos,
                    assetId = assetId,
                    headerMetaJson = resolvedHeaderJson,
                    totalPlaintextSize = totalSize,
                    chunkSize = chunkSize,
                    chunkCount = chunkCount,
                    noncePrefix = noncePrefix,
                    key = keyCopy,
                    keySpec = keySpec,
                )

                if (totalSize > 0L) {
                    val chunkLabel = "lucida:locked:$assetId:ksl3:chunk:".toByteArray(Charsets.UTF_8)
                    var chunkIdx = 0
                    var totalRead = 0L
                    FileInputStream(sourceFile).use { fis ->
                        while (totalRead < totalSize) {
                            val toRead = minOf(chunkSize.toLong(), totalSize - totalRead).toInt()
                            val actuallyRead = readExact(fis, staging, 0, toRead)
                            if (actuallyRead != toRead) {
                                throw IOException("Source file truncated while sealing KSL3")
                            }
                            val chunkPlain = if (actuallyRead == staging.size) {
                                staging
                            } else {
                                staging.copyOfRange(0, actuallyRead)
                            }
                            val record = encryptKsl3Chunk(
                                plaintext = chunkPlain,
                                chunkLabel = chunkLabel,
                                noncePrefix = noncePrefix,
                                chunkIdx = chunkIdx,
                                totalPlaintextSize = totalSize,
                                chunkSize = chunkSize,
                                isFinal = chunkIdx == chunkCount - 1,
                                key = keyCopy,
                                keySpec = keySpec,
                            )
                            fos.write(record)
                            if (chunkPlain !== staging) {
                                chunkPlain.fill(0)
                            }
                            totalRead += actuallyRead.toLong()
                            chunkIdx++
                        }
                    }
                }
                fos.fd.sync()
            }
            replaceFileAtomically(tmpFile, destFile)
            return true
        } finally {
            staging.fill(0)
            noncePrefix.fill(0)
            keyCopy.fill(0)
            if (tmpFile.exists()) {
                tmpFile.delete()
            }
        }
    }

    private fun decryptLegacyBlobFile(
        blobFile: File,
        key: ByteArray,
        aad: ByteArray,
    ): ByteArray {
        val header = ByteArray(4 + NONCE_LEN + MAC_LEN)
        val totalLen = blobFile.length()
        val cipherLen = (totalLen - header.size).toInt()
        FileInputStream(blobFile).use { fis ->
            if (readExact(fis, header, 0, header.size) != header.size) {
                throw IOException("Legacy blob header truncated")
            }
            val nonce = header.copyOfRange(4, 4 + NONCE_LEN)
            val mac = header.copyOfRange(4 + NONCE_LEN, header.size)
            return ChaCha20Poly1305Compat.decryptStreamWithDetachedMac(
                key = key,
                nonce = nonce,
                ciphertextStream = fis,
                ciphertextLength = cipherLen,
                mac = mac,
                aad = aad,
                streamBufferSize = STREAM_BUFFER_SIZE,
            )
        }
    }

    private fun sealBytesToKsl3File(
        destFile: File,
        assetId: String,
        headerMetaJson: String,
        plaintext: ByteArray,
        plaintextOffset: Int,
        plaintextLength: Int,
        key: ByteArray,
        chunkSize: Int,
    ) {
        val keySpec = SecretKeySpec(key, "ChaCha20")
        val totalSize = plaintextLength.toLong()
        val chunkCount = if (totalSize == 0L) {
            0
        } else {
            ((totalSize + chunkSize.toLong() - 1L) / chunkSize.toLong()).toInt()
        }
        val noncePrefix = ByteArray(Ksl3ChunkReader.NONCE_PREFIX_LEN)
        secureRandom.nextBytes(noncePrefix)
        val chunkLabel = "lucida:locked:$assetId:ksl3:chunk:".toByteArray(Charsets.UTF_8)

        try {
            FileOutputStream(destFile).use { fos ->
                writeKsl3Header(
                    fos = fos,
                    assetId = assetId,
                    headerMetaJson = headerMetaJson,
                    totalPlaintextSize = totalSize,
                    chunkSize = chunkSize,
                    chunkCount = chunkCount,
                    noncePrefix = noncePrefix,
                    key = key,
                    keySpec = keySpec,
                )
                var offset = plaintextOffset
                val end = plaintextOffset + plaintextLength
                var chunkIdx = 0
                while (offset < end) {
                    val len = minOf(chunkSize, end - offset)
                    val slice = plaintext.copyOfRange(offset, offset + len)
                    try {
                        val record = encryptKsl3Chunk(
                            plaintext = slice,
                            chunkLabel = chunkLabel,
                            noncePrefix = noncePrefix,
                            chunkIdx = chunkIdx,
                            totalPlaintextSize = totalSize,
                            chunkSize = chunkSize,
                            isFinal = chunkIdx == chunkCount - 1,
                            key = key,
                            keySpec = keySpec,
                        )
                        fos.write(record)
                    } finally {
                        slice.fill(0)
                    }
                    offset += len
                    chunkIdx++
                }
                fos.fd.sync()
            }
        } finally {
            noncePrefix.fill(0)
        }
    }

    private fun writeKsl3Header(
        fos: FileOutputStream,
        assetId: String,
        headerMetaJson: String,
        totalPlaintextSize: Long,
        chunkSize: Int,
        chunkCount: Int,
        noncePrefix: ByteArray,
        key: ByteArray,
        keySpec: SecretKeySpec,
    ) {
        val headerPlain = headerMetaJson.toByteArray(Charsets.UTF_8)
        try {
            val headerBoxLen = headerPlain.size + MAC_LEN
            val fixedPrefix = ByteArray(Ksl3ChunkReader.FIXED_PREFIX_LEN)
            System.arraycopy(KSL3_MAGIC, 0, fixedPrefix, 0, 4)
            fixedPrefix[4] = Ksl3ChunkReader.KSL3_VERSION
            val bb = ByteBuffer.wrap(fixedPrefix).order(ByteOrder.BIG_ENDIAN)
            bb.putInt(8, chunkSize)
            bb.putLong(12, totalPlaintextSize)
            bb.putInt(20, chunkCount)
            System.arraycopy(noncePrefix, 0, fixedPrefix, 24, Ksl3ChunkReader.NONCE_PREFIX_LEN)
            bb.putInt(32, headerBoxLen)

            val headerNonce = ByteArray(NONCE_LEN)
            System.arraycopy(noncePrefix, 0, headerNonce, 0, Ksl3ChunkReader.NONCE_PREFIX_LEN)
            headerNonce[8] = 0xFF.toByte()
            headerNonce[9] = 0xFF.toByte()
            headerNonce[10] = 0xFF.toByte()
            headerNonce[11] = 0xFF.toByte()

            val label = "lucida:locked:$assetId:ksl3:header".toByteArray(Charsets.UTF_8)
            val headerAad = ByteArray(label.size + fixedPrefix.size)
            System.arraycopy(label, 0, headerAad, 0, label.size)
            System.arraycopy(fixedPrefix, 0, headerAad, label.size, fixedPrefix.size)

            val headerBox = ChaCha20Poly1305Compat.encrypt(
                key = key,
                keySpec = keySpec,
                nonce = headerNonce,
                plaintext = headerPlain,
                aad = headerAad,
            )
            fos.write(fixedPrefix)
            fos.write(headerBox)
        } finally {
            headerPlain.fill(0)
        }
    }

    private fun encryptKsl3Chunk(
        plaintext: ByteArray,
        chunkLabel: ByteArray,
        noncePrefix: ByteArray,
        chunkIdx: Int,
        totalPlaintextSize: Long,
        chunkSize: Int,
        isFinal: Boolean,
        key: ByteArray,
        keySpec: SecretKeySpec,
    ): ByteArray {
        val nonce = ByteArray(NONCE_LEN)
        System.arraycopy(noncePrefix, 0, nonce, 0, Ksl3ChunkReader.NONCE_PREFIX_LEN)
        nonce[8] = ((chunkIdx ushr 24) and 0xFF).toByte()
        nonce[9] = ((chunkIdx ushr 16) and 0xFF).toByte()
        nonce[10] = ((chunkIdx ushr 8) and 0xFF).toByte()
        nonce[11] = (chunkIdx and 0xFF).toByte()

        val aad = ByteArray(chunkLabel.size + 17)
        System.arraycopy(chunkLabel, 0, aad, 0, chunkLabel.size)
        val aadBuf = ByteBuffer.wrap(aad, chunkLabel.size, 17).order(ByteOrder.BIG_ENDIAN)
        aadBuf.putInt(chunkIdx)
        aadBuf.putLong(totalPlaintextSize)
        aadBuf.putInt(chunkSize)
        aadBuf.put(if (isFinal) 1.toByte() else 0.toByte())

        return ChaCha20Poly1305Compat.encrypt(
            key = key,
            keySpec = keySpec,
            nonce = nonce,
            plaintext = plaintext,
            aad = aad,
        )
    }

    private fun injectKsl3TotalSize(
        metaJson: String,
        totalPlaintextSize: Long,
        chunkSize: Int,
    ): String {
        val trimmed = metaJson.trim()
        if (!trimmed.startsWith("{") || !trimmed.endsWith("}")) {
            return "{\"version\":3,\"chunkSize\":$chunkSize,\"totalPlaintextSize\":$totalPlaintextSize}"
        }
        val hasTotal = trimmed.contains("\"totalPlaintextSize\"")
        val hasChunkSize = trimmed.contains("\"chunkSize\"")
        if (hasTotal && hasChunkSize) return trimmed
        val body = trimmed.substring(0, trimmed.length - 1)
        val sb = StringBuilder(body)
        val needsComma = body.trim().length > 1
        var sep = if (needsComma) "," else ""
        if (!hasChunkSize) {
            sb.append(sep).append("\"chunkSize\":").append(chunkSize)
            sep = ","
        }
        if (!hasTotal) {
            sb.append(sep).append("\"totalPlaintextSize\":").append(totalPlaintextSize)
        }
        sb.append("}")
        return sb.toString()
    }

    private fun replaceFileAtomically(tmp: File, target: File) {
        if (!tmp.renameTo(target)) {
            if (target.exists() && !target.delete()) {
                throw IOException("Failed to replace ${target.path}")
            }
            if (!tmp.renameTo(target)) {
                throw IOException("Failed to rename ${tmp.path} to ${target.path}")
            }
        }
    }

    private fun readExact(
        fis: FileInputStream,
        dst: ByteArray,
        offset: Int,
        length: Int,
    ): Int {
        var readTotal = 0
        while (readTotal < length) {
            val n = fis.read(dst, offset + readTotal, length - readTotal)
            if (n < 0) break
            readTotal += n
        }
        return readTotal
    }

    private fun decodeBase64(input: String): ByteArray {
        val out = ByteArrayOutputStream((input.length * 3) / 4)
        var acc = 0
        var bits = 0
        for (ch in input) {
            val v = when (ch) {
                in 'A'..'Z' -> ch.code - 'A'.code
                in 'a'..'z' -> ch.code - 'a'.code + 26
                in '0'..'9' -> ch.code - '0'.code + 52
                '+' -> 62
                '/' -> 63
                '=' -> break
                else -> continue
            }
            acc = (acc shl 6) or v
            bits += 6
            if (bits >= 8) {
                bits -= 8
                out.write((acc ushr bits) and 0xFF)
            }
        }
        return out.toByteArray()
    }
}

/**
 * RFC 8439 ChaCha20-Poly1305 AEAD encryptor/decryptor:
 * - Self-tests Android BoringSSL (`ChaCha20/Poly1305/NoPadding`) and standard
 *   OpenJDK (`ChaCha20-Poly1305`) against the verified pure-Kotlin RFC 8439
 *   reference before enabling the JCA hardware fast path.
 * - Reuses a per-thread [Cipher] instance via [ThreadLocal] to eliminate
 *   `Security.getProviders()` lock contention on every 256 KiB chunk.
 * - Keeps a verified pure-Kotlin fallback for Android API < 28.
 */
internal object ChaCha20Poly1305Compat {
    private val jcaAlgorithm: String? by lazy {
        probeVerifiedJcaAlgorithm()
    }

    private val threadLocalCipher = ThreadLocal<Cipher?>()

    val usesNativeJca: Boolean
        get() = jcaAlgorithm != null

    val activeAlgorithmName: String
        get() = jcaAlgorithm ?: "pure-kotlin"

    private fun probeVerifiedJcaAlgorithm(): String? {
        val candidates = listOf("ChaCha20/Poly1305/NoPadding", "ChaCha20-Poly1305")
        val testKey = ByteArray(32) { (it * 7 + 3).toByte() }
        val testNonce1 = ByteArray(12) { (it * 11 + 5).toByte() }
        val testNonce2 = ByteArray(12) { (it * 13 + 9).toByte() }
        val testAad1 = "lucida:jca:probe:v1".toByteArray(Charsets.UTF_8)
        val testAad2 = "lucida:jca:probe:v2".toByteArray(Charsets.UTF_8)
        val testPlain1 = "lucida-chacha20-poly1305-self-test-1".toByteArray(Charsets.UTF_8)
        val testPlain2 = "lucida-chacha20-poly1305-self-test-2-reuse".toByteArray(Charsets.UTF_8)

        for (name in candidates) {
            try {
                val keySpec = SecretKeySpec(testKey, "ChaCha20")
                val enc = Cipher.getInstance(name)
                val dec = Cipher.getInstance(name)

                // Pass 1: fresh Cipher instance encrypt + RFC 8439 cross-check + decrypt.
                enc.init(Cipher.ENCRYPT_MODE, keySpec, IvParameterSpec(testNonce1))
                enc.updateAAD(testAad1)
                val ct1 = enc.doFinal(testPlain1)
                if (!decryptPureKotlin(testKey, testNonce1, ct1, testAad1).contentEquals(testPlain1)) {
                    continue
                }
                dec.init(Cipher.DECRYPT_MODE, keySpec, IvParameterSpec(testNonce1))
                dec.updateAAD(testAad1)
                if (!dec.doFinal(ct1).contentEquals(testPlain1)) continue

                // Pass 2: explicitly verify reusing the SAME Cipher instances
                // across a second distinct nonce + AAD (required for ThreadLocal<Cipher>).
                enc.init(Cipher.ENCRYPT_MODE, keySpec, IvParameterSpec(testNonce2))
                enc.updateAAD(testAad2)
                val ct2 = enc.doFinal(testPlain2)
                if (!decryptPureKotlin(testKey, testNonce2, ct2, testAad2).contentEquals(testPlain2)) {
                    continue
                }
                dec.init(Cipher.DECRYPT_MODE, keySpec, IvParameterSpec(testNonce2))
                dec.updateAAD(testAad2)
                if (dec.doFinal(ct2).contentEquals(testPlain2)) {
                    return name
                }
            } catch (_: Throwable) {
                // Candidate unsupported or unsafe for instance reuse on this provider.
            }
        }
        return null
    }

    private fun borrowCipher(algorithm: String): Cipher {
        val existing = threadLocalCipher.get()
        if (existing != null) return existing
        val created = Cipher.getInstance(algorithm)
        threadLocalCipher.set(created)
        return created
    }

    private fun discardThreadLocalCipher() {
        threadLocalCipher.remove()
    }

    fun encrypt(
        key: ByteArray,
        keySpec: SecretKeySpec? = null,
        nonce: ByteArray,
        plaintext: ByteArray,
        aad: ByteArray,
    ): ByteArray {
        val alg = jcaAlgorithm
        if (alg != null) {
            try {
                val cipher = borrowCipher(alg)
                cipher.init(
                    Cipher.ENCRYPT_MODE,
                    keySpec ?: SecretKeySpec(key, "ChaCha20"),
                    IvParameterSpec(nonce),
                )
                if (aad.isNotEmpty()) {
                    cipher.updateAAD(aad)
                }
                return cipher.doFinal(plaintext)
            } catch (t: Throwable) {
                discardThreadLocalCipher()
                throw t
            }
        }
        return encryptPureKotlin(key, nonce, plaintext, aad)
    }

    fun decrypt(
        key: ByteArray?,
        keySpec: SecretKeySpec? = null,
        nonce: ByteArray,
        ciphertextWithTag: ByteArray,
        aad: ByteArray,
    ): ByteArray {
        val alg = jcaAlgorithm
        if (alg != null) {
            val spec = keySpec
                ?: key?.let { SecretKeySpec(it, "ChaCha20") }
                ?: throw GeneralSecurityException("Missing key")
            try {
                val cipher = borrowCipher(alg)
                cipher.init(
                    Cipher.DECRYPT_MODE,
                    spec,
                    IvParameterSpec(nonce),
                )
                if (aad.isNotEmpty()) {
                    cipher.updateAAD(aad)
                }
                return cipher.doFinal(ciphertextWithTag)
            } catch (t: Throwable) {
                discardThreadLocalCipher()
                throw t
            }
        }
        val rawKey = key ?: throw GeneralSecurityException("Missing raw key for pure-Kotlin path")
        return decryptPureKotlin(rawKey, nonce, ciphertextWithTag, aad)
    }

    /**
     * Streams ciphertext from [ciphertextStream] and verifies trailing [mac]
     * without allocating a duplicate `[ciphertext][mac]` buffer on disk upgrade.
     */
    fun decryptStreamWithDetachedMac(
        key: ByteArray,
        nonce: ByteArray,
        ciphertextStream: FileInputStream,
        ciphertextLength: Int,
        mac: ByteArray,
        aad: ByteArray,
        streamBufferSize: Int = 256 * 1024,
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
            val ioBuf = ByteArray(minOf(streamBufferSize, ciphertextLength.coerceAtLeast(1)))
            var remaining = ciphertextLength
            var partialOut: ByteArrayOutputStream? = null
            while (remaining > 0) {
                val toRead = minOf(ioBuf.size, remaining)
                val n = ciphertextStream.read(ioBuf, 0, toRead)
                if (n < 0) throw IOException("Unexpected EOF in legacy ciphertext")
                val produced = cipher.update(ioBuf, 0, n)
                if (produced != null && produced.isNotEmpty()) {
                    val acc = partialOut ?: ByteArrayOutputStream(ciphertextLength).also {
                        partialOut = it
                    }
                    acc.write(produced)
                }
                remaining -= n
            }
            val finalPart = cipher.doFinal(mac)
            val acc = partialOut
            if (acc == null) {
                return finalPart
            }
            acc.write(finalPart)
            return acc.toByteArray()
        }

        val ctWithTag = ByteArray(ciphertextLength + mac.size)
        var off = 0
        while (off < ciphertextLength) {
            val n = ciphertextStream.read(ctWithTag, off, ciphertextLength - off)
            if (n < 0) throw IOException("Unexpected EOF in legacy ciphertext")
            off += n
        }
        System.arraycopy(mac, 0, ctWithTag, ciphertextLength, mac.size)
        return decryptPureKotlin(key, nonce, ctWithTag, aad)
    }

    internal fun encryptPureKotlin(
        key: ByteArray,
        nonce: ByteArray,
        plaintext: ByteArray,
        aad: ByteArray,
    ): ByteArray {
        val ctLen = plaintext.size
        val out = ByteArray(ctLen + 16)
        var counter = 1
        var offset = 0
        while (offset < ctLen) {
            val block = chacha20Block(key, counter++, nonce)
            val n = minOf(64, ctLen - offset)
            for (i in 0 until n) {
                out[offset + i] = (plaintext[offset + i].toInt() xor block[i].toInt()).toByte()
            }
            block.fill(0)
            offset += n
        }

        val polyKeyBlock = chacha20Block(key, 0, nonce)
        val polyKey = polyKeyBlock.copyOfRange(0, 32)
        polyKeyBlock.fill(0)

        val macInput = ByteArrayOutputStream(aad.size + ctLen + 48)
        macInput.write(aad)
        val aadPad = (16 - (aad.size % 16)) % 16
        if (aadPad > 0) macInput.write(ByteArray(aadPad))
        macInput.write(out, 0, ctLen)
        val ctPad = (16 - (ctLen % 16)) % 16
        if (ctPad > 0) macInput.write(ByteArray(ctPad))
        val lengths = ByteArray(16)
        ByteBuffer.wrap(lengths).order(ByteOrder.LITTLE_ENDIAN)
            .putLong(aad.size.toLong())
            .putLong(ctLen.toLong())
        macInput.write(lengths)

        val tag = poly1305Mac(polyKey, macInput.toByteArray())
        polyKey.fill(0)
        System.arraycopy(tag, 0, out, ctLen, 16)
        return out
    }

    internal fun decryptPureKotlin(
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
