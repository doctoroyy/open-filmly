package com.openfilmly.open_filmly

import androidx.compose.ui.graphics.Color
import com.openfilmly.open_filmly.state.OverlayRoute
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import com.openfilmly.open_filmly.ui.design.FilmlyPalettes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AppThemeAndStateUnitTest {

    @Test
    fun `cinema dark and editorial light tokens use exact custom palette without stock colors`() {
        val dark = FilmlyPalettes.CinemaDark
        assertTrue(dark.isDark)
        assertEquals(Color(0xFF0A0B0E), dark.canvas)
        assertEquals(Color(0xFFE89B3C), dark.accent)

        val light = FilmlyPalettes.EditorialLight
        assertFalse(light.isDark)
        assertEquals(Color(0xFFF5F0E7), light.canvas)
        assertEquals(Color(0xFFC45B33), light.accent)
        assertEquals(Color(0xEB1A1714), light.dockBackground)

        assertEquals(light, FilmlyPalettes.forThemeMode("light"))
        assertEquals(dark, FilmlyPalettes.forThemeMode("dark"))
    }

    @Test
    fun `dock tabs and overlay routes cover all native screens`() {
        assertEquals(
            listOf("home", "sources", "search", "me"),
            FilmlyDockTab.entries.map { it.id }
        )
        assertTrue(OverlayRoute.entries.contains(OverlayRoute.AI_PROVIDER_SETTINGS))
        assertTrue(OverlayRoute.entries.contains(OverlayRoute.AGENT_CHAT))
        assertTrue(OverlayRoute.entries.contains(OverlayRoute.PAYWALL))
        assertTrue(OverlayRoute.entries.contains(OverlayRoute.CONFIG))
    }
}
