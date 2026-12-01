package com.openhearth.lucida

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class ChunkedVaultAeadTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun deterministicBytes(length: Int): ByteArray =
        ByteArray(length) { i -> ((i * 31) + (i ushr 8) + 17).toByte() }

    private fun testKey(): ByteArray = ByteArray(32) { i -> (i + 7).toByte() }

    private fun sealTestKsl3File(
        assetId: String,
        payload: ByteArray,
        key: ByteArray,
        chunkSize: Int = 256 * 1024,
    ): File {
        val src = tempFolder.newFile("$assetId.mp4")
        src.writeBytes(payload)
        val dst = File(tempFolder.root, "$assetId.lclock")
        val ok = Ksl3NativeVaultCodec.sealFileToKsl3(
            sourceFilePath = src.absolutePath,
            destFilePath = dst.absolutePath,
            keyBytes = key,
            assetId = assetId,
            headerMetaJson = """{"version":3,"mimeType":"video/mp4","hasEncryptedBytes":true}""",
            chunkSize = chunkSize,
        )
        assertTrue("KSL3 native seal must succeed", ok)
        return dst
    }

    @Test
    fun nativeJcaCipherProbeSucceedsAndMatchesPureKotlinBitForBit() {
        assertTrue(
            "Expected verified JCA ChaCha20-Poly1305 fast path, got ${ChaCha20Poly1305Compat.activeAlgorithmName}",
            ChaCha20Poly1305Compat.usesNativeJca,
        )
        val alg = ChaCha20Poly1305Compat.activeAlgorithmName
        assertTrue(
            "Algorithm must be ChaCha20/Poly1305/NoPadding or ChaCha20-Poly1305, got $alg",
            alg == "ChaCha20/Poly1305/NoPadding" || alg == "ChaCha20-Poly1305",
        )

        val key = testKey()
        val nonce = ByteArray(12) { i -> (i * 5 + 1).toByte() }
        val aad = "lucida:locked:probe_asset:ksl3:chunk:0".toByteArray(Charsets.UTF_8)
        val plain = deterministicBytes(8192 + 137)

        val jcaCt = ChaCha20Poly1305Compat.encrypt(
            key = key,
            nonce = nonce,
            plaintext = plain,
            aad = aad,
        )
        val pureCt = ChaCha20Poly1305Compat.encryptPureKotlin(
            key = key,
            nonce = nonce,
            plaintext = plain,
            aad = aad,
        )
        assertArrayEquals("JCA and pure-Kotlin ciphertext+tag must match bit-for-bit", pureCt, jcaCt)

        val decViaJca = ChaCha20Poly1305Compat.decrypt(
            key = key,
            nonce = nonce,
            ciphertextWithTag = pureCt,
            aad = aad,
        )
        val decViaPure = ChaCha20Poly1305Compat.decryptPureKotlin(
            key = key,
            nonce = nonce,
            ciphertextWithTag = jcaCt,
            aad = aad,
        )
        assertArrayEquals(plain, decViaJca)
        assertArrayEquals(plain, decViaPure)

        // Verify ThreadLocal<Cipher> reuse with a second distinct nonce & AAD on the same thread.
        val nonce2 = ByteArray(12) { i -> (i * 9 + 17).toByte() }
        val aad2 = "lucida:locked:probe_asset:ksl3:chunk:1".toByteArray(Charsets.UTF_8)
        val plain2 = deterministicBytes(4096 + 53)
        val ct2 = ChaCha20Poly1305Compat.encrypt(key, null, nonce2, plain2, aad2)
        val dec2 = ChaCha20Poly1305Compat.decrypt(key, null, nonce2, ct2, aad2)
        assertArrayEquals(plain2, dec2)
    }

    @Test
    fun lruCacheDecryptsChunkOnlyOnceAcrossFiftySmallOverlappingReads() {
        val key = testKey()
        val chunkSize = 256 * 1024
        val payload = deterministicBytes(chunkSize * 2 + 12345)
        val blobFile = sealTestKsl3File(
            assetId = "vid_lru_50",
            payload = payload,
            key = key,
            chunkSize = chunkSize,
        )

        val reader = Ksl3ChunkReader(
            filePath = blobFile.absolutePath,
            keyBytes = key,
            assetId = "vid_lru_50",
            maxCachedChunks = Ksl3ChunkReader.DEFAULT_MAX_CACHED_CHUNKS,
            prefetchExecutor = null,
        )
        try {
            assertEquals(payload.size.toLong(), reader.size)

            // Simulate MediaExtractor probing ftyp/moov with 50 overlapping
            // 4 KiB - 16 KiB reads inside chunk 0.
            val buf = ByteArray(16 * 1024)
            for (i in 0 until 50) {
                val pos = (i * 2048).toLong()
                val reqLen = 4096 + ((i % 4) * 4096)
                val n = reader.readAt(pos, buf, 0, reqLen)
                assertEquals(reqLen, n)
                val expected = payload.copyOfRange(pos.toInt(), pos.toInt() + reqLen)
                assertArrayEquals("Mismatch on read #$i", expected, buf.copyOfRange(0, n))
            }

            assertEquals(
                "50 small overlapping reads within chunk 0 must trigger exactly 1 decrypt",
                1,
                reader.decryptCount.get(),
            )
            assertEquals(
                "49 of 50 reads must be LRU cache hits",
                49,
                reader.cacheHitCount.get(),
            )
        } finally {
            reader.close()
        }
    }

    @Test
    fun eightChunkLruCachePreventsAudioVideoInterleavingThrashAndPrefetchesNextChunk() {
        val key = testKey()
        val chunkSize = 16 * 1024
        val payload = deterministicBytes(chunkSize * 12)
        val blobFile = sealTestKsl3File(
            assetId = "vid_interleave",
            payload = payload,
            key = key,
            chunkSize = chunkSize,
        )

        // 1) Verify 8-chunk LRU holds 8 interleaved chunks without thrashing.
        val noPrefetchReader = Ksl3ChunkReader(
            filePath = blobFile.absolutePath,
            keyBytes = key,
            assetId = "vid_interleave",
            maxCachedChunks = 8,
            prefetchExecutor = null,
        )
        try {
            val buf = ByteArray(1024)
            // Repeat interleaved access across 8 distinct chunks 5 times (40 reads).
            repeat(5) { round ->
                for (chunkIdx in 0 until 8) {
                    val pos = (chunkIdx * chunkSize + round * 128).toLong()
                    val n = noPrefetchReader.readAt(pos, buf, 0, 512)
                    assertEquals(512, n)
                }
            }
            assertEquals(8, noPrefetchReader.decryptCount.get())
            assertEquals(32, noPrefetchReader.cacheHitCount.get())
            assertEquals(8, noPrefetchReader.cachedChunkCount())

            // Reading chunk 9 keeps cache bounded at 8 entries (LRU eviction).
            val n9 = noPrefetchReader.readAt((9 * chunkSize).toLong(), buf, 0, 512)
            assertEquals(512, n9)
            assertEquals(8, noPrefetchReader.cachedChunkCount())
        } finally {
            noPrefetchReader.close()
        }

        // 2) Verify 1-chunk sequential read-ahead prefetch warms chunk i+1.
        val prefetchExec = Executors.newSingleThreadExecutor()
        val prefetchReader = Ksl3ChunkReader(
            filePath = blobFile.absolutePath,
            keyBytes = key,
            assetId = "vid_interleave",
            maxCachedChunks = 8,
            prefetchExecutor = prefetchExec,
        )
        try {
            val buf = ByteArray(1024)
            assertEquals(512, prefetchReader.readAt(0L, buf, 0, 512))
            // Wait briefly for the background prefetch of chunk 1 to finish.
            val deadline = System.nanoTime() + 2_000_000_000L
            while (prefetchReader.prefetchCount.get() < 1 && System.nanoTime() < deadline) {
                Thread.sleep(5)
            }
            assertTrue("Expected sequential prefetch of chunk 1", prefetchReader.prefetchCount.get() >= 1)

            val hitsBefore = prefetchReader.cacheHitCount.get()
            assertEquals(512, prefetchReader.readAt(chunkSize.toLong(), buf, 0, 512))
            assertTrue(
                "Reading prefetched chunk 1 must be an immediate cache hit",
                prefetchReader.cacheHitCount.get() > hitsBefore,
            )
        } finally {
            prefetchReader.close()
            prefetchExec.shutdownNow()
        }
    }

    @Test
    fun cancelImmediatelyAbortsReadAtWithoutBlocking() {
        val key = testKey()
        val chunkSize = 16 * 1024
        val payload = deterministicBytes(chunkSize * 3)
        val blobFile = sealTestKsl3File(
            assetId = "vid_cancel",
            payload = payload,
            key = key,
            chunkSize = chunkSize,
        )

        val externalCancel = AtomicBoolean(false)
        val reader = Ksl3ChunkReader(
            filePath = blobFile.absolutePath,
            keyBytes = key,
            assetId = "vid_cancel",
            externalCancelCheck = { externalCancel.get() },
        )
        try {
            val buf = ByteArray(512)
            assertEquals(512, reader.readAt(0L, buf, 0, 512))

            // Cancel via direct cancel() returns immediately and aborts readAt with -1.
            val startNs = System.nanoTime()
            reader.cancel()
            val cancelElapsedMs = (System.nanoTime() - startNs) / 1_000_000.0
            assertTrue("cancel() must complete in < 5 ms, took ${cancelElapsedMs}ms", cancelElapsedMs < 5.0)
            assertEquals(-1, reader.readAt(chunkSize.toLong(), buf, 0, 512))
        } finally {
            reader.close()
        }

        // Also verify externalCancelCheck aborts readAt immediately.
        val reader2 = Ksl3ChunkReader(
            filePath = blobFile.absolutePath,
            keyBytes = key,
            assetId = "vid_cancel",
            externalCancelCheck = { externalCancel.get() },
        )
        try {
            val buf = ByteArray(512)
            externalCancel.set(true)
            assertEquals(-1, reader2.readAt(0L, buf, 0, 512))
        } finally {
            reader2.close()
        }
    }

    @Test
    fun nativeUpgradeConvertsLegacyKsl1AndKsl2BlobsToValidKsl3() {
        val key = testKey()
        val videoPayload = deterministicBytes(40 * 1024 + 777)

        // Build legacy KSL2 blob: [KSL2][nonce12][mac16][ciphertext]
        // Plaintext frame: [uint32be metaLen][metaJson][videoPayload]
        val v2AssetId = "legacy_v2_vid"
        val v2Meta = """{"version":2,"hasEncryptedBytes":true}""".toByteArray(Charsets.UTF_8)
        val v2Frame = ByteArray(4 + v2Meta.size + videoPayload.size)
        ByteBuffer.wrap(v2Frame, 0, 4).order(ByteOrder.BIG_ENDIAN).putInt(v2Meta.size)
        System.arraycopy(v2Meta, 0, v2Frame, 4, v2Meta.size)
        System.arraycopy(videoPayload, 0, v2Frame, 4 + v2Meta.size, videoPayload.size)

        val v2Nonce = ByteArray(12) { i -> (i + 21).toByte() }
        val v2Aad = "lucida:locked:$v2AssetId".toByteArray(Charsets.UTF_8)
        val v2CtWithMac = ChaCha20Poly1305Compat.encrypt(key, null, v2Nonce, v2Frame, v2Aad)
        val v2CtLen = v2CtWithMac.size - 16
        val v2File = tempFolder.newFile("$v2AssetId.lclock")
        FileOutputStream(v2File).use { fos ->
            fos.write("KSL2".toByteArray(Charsets.US_ASCII))
            fos.write(v2Nonce)
            fos.write(v2CtWithMac, v2CtLen, 16)
            fos.write(v2CtWithMac, 0, v2CtLen)
        }

        val upgradedV2 = Ksl3NativeVaultCodec.upgradeLegacyBlobToKsl3(
            blobFilePath = v2File.absolutePath,
            keyBytes = key,
            assetId = v2AssetId,
            enrichedMetaJson = """{"version":3,"mimeType":"video/mp4","hasEncryptedBytes":true}""",
            chunkSize = 16 * 1024,
        )
        assertTrue("KSL2 -> KSL3 native upgrade must succeed", upgradedV2)
        val v2Reader = Ksl3ChunkReader(v2File.absolutePath, key, v2AssetId)
        try {
            assertEquals(videoPayload.size.toLong(), v2Reader.size)
            val actual = ByteArray(videoPayload.size)
            assertEquals(videoPayload.size, v2Reader.readAt(0L, actual, 0, actual.size))
            assertArrayEquals(videoPayload, actual)
        } finally {
            v2Reader.close()
        }

        // Build legacy KSL1 blob: JSON with contentBytesB64
        val v1AssetId = "legacy_v1_vid"
        val b64 = Base64.getEncoder().encodeToString(videoPayload)
        val v1Plain = """{"version":1,"hasEncryptedBytes":true,"contentBytesB64":"$b64"}"""
            .toByteArray(Charsets.UTF_8)
        val v1Nonce = ByteArray(12) { i -> (i + 41).toByte() }
        val v1Aad = "lucida:locked:$v1AssetId".toByteArray(Charsets.UTF_8)
        val v1CtWithMac = ChaCha20Poly1305Compat.encrypt(key, null, v1Nonce, v1Plain, v1Aad)
        val v1CtLen = v1CtWithMac.size - 16
        val v1File = tempFolder.newFile("$v1AssetId.lclock")
        FileOutputStream(v1File).use { fos ->
            fos.write("KSL1".toByteArray(Charsets.US_ASCII))
            fos.write(v1Nonce)
            fos.write(v1CtWithMac, v1CtLen, 16)
            fos.write(v1CtWithMac, 0, v1CtLen)
        }

        val upgradedV1 = Ksl3NativeVaultCodec.upgradeLegacyBlobToKsl3(
            blobFilePath = v1File.absolutePath,
            keyBytes = key,
            assetId = v1AssetId,
            enrichedMetaJson = "{ }",
            chunkSize = 16 * 1024,
        )
        assertTrue("KSL1 -> KSL3 native upgrade must succeed even with whitespace-only metaJson", upgradedV1)
        val v1Reader = Ksl3ChunkReader(v1File.absolutePath, key, v1AssetId)
        try {
            assertEquals(videoPayload.size.toLong(), v1Reader.size)
            val actual = ByteArray(videoPayload.size)
            assertEquals(videoPayload.size, v1Reader.readAt(0L, actual, 0, actual.size))
            assertArrayEquals(videoPayload, actual)
        } finally {
            v1Reader.close()
        }
    }
}
