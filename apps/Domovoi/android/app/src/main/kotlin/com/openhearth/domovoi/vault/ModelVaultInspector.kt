package com.openhearth.domovoi.vault

import android.content.Context
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest

/**
 * Disk-truth inspector for `filesDir/models/` and honest runtime availability
 * probe for native ONNX / LiteRT bridges.
 */
object ModelVaultInspector {
    data class InstalledArtifact(
        val fileName: String,
        val sizeBytes: Long,
        val sha256: String,
    )

    data class ModelInstallCheck(
        val modelId: String,
        val installed: Boolean,
        val missingFiles: List<String>,
        val mismatchedFiles: List<String>,
    )

    private data class ExpectedArtifact(
        val fileName: String,
        val expectedSha256: String? = null,
    )

    private val knownModelArtifacts: Map<String, List<ExpectedArtifact>> = mapOf(
        "gemma4-e2b-it-int4" to listOf(
            ExpectedArtifact("gemma4-e2b-it-int4.task"),
        ),
        "gemma4-e4b-it-int4" to listOf(
            ExpectedArtifact("gemma4-e4b-it-int4.task"),
        ),
        "moonshine-v2-small-int8" to listOf(
            ExpectedArtifact(
                "encoder_model_quantized.onnx",
                "69c786908794eb9e2e50d7137c4e755abdde7b4bdebffd68fe0c292eee5ffc55",
            ),
            ExpectedArtifact(
                "decoder_model_merged_quantized.onnx",
                "3bd2e7a7e94c608b1988fa035be1f1b1f2acdbe059f7fe5cc70d85201c2835f5",
            ),
        ),
        "piper-lessac-medium-onnx" to listOf(
            ExpectedArtifact(
                "en_US-lessac-medium.onnx",
                "5efe09e69902187827af646e1a6e9d269dee769f9877d17b16b1b46eeaaf019f",
            ),
        ),
        "doctr-crnn-mobilenet-v3-int8" to listOf(
            ExpectedArtifact("doctr-crnn-mobilenet-v3-int8.onnx"),
        ),
        "siglip2-base-patch16-int8" to listOf(
            ExpectedArtifact("siglip2-base-patch16-int8.onnx"),
        ),
        "openhearth-earprint-diarizer-int8" to listOf(
            ExpectedArtifact(
                "earprint_diarizer_int8.onnx",
                "e5d40e6f282f1f60ef1fb5a0e158d8049d9dcb58e34f739f8ae4c88961851fd9",
            ),
        ),
        "openhearth-kitchen-dereverb-int8" to listOf(
            ExpectedArtifact(
                "dereverb_int8.onnx",
                "9901fed4074d13b7c84efad2a2a6b68f900f26df98f43f65c3cfd0ff8497d828",
            ),
        ),
        "openhearth-elder-eot-int8" to listOf(
            ExpectedArtifact(
                "elder_eot_int8.onnx",
                "5584a39051ffd914f61746ef1c3dc88fdcbd87e0659f1971d39c86e5e516faaa",
            ),
        ),
        "openhearth-receiptnet-3ch-int8" to listOf(
            ExpectedArtifact(
                "receiptnet_3ch_v2_real_int8.onnx",
                "a3f046d293f2045e984efb32db49a49cffd3113fed11979647729e6c47cc0fa1",
            ),
        ),
    )

    fun modelsDir(context: Context): File {
        val dir = File(context.filesDir, "models")
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    fun listInstalledArtifacts(context: Context): List<InstalledArtifact> {
        val dir = modelsDir(context)
        val files = dir.listFiles() ?: return emptyList()
        return files
            .filter { it.isFile && !it.name.endsWith(".part") && !it.name.endsWith(".validator") && it.length() > 0 }
            .sortedBy { it.name }
            .map { file ->
                InstalledArtifact(
                    fileName = file.name,
                    sizeBytes = file.length(),
                    sha256 = sha256File(file),
                )
            }
    }

    fun checkModelInstalled(context: Context, modelId: String): ModelInstallCheck {
        val dir = modelsDir(context)
        val expected = knownModelArtifacts[modelId] ?: listOf(ExpectedArtifact("$modelId.onnx"))
        val missing = mutableListOf<String>()
        val mismatched = mutableListOf<String>()

        for (artifact in expected) {
            val file = File(dir, artifact.fileName)
            if (!file.isFile || file.length() <= 0L) {
                missing.add(artifact.fileName)
                continue
            }
            if (artifact.expectedSha256 != null) {
                val actual = sha256File(file)
                if (!actual.equals(artifact.expectedSha256, ignoreCase = true)) {
                    mismatched.add(artifact.fileName)
                }
            }
        }
        return ModelInstallCheck(
            modelId = modelId,
            installed = missing.isEmpty() && mismatched.isEmpty(),
            missingFiles = missing,
            mismatchedFiles = mismatched,
        )
    }

    fun deleteSafeArtifact(context: Context, fileName: String): Boolean {
        if (fileName.isBlank() || fileName.contains('/') || fileName.contains('\\') || fileName.contains("..")) {
            return false
        }
        val dir = modelsDir(context)
        val target = File(dir, fileName)
        if (!target.canonicalPath.startsWith(dir.canonicalPath + File.separator)) {
            return false
        }
        var deleted = false
        if (target.exists()) {
            deleted = target.delete()
        }
        File(dir, "$fileName.part").takeIf { it.exists() }?.delete()
        File(dir, "$fileName.part.validator").takeIf { it.exists() }?.delete()
        return deleted
    }

    fun isOnnxRuntimeAvailable(): Boolean = isClassPresent("ai.onnxruntime.OrtEnvironment")

    fun isLiteRtRuntimeAvailable(): Boolean =
        isClassPresent("com.google.mediapipe.tasks.genai.llminference.LlmInference")

    private fun isClassPresent(className: String): Boolean {
        return try {
            Class.forName(className)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun sha256File(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(65536)
        FileInputStream(file).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
