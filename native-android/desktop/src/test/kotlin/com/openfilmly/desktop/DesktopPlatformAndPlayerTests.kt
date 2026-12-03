package com.openfilmly.desktop

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
import com.openfilmly.core.purchase.BillingEntitlementQuery
import com.openfilmly.core.purchase.BillingPurchaseOutcome
import com.openfilmly.core.purchase.ProProductConstants
import com.openfilmly.desktop.platform.DesktopBillingGateway
import com.openfilmly.desktop.platform.DesktopSecretStore
import com.openfilmly.desktop.platform.DesktopSqlDriver
import com.openfilmly.desktop.player.LibVlcJnaPlayer
import com.openfilmly.desktop.player.LibVlcLibraryDiscovery
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class DesktopPlatformAndPlayerTests {

    @Test
    fun `desktop sql driver opens WAL database and persists media`() = runTest {
        val tempDir = Files.createTempDirectory("filmly_desktop_sql").toFile()
        try {
            val dbFile = File(tempDir, "open_filmly.db")
            val driver = DesktopSqlDriver(dbFile.absolutePath)
            val appDb = AppDatabase(driver)
            appDb.ensureInitialized()

            val journalRows = driver.query("PRAGMA journal_mode;")
            assertEquals("wal", journalRows.firstOrNull()?.columns?.values?.firstOrNull()?.asStringOrNull?.lowercase())

            val repo = MediaRepository(appDb)
            repo.upsert(
                Media(
                    id = "win-m-1",
                    title = "测试电影",
                    year = "2025",
                    type = MediaType.MOVIE,
                    path = "D:\\Movies\\test.mkv"
                )
            )
            val loaded = repo.findById("win-m-1")
            assertEquals("测试电影", loaded?.title)
            driver.close()
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `desktop secret store reads writes and removes secrets`() = runTest {
        val tempDir = Files.createTempDirectory("filmly_desktop_secret").toFile()
        try {
            val store = DesktopSecretStore(
                storeFile = File(tempDir, "secrets.json"),
                isWindowsOverride = false
            )
            assertNull(store.getSecret("tmdb"))
            store.setSecret("tmdb", "abc-secret-key")
            assertEquals("abc-secret-key", store.getSecret("tmdb"))
            store.removeSecret("tmdb")
            assertNull(store.getSecret("tmdb"))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `desktop billing gateway uses free edition unlocked defaults`() = runTest {
        val gateway = DesktopBillingGateway(freeEditionUnlocked = true)
        assertTrue(gateway.isAvailable())
        assertEquals(BillingEntitlementQuery.Purchased, gateway.queryEntitlement(ProProductConstants.LIFETIME_PRODUCT_ID))
        assertEquals("免费开放", gateway.fetchPriceLabel(ProProductConstants.LIFETIME_PRODUCT_ID))
        assertTrue(gateway.restorePurchases(ProProductConstants.LIFETIME_PRODUCT_ID))
        val outcome = gateway.purchaseLifetime(ProProductConstants.LIFETIME_PRODUCT_ID)
        assertTrue(outcome is BillingPurchaseOutcome.Success)
    }

    @Test
    fun `libvlc jna player degrades gracefully when native library is absent`() = runTest {
        val emptyDir = Files.createTempDirectory("filmly_no_vlc").toFile()
        try {
            val probe = LibVlcLibraryDiscovery.probe(
                osName = "Linux",
                env = emptyMap(),
                explicitPath = emptyDir.absolutePath
            )
            // 仅验证探测结构合法；若传入不存在自定义目录且无系统 VLC 时应安全返回 false
            if (!File("/usr/lib/x86_64-linux-gnu/libvlc.so").isFile &&
                !File("/usr/lib64/libvlc.so").isFile &&
                !File("/usr/lib/libvlc.so").isFile
            ) {
                assertFalse(probe.available)
            }

            val player = LibVlcJnaPlayer(explicitLibDir = emptyDir.absolutePath)
            if (!player.availability.available) {
                player.load(PlaybackSourceDescriptor(urlOrPath = "D:\\Movies\\demo.mkv", title = "Demo"))
                val snap = player.snapshotFlow.value
                assertEquals(PlaybackStatus.ERROR, snap.status)
                assertTrue(snap.errorMessage?.isNotBlank() == true)
            }
            player.release()
        } finally {
            emptyDir.deleteRecursively()
        }
    }
}
