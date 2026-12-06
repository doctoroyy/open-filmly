package com.openfilmly.core.llm

import com.openfilmly.core.models.LlmProviderPresets
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL

// ─────────────────────────────────────────────────────────────────────────────
// 内置端侧模型下载管理与进程内 llama.cpp 推理抽象（零外部服务、设备离线运行）。
// ─────────────────────────────────────────────────────────────────────────────

/** 内置端侧 GGUF 模型规格。 */
data class EmbeddedModelSpec(
    val id: String,
    val displayName: String,
    val fileName: String,
    val estimatedBytes: Long,
    val primaryDownloadUrl: String,
    val fallbackDownloadUrl: String,
) {
    companion object {
        /** 默认内置端侧小模型：Qwen3.5-0.8B Q4_K_M（约 530MB，中英文与工具调用均衡）。 */
        val QWEN35_0_8B = EmbeddedModelSpec(
            id = "qwen3.5-0.8b-instruct",
            displayName = "Qwen3.5-0.8B (Q4_K_M · 约 530MB)",
            fileName = "Qwen3.5-0.8B-Q4_K_M.gguf",
            estimatedBytes = 556_000_000L,
            primaryDownloadUrl = "https://hf-mirror.com/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf",
            fallbackDownloadUrl = "https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf",
        )
    }
}

/** 模型下载进度快照。 */
data class EmbeddedModelDownloadProgress(
    val downloadedBytes: Long,
    val totalBytes: Long,
) {
    val fraction: Float
        get() = if (totalBytes <= 0L) 0f else (downloadedBytes.toDouble() / totalBytes.toDouble()).toFloat().coerceIn(0f, 1f)
}

/** 端侧模型文件存储与一键下载管理器（优先国内镜像 `hf-mirror.com`，失败自动回退官方源）。 */
object EmbeddedModelManager {
    private const val MIN_VALID_BYTES = 10_000_000L

    fun modelFile(modelsDir: File, spec: EmbeddedModelSpec = EmbeddedModelSpec.QWEN35_0_8B): File {
        if (!modelsDir.exists()) modelsDir.mkdirs()
        return File(modelsDir, spec.fileName)
    }

    fun isDownloaded(modelsDir: File, spec: EmbeddedModelSpec = EmbeddedModelSpec.QWEN35_0_8B): Boolean =
        modelFile(modelsDir, spec).let { it.exists() && it.length() >= MIN_VALID_BYTES }

    fun delete(modelsDir: File, spec: EmbeddedModelSpec = EmbeddedModelSpec.QWEN35_0_8B) {
        val target = modelFile(modelsDir, spec)
        val part = File(target.parentFile, "${target.name}.part")
        if (part.exists()) part.delete()
        if (target.exists()) target.delete()
    }

    suspend fun download(
        modelsDir: File,
        spec: EmbeddedModelSpec = EmbeddedModelSpec.QWEN35_0_8B,
        onProgress: (EmbeddedModelDownloadProgress) -> Unit,
    ): File = withContext(Dispatchers.IO) {
        val target = modelFile(modelsDir, spec)
        val part = File(target.parentFile, "${target.name}.part")
        val urls = listOf(spec.primaryDownloadUrl, spec.fallbackDownloadUrl)
        var lastError: Throwable? = null

        for (rawUrl in urls) {
            try {
                streamDownload(rawUrl, part, spec.estimatedBytes, onProgress)
                if (target.exists()) target.delete()
                if (!part.renameTo(target)) {
                    part.copyTo(target, overwrite = true)
                    part.delete()
                }
                val finalSize = target.length()
                onProgress(EmbeddedModelDownloadProgress(finalSize, maxOf(finalSize, 1L)))
                return@withContext target
            } catch (ce: CancellationException) {
                if (part.exists()) part.delete()
                throw ce
            } catch (error: Throwable) {
                if (part.exists()) part.delete()
                lastError = error
            }
        }
        throw lastError ?: LlmException(LlmErrorKind.NETWORK, "模型下载失败，请检查网络连接后重试")
    }

    private suspend fun streamDownload(
        rawUrl: String,
        partFile: File,
        estimatedBytes: Long,
        onProgress: (EmbeddedModelDownloadProgress) -> Unit,
    ) {
        val conn = (URL(rawUrl).openConnection() as HttpURLConnection).apply {
            instanceFollowRedirects = true
            connectTimeout = 20_000
            readTimeout = 60_000
            requestMethod = "GET"
            setRequestProperty("User-Agent", "OpenFilmly/2.0")
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw LlmException(LlmErrorKind.NETWORK, "模型下载源返回 HTTP $code")
            }
            val expected = conn.contentLengthLong.takeIf { it > 0L } ?: estimatedBytes
            if (partFile.exists()) partFile.delete()
            var downloaded = 0L
            var lastReported = 0L
            val buffer = ByteArray(128 * 1024)

            conn.inputStream.use { input ->
                FileOutputStream(partFile).use { output ->
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        downloaded += read
                        if (downloaded - lastReported >= 512 * 1024L) {
                            lastReported = downloaded
                            onProgress(EmbeddedModelDownloadProgress(downloaded, maxOf(expected, downloaded)))
                        }
                    }
                    output.flush()
                }
            }
            onProgress(EmbeddedModelDownloadProgress(downloaded, maxOf(expected, downloaded)))
        } finally {
            conn.disconnect()
        }
    }
}

/**
 * 进程内端侧 `llama.cpp` 推理运行时接口（Android 由 `LlamatikOnDeviceRuntime` 实现）。
 */
interface OnDeviceLlamaRuntime {
    val isAvailable: Boolean
    suspend fun generate(modelPath: String, prompt: String, maxTokens: Int, temperature: Double): String
    fun generateStream(modelPath: String, prompt: String, maxTokens: Int, temperature: Double): Flow<String>
    suspend fun unload()
}

/** 端侧推理运行时全局注册表：由 Android/Desktop 启动时注入，保持 `:core` 纯 JVM 可单测。 */
object OnDeviceLlamaRuntimeRegistry {
    @Volatile
    var runtime: OnDeviceLlamaRuntime? = null

    @Volatile
    var defaultModelPathProvider: (() -> String)? = null

    fun register(runtime: OnDeviceLlamaRuntime, defaultModelPathProvider: () -> String) {
        this.runtime = runtime
        this.defaultModelPathProvider = defaultModelPathProvider
    }

    fun resolveDefaultModelPath(): String? = defaultModelPathProvider?.invoke()
}

/**
 * 进程内端侧 AI 客户端：直接调用本机注册的 `OnDeviceLlamaRuntime`（如 Android 上的 `LlamaBridge`），
 * 零外部服务、零 API Key、完全离线运行。
 */
class EmbeddedLlamaLlmClient(
    override val providerId: String = LlmProviderPresets.llamacpp.id,
    override val modelName: String = EmbeddedModelSpec.QWEN35_0_8B.id,
    private val customModelPath: String? = null,
) : LlmClient {

    fun resolvedModelPath(): String? {
        val custom = customModelPath?.trim().orEmpty()
        if (custom.isNotEmpty()) return custom
        return OnDeviceLlamaRuntimeRegistry.resolveDefaultModelPath()
    }

    private fun requireReadyRuntimeAndPath(): Pair<OnDeviceLlamaRuntime, String> {
        val rt = OnDeviceLlamaRuntimeRegistry.runtime
        if (rt == null || !rt.isAvailable) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "当前运行环境尚未加载端侧推理引擎，请在 Android App 内使用。"
            )
        }
        val path = resolvedModelPath()
        if (path.isNullOrBlank() || !File(path).exists()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。"
            )
        }
        return rt to path
    }

    override suspend fun complete(request: LlmRequest): LlmResponse {
        val (rt, path) = requireReadyRuntimeAndPath()
        val prompt = formatChatML(request.messages, request.jsonMode)
        val text = rt.generate(
            modelPath = path,
            prompt = prompt,
            maxTokens = request.maxOutputTokens.coerceAtMost(1024),
            temperature = request.temperature ?: 0.7,
        ).trim()
        return LlmResponse(text = text, toolCalls = emptyList(), model = modelName, finishReason = "stop")
    }

    override fun streamEvents(request: LlmRequest): Flow<LlmStreamEvent> = callbackFlow {
        val (rt, path) = requireReadyRuntimeAndPath()
        val prompt = formatChatML(request.messages, request.jsonMode)
        val full = StringBuilder()
        rt.generateStream(
            modelPath = path,
            prompt = prompt,
            maxTokens = request.maxOutputTokens.coerceAtMost(1024),
            temperature = request.temperature ?: 0.7,
        ).collect { delta ->
            if (delta.isNotEmpty()) {
                full.append(delta)
                trySend(LlmStreamEvent.TextDelta(delta))
            }
        }
        trySend(
            LlmStreamEvent.Done(
                LlmResponse(text = full.toString().trim(), toolCalls = emptyList(), model = modelName, finishReason = "stop")
            )
        )
        close()
        awaitClose { }
    }

    override suspend fun testConnection(): LlmResponse =
        complete(
            LlmRequest(
                messages = listOf(LlmMessage(LlmRole.USER, "用两个字回复：正常")),
                temperature = 0.1,
                maxOutputTokens = 16,
            )
        )

    companion object {
        const val COMPACT_SYSTEM_PROMPT =
            "你是 Open Filmly 内置端侧私人影库助手。回答简洁准确、使用简体中文，优先依据本地媒体库信息作答。"

        fun formatChatML(messages: List<LlmMessage>, jsonMode: Boolean = false): String = buildString {
            val hasSystem = messages.any { it.role == LlmRole.SYSTEM }
            if (!hasSystem) {
                val sys = if (jsonMode) {
                    "你是 Open Filmly 内置端侧影库助手。只输出合法 JSON，不要输出多余解释。"
                } else {
                    COMPACT_SYSTEM_PROMPT
                }
                append("<|im_start|>system\n").append(sys).append("<|im_end|>\n")
            }
            for (msg in messages) {
                val roleTag = when (msg.role) {
                    LlmRole.SYSTEM -> "system"
                    LlmRole.USER -> "user"
                    LlmRole.ASSISTANT -> "assistant"
                    LlmRole.TOOL -> "user"
                }
                val body = if (msg.role == LlmRole.TOOL && !msg.toolName.isNullOrBlank()) {
                    "[工具 ${msg.toolName} 返回]\n${msg.text}"
                } else {
                    msg.text
                }
                append("<|im_start|>").append(roleTag).append("\n").append(body).append("<|im_end|>\n")
            }
            append("<|im_start|>assistant\n")
        }
    }
}
