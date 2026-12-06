package com.fqapp.fqapp

import android.util.Log
import android.view.Surface
import androidx.media3.common.Player
import io.flutter.view.TextureRegistry
import java.util.Collections
import java.util.IdentityHashMap

/**
 * Owns the decoder and its Flutter-managed output surface on the platform thread.
 *
 * Two surface moves share this class and must not step on each other:
 *
 * - [swapped] — the software-decoder path from #2: decoder output moves once
 *   from the ImageReader producer to a legacy SurfaceTexture entry so the
 *   decoder's crop rect applies instead of drawing stride padding as a green
 *   bar.
 * - [floating] — the #24 background floating window: the decoder temporarily
 *   renders to the overlay's SurfaceView and comes back to whichever Flutter
 *   surface is current when playback returns.
 */
internal class NativeVideoOutput @JvmOverloads constructor(
    private val player: Player,
    private val producer: TextureRegistry.SurfaceProducer,
    private val surfaceEventSink: ((Map<String, Any>) -> Unit)? = null
) : TextureRegistry.SurfaceProducer.Callback {
    private var released = false
    private var needsSurface = true
    private var surfaceTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var surfaceTextureSurface: Surface? = null
    private var producerSurface: Surface? = null
    private var swapped = false
    private var pictureInPictureSurface: Surface? = null
    // Producer callbacks may advance the output generation while this holder
    // remains alive. Its destroy must still match the latest holder attachment.
    private var pictureInPictureGeneration = -1L
    private var floatingSurface: Surface? = null
    private var boundSurface: Surface? = null
    var surfaceGeneration = 0L
        private set
    private val activeSurfaces: MutableSet<Surface> =
        Collections.newSetFromMap(IdentityHashMap<Surface, Boolean>())

    /**
     * True while the decoder renders to the floating overlay instead of the
     * Flutter texture. While floating, producer callbacks must not clear the
     * overlay surface; they only record that the Flutter surface needs a
     * rebind when playback returns.
     */
    private var floating = false

    val textureId: Long
        get() = surfaceTextureEntry?.id() ?: producer.id()

    fun attach() {
        if (released || swapped) return
        producer.setCallback(this)
        onSurfaceAvailable()
    }

    override fun onSurfaceAvailable() {
        if (released || swapped) return
        if (floating || pictureInPictureSurface != null) {
            needsSurface = false
            return
        }
        if (!needsSurface) return
        surfaceGeneration++
        // A restored producer may return a different Surface. Never keep the
        // Surface returned before cleanup or bind it back to the decoder.
        val surface = producer.surface
        producerSurface = surface
        reportSurfaceCreated(surface, "producer_surface_available")
        needsSurface = !bindPlayerSurface(surface, "producer_surface_available")
    }

    override fun onSurfaceCleanup() {
        // Producer callbacks no longer own the replacement SurfaceTexture.
        if (released || swapped) return
        needsSurface = true
        // While floating the overlay owns the surface; only remember that the
        // Flutter side will need a rebind later.
        surfaceGeneration++
        if (boundSurface != null && boundSurface === producerSurface) {
            unbindPlayerSurface("producer_surface_cleanup")
        }
        producerSurface?.let {
            reportSurfaceDestroyed(it, "producer_surface_cleanup")
        }
        producerSurface = null
    }

    /** Bind the decoder to the full-page PlatformView SurfaceView. */
    fun attachPictureInPictureSurface(surface: Surface): Long {
        if (released) return -1L
        surfaceGeneration++
        if (!surface.isValid) {
            reportSurface("discarded", "invalid_picture_in_picture_surface", surface)
            return -1L
        }
        val previous = pictureInPictureSurface
        pictureInPictureSurface = surface
        pictureInPictureGeneration = surfaceGeneration
        reportSurfaceCreated(surface, "picture_in_picture_surface_attached")
        if (!floating) {
            val bound = bindPlayerSurface(
                surface,
                "picture_in_picture_surface_attached"
            )
            if (!bound) {
                pictureInPictureSurface = null
                pictureInPictureGeneration = -1L
                reportSurfaceDestroyed(surface, "invalid_picture_in_picture_surface")
                attachFlutterSurface()
            }
        }
        if (previous != null && previous !== surface) {
            if (boundSurface === previous) {
                unbindPlayerSurface("picture_in_picture_surface_replaced")
            }
            reportSurfaceDestroyed(previous, "picture_in_picture_surface_replaced")
        }
        return pictureInPictureGeneration
    }

    /** Restore the Flutter output only when this exact SurfaceView is detached. */
    @JvmOverloads
    fun detachPictureInPictureSurface(
        surface: Surface,
        generation: Long = pictureInPictureGeneration,
        reason: String = "picture_in_picture_surface_detached",
    ) {
        reportSurface("callback_start", reason, surface, generation)
        try {
            if (released || pictureInPictureSurface !== surface ||
                pictureInPictureGeneration != generation
            ) {
                reportSurface("discarded", "stale_picture_in_picture_detach", surface, generation)
                return
            }
            surfaceGeneration++
            pictureInPictureSurface = null
            pictureInPictureGeneration = -1L
            // A dying Surface may already be invalid. Its detach must still
            // reach ExoPlayer and finish the renderer-message barrier.
            if (!floating) attachFlutterSurface()
            if (boundSurface === surface) unbindPlayerSurface(reason)
            reportSurfaceDestroyed(surface, "picture_in_picture_surface_detached")
            reportSurface("handoff_complete", reason, surface, generation)
        } finally {
            reportSurface("callback_return", reason, surface, generation)
        }
    }

    fun isSurfaceGenerationCurrent(generation: Long, reason: String): Boolean {
        if (!released && generation == surfaceGeneration) return true
        reportSurface("discarded", reason, boundSurface, generation)
        return false
    }

    /** Detach the Flutter texture so the decoder can render to the floating overlay. */
    fun detachForFloating() {
        if (released) return
        surfaceGeneration++
        floating = true
        unbindPlayerSurface("floating_surface_detach")
    }

    /** Bind the decoder to the floating overlay's surface. */
    fun attachFloating(surface: Surface) {
        if (released) return
        surfaceGeneration++
        if (!surface.isValid) {
            reportSurface("discarded", "invalid_floating_surface", surface)
            return
        }
        val previous = floatingSurface
        floatingSurface = surface
        reportSurfaceCreated(surface, "floating_surface_attached")
        bindPlayerSurface(surface, "floating_surface_attached")
        if (previous != null && previous !== surface) {
            if (boundSurface === previous) {
                unbindPlayerSurface("floating_surface_replaced")
            }
            reportSurfaceDestroyed(previous, "floating_surface_replaced")
        }
    }

    /**
     * Return the decoder to the Flutter texture. If the Flutter surface was
     * cleaned up while floating, [needsSurface] stays true and the next
     * [onSurfaceAvailable] rebinds it; otherwise rebind immediately.
     */
    @JvmOverloads
    fun restoreFromFloating(
        reason: String = "floating_surface_restored",
        floatingSurfaceDestroyed: Boolean = false
    ) {
        if (released) return
        surfaceGeneration++
        floating = false
        unbindPlayerSurface(reason)
        val previousFloatingSurface = floatingSurface
        floatingSurface = null
        if (floatingSurfaceDestroyed) {
            previousFloatingSurface?.let { reportSurfaceDestroyed(it, reason) }
        }
        // After a #2 swap the current Flutter surface is the SurfaceTexture
        // entry, not the producer.
        if (pictureInPictureSurface != null) {
            bindPlayerSurface(
                pictureInPictureSurface!!,
                reason
            )
            return
        }
        if (needsSurface) return
        if (swapped) {
            surfaceTextureSurface?.let {
                bindPlayerSurface(it, reason)
            }
        } else {
            attachFlutterSurface()
        }
    }

    private fun attachFlutterSurface() {
        if (released || floating || pictureInPictureSurface != null) return
        if (needsSurface) {
            unbindPlayerSurface("flutter_surface_not_ready")
            return
        }
        if (swapped) {
            val surface = surfaceTextureSurface
            if (surface == null) {
                unbindPlayerSurface("flutter_surface_not_ready")
            } else {
                bindPlayerSurface(surface, "flutter_surface_attached")
            }
        } else {
            val surface = producerSurface ?: producer.surface.also {
                producerSurface = it
                reportSurfaceCreated(it, "flutter_surface_attached")
            }
            needsSurface = !bindPlayerSurface(surface, "flutter_surface_attached")
        }
    }

    /**
     * Moves decoder output from the ImageReader producer to a legacy
     * SurfaceTexture entry. Only the SurfaceTexture path applies the decoder
     * crop rect: the ImageReader producer draws the whole allocation,
     * including stride padding, as a green bar on software decoders (#2).
     * Returns the new texture id, or null when already swapped. The caller
     * must forward the id to Dart so it rebuilds its Texture widget.
     * The old producer is released only after the player has moved to the
     * new surface, so the decoder never writes to a released surface. When
     * creation of the new surface fails, the old output stays untouched.
     */
    fun swapToSurfaceTexture(
        textureRegistry: TextureRegistry
    ): Long? {
        if (released || swapped) return null
        surfaceGeneration++
        val entry = textureRegistry.createSurfaceTexture()
        val surface = Surface(entry.surfaceTexture())
        reportSurfaceCreated(surface, "software_surface_texture_swap")
        try {
            check(surface.isValid) { "Replacement SurfaceTexture is not valid" }
            if (!floating && pictureInPictureSurface == null) {
                bindPlayerSurface(
                    surface,
                    "software_surface_texture_swap"
                )
            }
        } catch (error: Throwable) {
            try {
                surface.release()
            } catch (_: Throwable) {
            }
            try {
                entry.release()
            } catch (_: Throwable) {
            }
            reportSurfaceDestroyed(surface, "software_surface_texture_swap_failed")
            throw error
        }
        // Publish the replacement before releasing the old producer: cleanup
        // may run synchronously even if removing its callback fails.
        surfaceTextureEntry = entry
        surfaceTextureSurface = surface
        swapped = true
        needsSurface = false
        try {
            producer.setCallback(null)
        } catch (_: Throwable) {
        }
        try {
            producer.release()
        } catch (_: Throwable) {
        }
        producerSurface?.let {
            reportSurfaceDestroyed(it, "software_surface_texture_swap")
        }
        producerSurface = null
        return entry.id()
    }

    fun rotationCorrection(formatRotationDegrees: Int): Int =
        if (pictureInPictureSurface != null &&
            formatRotationDegrees in listOf(90, 180, 270)
        ) formatRotationDegrees
        else if (swapped) 0
        else if (!producer.handlesCropAndRotation() &&
            formatRotationDegrees in listOf(90, 180, 270)
        ) formatRotationDegrees else 0

    /** 诊断用：producer 是否已代劳裁剪与旋转（决定上面那条分支）。 */
    fun handlesCropAndRotation(): Boolean =
        if (pictureInPictureSurface != null) false
        else swapped || producer.handlesCropAndRotation()

    @JvmOverloads
    fun release(reason: String = "player_dispose") {
        if (released) return
        surfaceGeneration++
        released = true
        var playerReleaseError: Throwable? = null
        try {
            if (!swapped) producer.setCallback(null)
        } finally {
            // The decoder must stop writing before Flutter releases the
            // surface. The producer owns Surface.release(), including cleanup.
            try {
                player.release()
            } catch (error: Throwable) {
                playerReleaseError = error
            } finally {
                markPlayerSurfaceUnbound(reason)
                if (swapped) {
                    try {
                        surfaceTextureSurface?.release()
                    } finally {
                        surfaceTextureEntry?.release()
                    }
                    surfaceTextureSurface?.let {
                        reportSurfaceDestroyed(it, reason)
                    }
                } else {
                    producer.release()
                    producerSurface?.let {
                        reportSurfaceDestroyed(it, reason)
                    }
                }
                producerSurface = null
            }
        }
        playerReleaseError?.let { throw it }
    }

    private fun bindPlayerSurface(surface: Surface, reason: String): Boolean {
        if (!surface.isValid) {
            reportSurface("discarded", "invalid_surface_$reason", surface)
            unbindPlayerSurface("invalid_surface_$reason")
            return false
        }
        val previous = boundSurface
        player.setVideoSurface(surface)
        reportSurface("switch_complete", reason, surface)
        if (previous != null && previous !== surface) {
            reportSurface("unbound", reason, previous)
        }
        if (boundSurface !== surface) {
            boundSurface = surface
            reportSurface("bound", reason, surface)
        }
        return true
    }

    private fun unbindPlayerSurface(reason: String) {
        val surface = boundSurface ?: return
        player.clearVideoSurface()
        boundSurface = null
        reportSurface("clear_complete", reason, surface)
        reportSurface("unbound", reason, surface)
    }

    private fun markPlayerSurfaceUnbound(reason: String) {
        val surface = boundSurface ?: return
        boundSurface = null
        reportSurface("unbound", reason, surface)
    }

    private fun reportSurfaceCreated(surface: Surface, reason: String) {
        if (!activeSurfaces.add(surface)) return
        reportSurface("created", reason, surface)
    }

    private fun reportSurfaceDestroyed(surface: Surface, reason: String) {
        if (!activeSurfaces.remove(surface)) return
        reportSurface("destroyed", reason, surface)
    }

    private fun reportSurface(
        phase: String,
        reason: String,
        surface: Surface?,
        requestedGeneration: Long = surfaceGeneration,
    ) {
        val sink = surfaceEventSink ?: return
        val value = mapOf(
            "phase" to phase,
            "reason" to reason,
            "surfaceId" to (surface?.let { System.identityHashCode(it).toString() } ?: "none"),
            "generation" to surfaceGeneration,
            "requestedGeneration" to requestedGeneration,
            "nativeTimestampMs" to System.currentTimeMillis(),
            "elapsedRealtimeMs" to nativeElapsedRealtimeMs(),
        )
        try {
            sink(value)
        } catch (error: Throwable) {
            Log.w(PLAYER_LOG_TAG, "surface diagnostic delivery failed: ${error.javaClass.simpleName}")
        }
    }
}
