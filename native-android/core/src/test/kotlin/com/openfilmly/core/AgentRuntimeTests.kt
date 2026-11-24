package com.openfilmly.core

import com.openfilmly.core.agent.AgentLoop
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaAgentRunStatus
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentRuntimeTests {

    @Test
    fun `agent handles slash commands and executes preview apply rollback with snapshot`() = runTest {
        val mainDb = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(mainDb)
        val intelDb = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        val intelStore = IntelligenceStore(intelDb)

        val dirtyMedia = Media(
            id = "m-dirty",
            title = "奥本海默.2023.2160p.WEB-DL.H265",
            year = "2023",
            type = MediaType.MOVIE,
            path = "/movies/Oppenheimer.mkv",
            rating = "8.8"
        )
        mediaRepo.upsert(dirtyMedia)

        val agent = AgentLoop(mediaRepo, intelStore)
        val convId = "conv-main"

        val auditTurn = agent.sendMessage(convId, "/audit")
        assertTrue(auditTurn.assistantMessage.toolTraces.any { it.toolName == "library_audit" })
        assertTrue(auditTurn.assistantMessage.items.isNotEmpty())

        val cleanTurn = agent.sendMessage(convId, "/clean")
        val proposedRun = cleanTurn.proposedOrAppliedRun
        assertNotNull(proposedRun)
        assertEquals(MediaAgentRunStatus.AWAITING_APPROVAL, proposedRun?.status)
        assertEquals("奥本海默.2023.2160p.WEB-DL.H265", mediaRepo.findById("m-dirty")?.title)

        val appliedRun = agent.confirmAndApplyRun(convId, proposedRun!!.id)
        assertEquals(MediaAgentRunStatus.COMPLETED, appliedRun.status)
        assertEquals("奥本海默", mediaRepo.findById("m-dirty")?.title)

        val rolledBack = agent.rollbackRun(convId, proposedRun.id)
        assertEquals(MediaAgentRunStatus.ROLLED_BACK, rolledBack.status)
        assertEquals("奥本海默.2023.2160p.WEB-DL.H265", mediaRepo.findById("m-dirty")?.title)

        val history = intelStore.listConversationMessages(convId)
        assertTrue(history.size >= 6)

        mainDb.driver.close()
        intelDb.driver.close()
    }
}
