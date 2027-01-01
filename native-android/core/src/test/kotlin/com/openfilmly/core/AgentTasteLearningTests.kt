package com.openfilmly.core

import com.openfilmly.core.agent.AgentModelGateway
import com.openfilmly.core.agent.AgentModelRequest
import com.openfilmly.core.agent.AgentModelResponse
import com.openfilmly.core.agent.AgentModelRole
import com.openfilmly.core.agent.AgentModelToolCall
import com.openfilmly.core.agent.AgentTasteLearning
import com.openfilmly.core.database.AgentConversationStore
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentTasteLearningTests {
    private val prompt = "我一直喜欢太空探险"
    private val positive = """{"scope":"self","evidence":"一直喜欢太空探险","likes":["科幻"],"dislikes":[]}"""
    private val negative = """{"scope":"self","evidence":"不再喜欢太空探险","likes":[],"dislikes":["科幻"]}"""
    private val now = 1_800_000_000_000L

    private class Classifier(val reply: suspend () -> AgentModelResponse) : AgentModelGateway {
        override val providerId = "test"
        override val modelName = "classifier"
        val requests = mutableListOf<AgentModelRequest>()

        override suspend fun complete(request: AgentModelRequest): AgentModelResponse {
            requests += request
            return reply()
        }
    }

    private inner class Fixture(val db: IntelligenceDatabase) {
        val history = AgentConversationStore(db)
        val learning = AgentTasteLearning(db)
        val classifier = Classifier { AgentModelResponse(positive) }

        suspend fun source(
            id: String,
            conversation: String = "first",
            text: String = prompt,
            role: AgentConversationRole = AgentConversationRole.USER,
            status: AgentConversationMessageStatus = AgentConversationMessageStatus.COMPLETED,
            created: Long = now,
        ) {
            history.create(conversation, "Conversation $conversation")
            history.appendMessage(conversation, id, role, text, status = status, createdAtEpochMs = created)
        }

        suspend fun learn(id: String, text: String = prompt, model: Classifier = classifier) {
            learning.learn(model, text, id, requireNotNull(learning.revision())) { false }
        }

        suspend fun count() = db.driver.query("SELECT COUNT(*) AS n FROM agent_taste_observations").single().requiredInt("n")
    }

    private fun withLearning(test: suspend Fixture.() -> Unit) = runBlocking {
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            Fixture(db).test()
        } finally {
            db.driver.close()
        }
    }

    @Test
    fun classificationRequiresExactCompletedUserMessageAndOnlyReceivesThatTurn() = withLearning {
        source("old", text = "不可外传的上一轮")
        source("valid")
        source("assistant", role = AgentConversationRole.ASSISTANT)
        source("cancelled", status = AgentConversationMessageStatus.CANCELLED)
        for (id in listOf("missing", "old", "assistant", "cancelled")) learn(id)
        learn("valid", "$prompt！")
        assertTrue(classifier.requests.isEmpty())
        learn("valid")
        val request = classifier.requests.single()
        assertEquals(listOf(AgentModelRole.SYSTEM, AgentModelRole.USER), request.messages.map { it.role })
        assertEquals(prompt, request.messages.last().text)
        assertTrue(request.messages.none { "不可外传" in it.text })
        assertTrue(request.tools.isEmpty())
        assertEquals(1, count())
    }

    @Test
    fun sensitivePromptsAndCancelledTurnsNeverReachClassifier() = withLearning {
        val inputs = listOf("smb://private/file", "C:\\private", "name@example.org", "password=private", "api_key:private", "x".repeat(513))
        for ((i, text) in inputs.withIndex()) {
            source("s$i", text = text)
            learn("s$i", text)
        }
        source("cancel")
        learning.learn(classifier, prompt, "cancel", requireNotNull(learning.revision())) { true }
        assertTrue(classifier.requests.isEmpty())
        assertEquals(0, count())
    }

    @Test
    fun rejectsMissingOrInventedEvidenceOtherPeopleAndUntrustedLabels() = withLearning {
        val invalid = listOf(
            """{"scope":"self","likes":["科幻"],"dislikes":[]}""",
            positive.replace("一直喜欢太空探险", "编造的因果"),
            positive.replace("self", "other"),
            positive.replace("self", "none"),
            positive.replace("科幻", "未知类型"),
            positive.replace("[]", """["科幻"]"""),
            positive.replace("[]", """["喜剧","恐怖","悬疑"]"""),
        )
        source("user")
        for (answer in invalid) learn("user", model = Classifier { AgentModelResponse(answer) })
        val other = "我朋友一直喜欢太空探险"
        source("friend", text = other)
        learn("friend", other, Classifier { AgentModelResponse("""{"scope":"none"}""") })
        learn("user", model = Classifier {
            AgentModelResponse(positive, listOf(AgentModelToolCall("1", "remember_preference", "{}")))
        })
        assertEquals(0, count())
    }

    @Test
    fun onlyIndependentConversationsCountAndDeletingOrTruncatingSourcesWithdrawsEvidence() = withLearning {
        source("one")
        learn("one")
        assertTrue(learning.scores(now).isEmpty())
        source("repeat")
        learn("repeat")
        learn("repeat")
        assertTrue(learning.scores(now).isEmpty())
        source("two", "second")
        learn("two")
        assertEquals(3.0, AgentTasteLearning(db).scores(now).getValue("科幻"), 0.001)
        history.truncateFrom("second", "two")
        assertTrue(learning.scores(now).isEmpty())
        source("three", "third")
        learn("three")
        assertTrue(learning.scores(now).getValue("科幻") > 0)
        history.deleteById("first")
        assertTrue(AgentTasteLearning(db).scores(now).isEmpty())
    }

    @Test
    fun aNewContradictionImmediatelySuspendsEvenAStrongPrior() = withLearning {
        repeat(4) { index ->
            val id = "like$index"
            source(id, id, created = now - 86_400_000L)
            learn(id)
        }
        assertEquals(4.0, learning.scores(now).getValue("科幻"), 0.001)
        val text = "我已经不再喜欢太空探险"
        val changed = Classifier { AgentModelResponse(negative) }
        source("changed", "new", text)
        learn("changed", text, changed)
        assertTrue(learning.scores(now).isEmpty())
        repeat(4) { index ->
            val id = "dislike$index"
            source(id, "like$index", text)
            learn(id, text, changed)
        }
        assertEquals(-4.0, learning.scores(now).getValue("科幻"), 0.001)
    }

    @Test
    fun rechecksSourceContentBeforeSavingClassifierResponse() = withLearning {
        source("edit")
        val model = Classifier {
            db.driver.execute("UPDATE agent_conversation_messages SET content='修改后的原文' WHERE id='edit'")
            AgentModelResponse(positive)
        }
        learn("edit", model = model)
        assertEquals(1, model.requests.size)
        assertEquals(0, count())
    }

    @Test
    fun clearOrPauseAndResumeInvalidatesInflightResponsesAndOldRevisions() = withLearning {
        for (action in listOf("off", "clear")) {
            source("first-$action")
            source("second-$action", "second")
            learn("first-$action")
            learn("second-$action")
            assertTrue(learning.scores(now).isNotEmpty())
            val version = requireNotNull(learning.revision())
            val pending = "inflight-$action"
            source(pending, "pending")
            val entered = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val slow = Classifier {
                entered.complete(Unit)
                release.await()
                AgentModelResponse(positive)
            }
            coroutineScope {
                val worker = async { learning.learn(slow, prompt, pending, version) { false } }
                try {
                    withTimeout(10_000) { entered.await() }
                    val control = AgentTasteLearning(db)
                    control.control(action)
                    assertTrue(learning.scores(now).isEmpty())
                    if (action == "off") {
                        assertNull(learning.revision())
                        control.control("on")
                        assertTrue(learning.scores(now).isNotEmpty())
                    }
                    assertTrue(requireNotNull(learning.revision()) > version)
                } finally {
                    release.complete(Unit)
                }
                worker.await()
            }
            learning.learn(slow, prompt, pending, version) { false }
            assertEquals(1, slow.requests.size)
            assertEquals(if (action == "off") 2 else 0, count())
            learning.control("clear")
        }
    }

    @Test
    fun sceneProjectionIsLocalRequiresIndependentSupportAndCanBeWithdrawn() = withLearning {
        val scene = "宇航员驾驶飞船前往遥远星系探索未知文明"
        val model = Classifier { AgentModelResponse(positive.dropLast(1) + ""","positiveScene":"$scene"}""") }
        source("a")
        learn("a", model = model)
        source("b")
        learn("b", model = model)
        assertEquals(0.0, learning.scenes(now).score(scene), 0.001)
        source("c", "other")
        learn("c", model = model)
        val near = "飞船驶入星系，在未知行星寻找文明遗迹"
        assertTrue(learning.scenes(now).score(near) > 0)
        assertEquals(0.0, learning.scenes(now).score("画家追忆故乡的童年时光"), 0.001)
        assertTrue(db.driver.query("SELECT terms FROM agent_taste_scenes").all {
            it.requiredString("terms").all { c -> c.isDigit() || c == '-' || c == ',' }
        })
        history.deleteById("other")
        assertEquals(0.0, learning.scenes(now).score(near), 0.001)
        learning.control("clear")
        assertTrue(!learning.scenes(now).available)
    }

    @Test
    fun contradictoryLabelsSuspendInsteadOfReinforcingAndDeletionRestoresPrior() = withLearning {
        val scene = "探险队登上陌生行星寻找智慧生命"
        val prior = Classifier { AgentModelResponse(positive.dropLast(1) + ""","positiveScene":"$scene"}""") }
        for (id in listOf("a", "b")) {
            source(id, id)
            learn(id, model = prior)
        }
        val conflict = Classifier { AgentModelResponse(positive.replace("[]", """["科幻"]""")) }
        source("c", "c", created = now + 1)
        learn("c", model = conflict)
        assertTrue(learning.scores(now).isEmpty())
        assertEquals(0.0, learning.scenes(now).score(scene), 0.001)
        history.deleteById("c")
        assertTrue(learning.scenes(now).score(scene) > 0)
        assertTrue(learning.scores(now).getValue("科幻") > 0)
    }
}
