package com.openfilmly.desktop.platform

import com.sun.jna.Library
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.ptr.IntByReference
import java.awt.Desktop
import java.awt.FileDialog
import java.awt.Frame
import java.awt.Window
import java.io.File
import java.net.URI
import javax.swing.JFileChooser
import javax.swing.SwingUtilities
import javax.swing.filechooser.FileNameExtensionFilter

/**
 * Windows DWM 窗口外观沉浸适配与跨平台桌面原生文件对话框工具。
 */
object DesktopWindowChrome {

    private interface DwmapiLibrary : Library {
        fun DwmSetWindowAttribute(hwnd: Pointer, dwAttribute: Int, pvAttribute: IntByReference, cbAttribute: Int): Int
    }

    private val dwmapi: DwmapiLibrary? by lazy {
        val os = System.getProperty("os.name").orEmpty().lowercase()
        if (!os.contains("win")) null else runCatching { Native.load("dwmapi", DwmapiLibrary::class.java) }.getOrNull()
    }

    /** 为 Windows 10/11 原生窗口标题栏应用深色或浅色外观（非 Windows 环境自动忽略）。 */
    fun applyWindowDarkMode(window: Window?, isDark: Boolean) {
        val target = window ?: return
        val lib = dwmapi ?: return
        runCatching {
            val hwnd = Native.getWindowPointer(target) ?: return@runCatching
            val enabled = IntByReference(if (isDark) 1 else 0)
            // DWMWA_USE_IMMERSIVE_DARK_MODE = 20（Win11 / Win10 20H1+）
            lib.DwmSetWindowAttribute(hwnd, 20, enabled, 4)
        }
    }

    /** 使用系统默认浏览器打开隐私政策 / 使用条款 / 技术支持链接。 */
    fun openExternalUrl(url: String): Boolean = runCatching {
        if (!Desktop.isDesktopSupported()) return@runCatching false
        Desktop.getDesktop().browse(URI(url))
        true
    }.getOrDefault(false)

    /** 弹出本地目录选择器。 */
    fun pickDirectory(title: String = "选择影片目录"): File? = runOnEdt {
        val chooser = JFileChooser().apply {
            dialogTitle = title
            fileSelectionMode = JFileChooser.DIRECTORIES_ONLY
            isAcceptAllFileFilterUsed = false
        }
        if (chooser.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
    }

    /** 弹出外挂字幕文件选择器。 */
    fun pickSubtitleFile(title: String = "导入外挂字幕"): File? = runOnEdt {
        val dialog = FileDialog(null as Frame?, title, FileDialog.LOAD).apply {
            setFilenameFilter { _, name ->
                val lower = name.lowercase()
                lower.endsWith(".srt") || lower.endsWith(".ass") || lower.endsWith(".ssa") || lower.endsWith(".vtt")
            }
            isVisible = true
        }
        val dir = dialog.directory
        val file = dialog.file
        if (dir != null && file != null) File(dir, file) else null
    }

    /** 选择待导入的 SQLite 数据库文件。 */
    fun pickDatabaseImportFile(title: String = "选择 Open Filmly 数据库备份"): File? = runOnEdt {
        val chooser = JFileChooser().apply {
            dialogTitle = title
            fileFilter = FileNameExtensionFilter("SQLite 数据库 (*.db, *.sqlite)", "db", "sqlite", "sqlite3")
        }
        if (chooser.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
    }

    /** 选择数据库备份导出目标路径。 */
    fun pickDatabaseExportFile(suggestedName: String = "open_filmly_backup.db"): File? = runOnEdt {
        val chooser = JFileChooser().apply {
            dialogTitle = "导出媒体库快照"
            selectedFile = File(suggestedName)
        }
        if (chooser.showSaveDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
    }

    /** 选择诊断日志压缩包导出目标路径。 */
    fun pickDiagnosticsExportFile(suggestedName: String = "OpenFilmly-Diagnostics.zip"): File? = runOnEdt {
        val chooser = JFileChooser().apply {
            dialogTitle = "导出诊断日志"
            selectedFile = File(suggestedName)
            fileFilter = FileNameExtensionFilter("ZIP 压缩包 (*.zip)", "zip")
        }
        if (chooser.showSaveDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
    }

    private fun <T> runOnEdt(block: () -> T): T? {
        if (SwingUtilities.isEventDispatchThread()) {
            return runCatching(block).getOrNull()
        }
        var result: T? = null
        runCatching {
            SwingUtilities.invokeAndWait { result = runCatching(block).getOrNull() }
        }
        return result
    }
}
