package com.openfilmly.desktop.platform

import com.openfilmly.core.diagnostics.FilmlyLog
import com.openfilmly.core.diagnostics.FilmlyLogCategory
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.JdkHttpTransport
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File

data class LocalLlamaServerConfig(
    val serverBinaryPath: String = "",
    val modelPath: String,
    val loraPath: String = "",
    val port: Int = 8080,
    val contextSize: Int = 4096,
    val gpuLayers: Int = 99
) {
    val baseUrl: String get() = "http://localhost:$port/v1"
    val healthUrl: String get() = "http://localhost:$port/health"
}

sealed interface LocalLlamaServerStatus {
    data object Stopped : LocalLlamaServerStatus
    data object Starting : LocalLlamaServerStatus
    data class Running(val baseUrl: String) : LocalLlamaServerStatus
    data class Failed(val message: String) : LocalLlamaServerStatus
}

/**
 * Windows / macOS 桌面端 `llama-server` 本地 C++ 小模型进程管理器。
 * 支持加载 `.gguf` 小模型与可选 `--lora` 特异化微调适配器，启动后暴露 OpenAI 兼容接口。
 */
class LocalLlamaServerManager(
    private val transport: HttpTransport = JdkHttpTransport()
) {
    @Volatile
    private var process: Process? = null

    @Volatile
    var status: LocalLlamaServerStatus = LocalLlamaServerStatus.Stopped
        private set

    suspend fun start(config: LocalLlamaServerConfig): LocalLlamaServerStatus = withContext(Dispatchers.IO) {
        val modelPath = config.modelPath.trim()
        if (modelPath.isEmpty()) {
            return@withContext fail("请先选择或填写本地 .gguf 模型文件路径")
        }
        val modelFile = File(modelPath)
        if (!modelFile.isFile) {
            return@withContext fail("模型文件不存在：$modelPath")
        }
        val binary = detectServerBinary(config.serverBinaryPath)
            ?: return@withContext fail("未找到 llama-server，请先安装 llama.cpp 或手动填写可执行文件路径")

        stop()
        status = LocalLlamaServerStatus.Starting
        val cmd = listOf(binary) + buildArguments(config)
        FilmlyLog.info(FilmlyLogCategory.AGENT, "启动本地 llama-server", mapOf("model" to modelFile.name, "port" to config.port.toString()))

        val started = runCatching {
            ProcessBuilder(cmd)
                .redirectOutput(ProcessBuilder.Redirect.DISCARD)
                .redirectError(ProcessBuilder.Redirect.DISCARD)
                .start()
        }.getOrElse { err ->
            return@withContext fail("启动 llama-server 失败：${err.message ?: err}")
        }
        process = started

        repeat(40) {
            if (!started.isAlive) {
                process = null
                return@withContext fail("llama-server 启动后异常退出（退出码 ${started.exitValue()}）")
            }
            val healthy = runCatching {
                transport.execute(HttpRequest(url = config.healthUrl, connectTimeoutMs = 1500, readTimeoutMs = 1500)).isSuccessful
            }.getOrDefault(false)
            if (healthy) {
                status = LocalLlamaServerStatus.Running(config.baseUrl)
                return@withContext status
            }
            delay(500L)
        }
        stop()
        fail("等待 llama-server 就绪超时，请检查模型文件是否完整")
    }

    fun stop() {
        val proc = process
        process = null
        if (proc != null && proc.isAlive) {
            runCatching { proc.destroy() }
        }
        status = LocalLlamaServerStatus.Stopped
    }

    private fun fail(message: String): LocalLlamaServerStatus {
        status = LocalLlamaServerStatus.Failed(message)
        return status
    }

    companion object {
        fun detectServerBinary(preferred: String = ""): String? {
            val trimmed = preferred.trim()
            if (trimmed.isNotEmpty() && File(trimmed).canExecute()) return trimmed
            val isWindows = System.getProperty("os.name", "").lowercase().contains("win")
            val candidates = if (isWindows) {
                listOf("llama-server.exe", "C:\\llama.cpp\\llama-server.exe")
            } else {
                listOf("/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server", "llama-server")
            }
            for (path in candidates) {
                val f = File(path)
                if (f.isFile && f.canExecute()) return f.absolutePath
            }
            val envPath = System.getenv("PATH").orEmpty()
            val exeName = if (isWindows) "llama-server.exe" else "llama-server"
            for (dir in envPath.split(File.pathSeparator)) {
                val f = File(dir, exeName)
                if (f.isFile && f.canExecute()) return f.absolutePath
            }
            return null
        }

        fun buildArguments(config: LocalLlamaServerConfig): List<String> {
            val args = mutableListOf(
                "-m", config.modelPath.trim(),
                "--host", "localhost",
                "--port", config.port.toString(),
                "-c", config.contextSize.toString(),
                "-ngl", config.gpuLayers.toString(),
                "--flash-attn", "on"
            )
            val lora = config.loraPath.trim()
            if (lora.isNotEmpty()) {
                args += listOf("--lora", lora)
            }
            return args
        }

        const val COMPACT_AGENT_SYSTEM_PROMPT: String =
            "你是 Open Filmly 本地观影助手。请用简洁中文直接作答，严格遵守：\n" +
                "1. 仅基于用户媒体库与已提供的片单/字幕事实回答，不编造不存在的影片或剧情。\n" +
                "2. 防剧透模式：若用户提供了当前播放时间，绝不透露该时间点之后的剧情。\n" +
                "3. 回答保持 2–5 句，优先给出片名、年份与一句推荐理由。"
    }
}
