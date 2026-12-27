package com.fqapp.fqapp

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.view.MotionEvent
import android.view.View
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
import java.util.concurrent.FutureTask

/** Requires Android's real ViewGroup dispatch and Canvas clipping. */
class ReaderEpubTurnViewTest {
    private fun onMain(test: (Context) -> Unit) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val task = FutureTask { test(instrumentation.targetContext) }
        instrumentation.runOnMainSync(task)
        task.get()
    }

    private fun page(color: Int) =
        Bitmap.createBitmap(200, 200, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }

    private fun layout(frame: ReaderEpubFrame) {
        val size = View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY)
        frame.measure(size, size)
        frame.layout(0, 0, 200, 200)
    }

    @Test fun newGestureReachesContentBeforeAndDuringAnimation() = onMain { context ->
        for (started in listOf(false, true)) {
            val frame = ReaderEpubFrame(context)
            val received = mutableListOf<Int>()
            frame.addView(View(context).apply {
                setOnTouchListener { _, event -> received.add(event.actionMasked); true }
            })
            val turn = ReaderEpubTurnView(context, page(Color.WHITE), 1, "slide", Color.WHITE)
            frame.turn = turn
            layout(frame)
            var completions = 0
            if (started) turn.showTarget(page(Color.BLACK), 300) {
                completions++
                frame.turn = null
            }
            val actions = listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP)
            for (action in actions) {
                val event = MotionEvent.obtain(0, 1, action, 80f, 100f, 0)
                try { frame.dispatchTouchEvent(event) } finally { event.recycle() }
            }
            check(received == actions)
            check(completions == 0 && frame.turn === turn)
            val image = page(Color.RED)
            frame.draw(Canvas(image))
            check(image.getPixel(100, 100) == Color.WHITE)
            turn.expedite()
            check(frame.turn === turn && completions == 0)
            frame.turn = null
        }
    }

    @Test fun switchingDocumentsWhileTheLastFrameIsPendingDetachesTheOldSnapshots() = onMain { context ->
        val frame = ReaderEpubFrame(context)
        frame.addView(View(context).apply { setBackgroundColor(Color.BLUE) })
        val old = ReaderEpubTurnView(context, page(Color.RED), 1, "slide", Color.TRANSPARENT)
        frame.turn = old
        layout(frame)
        var completions = 0
        old.showTarget(page(Color.GREEN), 0) {
            completions++
            frame.turn = null
        }
        val image = page(Color.BLACK)
        frame.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.GREEN)
        check(completions == 0 && frame.turn === old)

        // Supersede the completed draw before the posted removal runs.
        val next = ReaderEpubTurnView(context, page(Color.YELLOW), -1, "slide", Color.TRANSPARENT)
        frame.turn = next
        layout(frame)
        frame.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.YELLOW)
        old.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.YELLOW)
        check(completions == 0 && frame.turn === next)
        frame.turn = null
        frame.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.BLUE)
    }

    @Test fun transparentSnapshotHidesLiveTextUntilRemoval() = onMain { context ->
        val frame = ReaderEpubFrame(context)
        frame.addView(View(context).apply { setBackgroundColor(Color.RED) })
        frame.turn = ReaderEpubTurnView(context, page(Color.TRANSPARENT), 1, "slide", Color.TRANSPARENT)
        layout(frame)
        val paper = page(Color.BLUE)
        frame.draw(Canvas(paper))
        check(paper.getPixel(50, 50) == Color.BLUE)
        frame.turn = null
        frame.draw(Canvas(paper))
        check(paper.getPixel(50, 50) == Color.RED)
    }

    @Test fun coverAndCurlDoNotShowTheLowerPageThroughTheUpperPage() = onMain { context ->
        for (style in listOf("cover", "curl")) for (direction in listOf(-1, 1)) {
            val reverseCover = style == "cover" && direction < 0
            val clear = page(Color.TRANSPARENT)
            val text = page(Color.GREEN)
            val turn = ReaderEpubTurnView(context, if (reverseCover) text else clear,
                direction, style, Color.TRANSPARENT)
            turn.layout(0, 0, 200, 200)
            val paper = page(Color.BLUE)
            turn.drawFrame(Canvas(paper), if (reverseCover) clear else text, .5f)
            val upper = if (style == "curl" && direction < 0) 160 else 40
            check(Color.green(paper.getPixel(upper, 100)) == 0)
            check(Color.green(paper.getPixel(200 - upper, 100)) > 0)
        }
    }
}
