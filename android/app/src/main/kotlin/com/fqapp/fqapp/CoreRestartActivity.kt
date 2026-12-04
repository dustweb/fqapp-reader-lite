package com.fqapp.fqapp

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.Process

/** Keeps a foreground task alive while the native core's process is replaced. */
class CoreRestartActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var restarting = false

    override fun onResume() {
        super.onResume()
        if (restarting) return

        val mainPid = intent.getIntExtra(EXTRA_MAIN_PID, -1)
        if (mainPid <= 0 || mainPid == Process.myPid()) {
            finishAndRemoveTask()
            return
        }
        restarting = true
        handler.postDelayed(
            {
                Process.killProcess(mainPid)
                // Give Android time to observe process death before resolving MainActivity.
                handler.postDelayed(
                    {
                        startActivity(
                            Intent(this, MainActivity::class.java).apply {
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK
                            },
                        )
                        finishAndRemoveTask()
                        Process.killProcess(Process.myPid())
                    },
                    HANDOFF_DELAY_MILLIS,
                )
            },
            HANDOFF_DELAY_MILLIS,
        )
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    companion object {
        const val EXTRA_MAIN_PID = "fqapp.core_restart.main_pid"
        private const val HANDOFF_DELAY_MILLIS = 300L
    }
}
