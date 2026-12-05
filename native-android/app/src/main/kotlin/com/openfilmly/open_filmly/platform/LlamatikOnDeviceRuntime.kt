package com.openfilmly.open_filmly.platform

import com.llamatik.library.platform.GenStream
import com.llamatik.library.platform.LlamaBridge
import com.openfilmly.core.llm.LlmErrorKind
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.llm.OnDeviceLlamaRuntime
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Android 端进程内 `llama.cpp` 运行时实现（基于 Maven Central 的 `com.llamatik:library`）。
 * 无需外部 `llama-server`，直接在 Android App 进程内加载 GGUF 模型并离线推理。
 */
class LlamatikOnDeviceRuntime : OnDeviceLlamaRuntime {
    private val lock = Mutex()
    @Volatile
    private var loadedPath: String? = null

    override val isAvailable: Boolean = true

    private suspend fun ensureLoaded(modelPath: String) {
        if (loadedPath == modelPath) return
        val file = File(modelPath)
        if (!file.exists()) {
            throw LlmException(LlmErrorKind.NOT_CONFIGURED, "内置模型文件不存在，请先下载模型。")
        }
        withContext(Dispatchers.IO) {
            if (loadedPath != null) {
                runCatching { LlamaBridge.shutdown() }
                loadedPath = null
            }
            val ok = LlamaBridge.initGenerateModel(modelPath)
            if (!ok) {
                throw LlmException(LlmErrorKind.UNKNOWN, "端侧模型加载失败，请确认设备可用内存充足或重新下载模型。")
            }
            loadedPath = modelPath
        }
    }

    override suspend fun generate(
        modelPath: String,
        prompt: String,
        maxTokens: Int,
        temperature: Double,
    ): String = lock.withLock {
        ensureLoaded(modelPath)
        withContext(Dispatchers.IO) {
            LlamaBridge.generate(prompt)
                .replace("<|im_end|>", "")
                .replace("<|endoftext|>", "")
                .trim()
        }
    }

    override fun generateStream(
        modelPath: String,
        prompt: String,
        maxTokens: Int,
        temperature: Double,
    ): Flow<String> = callbackFlow {
        lock.withLock {
            ensureLoaded(modelPath)
            withContext(Dispatchers.IO) {
                var failedMessage: String? = null
                LlamaBridge.generateStream(
                    prompt = prompt,
                    callback = object : GenStream {
                        override fun onDelta(text: String) {
                            val clean = text
                                .replace("<|im_end|>", "")
                                .replace("<|endoftext|>", "")
                            if (clean.isNotEmpty()) {
                                trySend(clean)
                            }
                        }

                        override fun onComplete() {
                            // 同步调用返回后由外层 close()
                        }

                        override fun onError(message: String) {
                            failedMessage = message
                        }
                    }
                )
                failedMessage?.let { msg ->
                    close(LlmException(LlmErrorKind.UNKNOWN, "端侧推理失败：$msg"))
                    return@withContext
                }
            }
        }
        close()
        awaitClose { }
    }

    override suspend fun unload() = lock.withLock {
        withContext(Dispatchers.IO) {
            if (loadedPath != null) {
                runCatching { LlamaBridge.shutdown() }
                loadedPath = null
            }
        }
    }
}
