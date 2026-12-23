package com.fqapp.fqapp;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockConstruction;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.support.v4.media.session.PlaybackStateCompat;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.platform.PlatformViewRegistry;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.view.TextureRegistry;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.junit.Test;
import org.mockito.MockedConstruction;
import org.mockito.MockedStatic;

public class NativePlayerPluginTest {
    @Test
    public void aiProgressOnlyPromotesOngoingMeasuredWork() {
        Map<String, Object> args = new java.util.HashMap<>();
        args.put("title", "AI");
        args.put("text", "Checking");
        args.put("live", true);
        assertEquals(null, AiTaskProgress.Companion.parse(args));
        args.put("leaseId", "lease");
        assertEquals(false, AiTaskProgress.Companion.parse(args).getLive());
        args.put("total", 4);
        args.put("completed", 1);
        AiTaskProgress task = AiTaskProgress.Companion.parse(args);
        assertEquals(true, task.getLive());
        assertEquals(25, task.getPercent());
        args.put("finished", true);
        assertEquals(false, AiTaskProgress.Companion.parse(args).getLive());
        args.put("completed", 12);
        assertEquals(4, AiTaskProgress.Companion.parse(args).getCompleted());
    }

    @Test
    public void bufferingOffersPauseWithoutAdvancingTheClock() {
        ListenProgress stalled = new ListenProgress(15_000, 60_000, 2f, false, 0, true);
        assertEquals(PlaybackStateCompat.STATE_BUFFERING, stalled.getPlaybackState());
        assertEquals(true, stalled.getPlayWhenReady());
        assertEquals(15_000, stalled.positionAt(20_000));
        ListenProgress paused = new ListenProgress(15_000, 60_000, 2f, true, 0, false);
        assertEquals(PlaybackStateCompat.STATE_PAUSED, paused.getPlaybackState());
        assertEquals(false, paused.getPlayWhenReady());
        assertEquals(15_000, paused.positionAt(20_000));
    }

    @Test
    public void listeningProgressUsesPlaybackSpeedAndStopsAtChapterEnd() {
        ListenProgress playing = new ListenProgress(60_000, 300_000, 2f, true, 1_000);
        assertEquals(Integer.valueOf(20), playing.percentAt(1_000));
        assertEquals(2, playing.remainingMinutesAt(1_000));
        assertEquals(Integer.valueOf(60), playing.percentAt(61_000));
        assertEquals(1, playing.remainingMinutesAt(61_000));
        assertEquals(Integer.valueOf(100), playing.percentAt(151_000));
        assertEquals(0, playing.remainingMinutesAt(151_000));
    }

    @Test
    public void notificationWakesForPercentOrMinuteOnlyDuringPlayback() {
        ListenProgress clip = new ListenProgress(0, 120_000, 1f, true, 300);
        assertEquals(Long.valueOf(1200), clip.nextUpdateDelayMs(300));
        assertEquals(Long.valueOf(1000), clip.nextUpdateDelayMs(1200));
        assertNull(clip.nextUpdateDelayMs(120_300));
        ListenProgress chapter = new ListenProgress(0, 6_010_000, 2f, true, 0);
        assertEquals(Long.valueOf(5000), chapter.nextUpdateDelayMs(0));
        assertEquals(Long.valueOf(25050), chapter.nextUpdateDelayMs(5000));
        assertNull(new ListenProgress(0, 0, 1f, true, 0).nextUpdateDelayMs(0));
        assertNull(new ListenProgress(0, 5000, 1f, false, 0).nextUpdateDelayMs(0));
        assertNull(new ListenProgress(0, 5000, 1f, false, 0, true).nextUpdateDelayMs(0));
    }

    @Test
    public void pausedAndUnknownLengthMediaDoNotAdvance() {
        ListenProgress paused = new ListenProgress(12_000, 60_000, 0.5f, false, 200);
        assertEquals(Integer.valueOf(20), paused.percentAt(100_000));
        assertEquals(2, paused.remainingMinutesAt(100_000));
        ListenProgress unknown = new ListenProgress(0, 0, Float.NaN, true, 0);
        assertNull(unknown.percentAt(100_000));
        assertEquals(1f, unknown.getSpeed(), 0f);
    }

    @Test
    public void cancelledCreationCannotAllocateAfterAllDelayedCallbacksExpire() {
        List<Runnable> queued = new ArrayList<>();
        List<Runnable> delayed = new ArrayList<>();
        try (MockedStatic<Looper> loopers = mockStatic(Looper.class);
             MockedConstruction<Handler> handlers = mockConstruction(Handler.class, (handler, ignored) -> {
                 when(handler.post(any(Runnable.class))).thenAnswer(call -> {
                     queued.add(call.getArgument(0));
                     return true;
                 });
                 when(handler.postDelayed(any(Runnable.class), anyLong())).thenAnswer(call -> {
                     delayed.add(call.getArgument(0));
                     return true;
                 });
             })) {
            loopers.when(Looper::getMainLooper).thenReturn(mock(Looper.class));
            FlutterPlugin.FlutterPluginBinding binding = mock(FlutterPlugin.FlutterPluginBinding.class);
            TextureRegistry textures = mock(TextureRegistry.class);
            PlatformViewRegistry platformViews = mock(PlatformViewRegistry.class);
            when(binding.getBinaryMessenger()).thenReturn(mock(BinaryMessenger.class));
            when(binding.getPlatformViewRegistry()).thenReturn(platformViews);
            when(binding.getTextureRegistry()).thenReturn(textures);
            when(binding.getApplicationContext()).thenReturn(mock(Context.class));
            NativePlayerPlugin plugin = new NativePlayerPlugin();
            plugin.onAttachedToEngine(binding);
            try {
                MethodChannel.Result created = mock(MethodChannel.Result.class);
                plugin.onMethodCall(new MethodCall("create", Map.of(
                        "cdnUrl", "https://example.invalid/video.mp4", "keyHex", "")), created);
                verify(created).success(Map.of("playerId", 1, "textureId", -1));
                plugin.onMethodCall(new MethodCall("dispose", Map.of("id", 1)),
                        mock(MethodChannel.Result.class));

                // Model a stalled create callback that returns after every
                // disposal timer has fired, without waiting in wall-clock time.
                for (Runnable callback : List.copyOf(delayed)) callback.run();
                for (Runnable callback : List.copyOf(queued)) callback.run();
                verify(textures, never()).createSurfaceProducer();
            } finally {
                plugin.onDetachedFromEngine(binding);
            }
        }
    }
}
