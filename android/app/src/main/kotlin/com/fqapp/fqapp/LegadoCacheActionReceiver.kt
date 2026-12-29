package com.fqapp.fqapp

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Paused controls must work without starting a dataSync service. */
class LegadoCacheActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        LegadoCacheService.action(context, intent.action, intent.data?.schemeSpecificPart)
    }
}
