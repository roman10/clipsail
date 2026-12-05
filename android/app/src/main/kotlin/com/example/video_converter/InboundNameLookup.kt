package com.example.video_converter

import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Best-effort metadata only. A stuck provider must not occupy the import worker,
 * block the UI (including CancellationSignal.cancel), or grow a task backlog.
 * start/cancel and dispatched callbacks belong to the UI thread.
 */
internal class InboundNameLookup(
    private val query: (() -> Boolean) -> List<String?>,
    private val cancelQuery: () -> Unit,
    private val dispatch: (() -> Unit) -> Unit,
    private val deadline: (() -> Unit) -> (() -> Unit),
    private val complete: (List<String?>) -> Unit,
    private val worker: Executor = readers,
    private val canceler: Executor = cancellations,
) {
    companion object {
        internal fun boundedExecutor(name: String) = ThreadPoolExecutor(
            0, 2, 30, TimeUnit.SECONDS, SynchronousQueue<Runnable>(),
            { task -> Thread(task, name).apply { isDaemon = true } },
            ThreadPoolExecutor.AbortPolicy(),
        )
        private val readers = boundedExecutor("clipsail-inbound-names")
        private val cancellations = boundedExecutor("clipsail-inbound-name-cancel")
    }

    private val finished = AtomicBoolean(false)
    private var cancelDeadline: (() -> Unit)? = null

    fun start() {
        cancelDeadline = deadline {
            if (finish(emptyList())) cancelProvider()
        }
        try {
            worker.execute {
                val names = try {
                    if (finished.get()) emptyList() else query { finished.get() }
                } catch (_: Exception) { emptyList() }
                dispatch { finish(names) }
            }
        } catch (_: RejectedExecutionException) {
            finish(emptyList()) // Saturated providers: keep numbered labels.
        }
    }

    private fun finish(names: List<String?>): Boolean {
        if (!finished.compareAndSet(false, true)) return false
        cancelDeadline?.invoke()
        cancelDeadline = null
        complete(names)
        return true
    }

    fun cancel() {
        if (!finished.compareAndSet(false, true)) return
        cancelDeadline?.invoke()
        cancelDeadline = null
        cancelProvider()
    }

    private fun cancelProvider() {
        try {
            canceler.execute { try { cancelQuery() } catch (_: Exception) {} }
        } catch (_: RejectedExecutionException) {
            // An uncooperative cancellation must not create threads or block UI.
        }
    }
}
