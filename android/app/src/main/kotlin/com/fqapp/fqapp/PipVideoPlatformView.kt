package com.fqapp.fqapp

import android.content.Context
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import io.flutter.plugin.platform.PlatformView

/** PlatformView host for the full-page Android player output used by system PiP. */
internal class PipVideoPlatformView(
    context: Context,
    private val playerId: Int,
    private val attachSurface: (Int, Surface) -> Unit,
    private val detachSurface: (Int, Surface) -> Unit,
) : PlatformView {
    private val surfaceView = SurfaceView(context)
    private var surface: Surface? = null

    private val callback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            val current = holder.surface
            surface = current
            attachSurface(playerId, current)
        }

        override fun surfaceChanged(
            holder: SurfaceHolder,
            format: Int,
            width: Int,
            height: Int,
        ) = Unit

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            surface?.let { detachSurface(playerId, it) }
            surface = null
        }
    }

    init {
        surfaceView.holder.addCallback(callback)
    }

    override fun getView(): View = surfaceView

    override fun dispose() {
        surfaceView.holder.removeCallback(callback)
        surface?.let { detachSurface(playerId, it) }
        surface = null
    }
}
