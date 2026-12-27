package com.fqapp.fqapp;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.inOrder;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockConstruction;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import android.content.Context;
import android.media.MediaCodec;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.TextUtils;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.Player;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.analytics.AnalyticsListener;
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.mediacodec.MediaCodecRenderer.DecoderInitializationException;
import androidx.media3.exoplayer.source.ProgressiveMediaSource;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.platform.PlatformViewRegistry;
import io.flutter.plugin.platform.PlatformView;
import io.flutter.plugin.platform.PlatformViewFactory;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.view.TextureRegistry;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Queue;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.Test;
import org.mockito.MockedConstruction;
import org.mockito.MockedStatic;
import org.mockito.ArgumentCaptor;
import org.mockito.InOrder;

public class NativePlayerCreationTest {
    private static final String URL = "https://example.invalid/video.mp4";
    private static final String KEY = "00112233445566778899aabbccddeeff";

    private static final class Fixture implements AutoCloseable {
        final Queue<Runnable> posted = new ConcurrentLinkedQueue<>();
        final List<Map<?, ?>> events = new ArrayList<>();
        final List<DataSource.Factory> dataSources = new ArrayList<>();
        final List<Player.Listener> listeners = new ArrayList<>();
        final List<AnalyticsListener> analyticsListeners = new ArrayList<>();
        final List<PlayerBuildOptions> buildOptions = new ArrayList<>();
        final CryptoStream stream = mock(CryptoStream.class);
        final ExoPlayer player = mock(ExoPlayer.class);
        final TextureRegistry textures = mock(TextureRegistry.class);
        final TextureRegistry.SurfaceProducer producer = mock(TextureRegistry.SurfaceProducer.class);
        final PlatformViewRegistry platformViews = mock(PlatformViewRegistry.class);
        final FlutterPlugin.FlutterPluginBinding binding = mock(FlutterPlugin.FlutterPluginBinding.class);
        final Uri uri = mock(Uri.class);
        final EventChannel.EventSink sink = mock(EventChannel.EventSink.class);
        final MockedStatic<Looper> loopers;
        final MockedStatic<Uri> uris;
        final MockedStatic<SystemClock> clocks;
        final MockedStatic<TextUtils> texts;
        final MockedConstruction<Handler> handlers;
        final MockedConstruction<EventChannel> eventChannels;
        final MockedConstruction<ProgressiveMediaSource.Factory> mediaFactories;
        final NativePlayerPlugin plugin;

        Fixture() {
            loopers = mockStatic(Looper.class);
            Looper mainLooper = mock(Looper.class);
            loopers.when(Looper::getMainLooper).thenReturn(mainLooper);
            loopers.when(Looper::myLooper).thenReturn(mainLooper);
            uris = mockStatic(Uri.class);
            uris.when(() -> Uri.parse(anyString())).thenReturn(uri);
            clocks = mockStatic(SystemClock.class);
            clocks.when(SystemClock::elapsedRealtime).thenReturn(1_000L);
            texts = mockStatic(TextUtils.class);
            texts.when(() -> TextUtils.isEmpty(null)).thenReturn(true);
            texts.when(() -> TextUtils.isEmpty(any(CharSequence.class))).thenReturn(false);
            handlers = mockConstruction(Handler.class, (handler, ignored) -> {
                when(handler.post(any(Runnable.class))).thenAnswer(call -> {
                    posted.add(call.getArgument(0));
                    return true;
                });
            });
            eventChannels = mockConstruction(EventChannel.class, (channel, ignored) -> {
                doAnswer(call -> {
                    EventChannel.StreamHandler handler = call.getArgument(0);
                    if (handler != null) handler.onListen(null, sink);
                    return null;
                }).when(channel).setStreamHandler(any());
            });
            mediaFactories = mockConstruction(ProgressiveMediaSource.Factory.class, (factory, construction) -> {
                dataSources.add((DataSource.Factory) construction.arguments().get(0));
                when(factory.createMediaSource(any(MediaItem.class)))
                        .thenReturn(mock(ProgressiveMediaSource.class));
            });
            doAnswer(call -> {
                events.add((Map<?, ?>) call.getArgument(0));
                return null;
            }).when(sink).success(any());
            doAnswer(call -> {
                listeners.add(call.getArgument(0));
                return null;
            }).when(player).addListener(any());
            doAnswer(call -> {
                analyticsListeners.add(call.getArgument(0));
                return null;
            }).when(player).addAnalyticsListener(any());
            when(binding.getBinaryMessenger()).thenReturn(mock(BinaryMessenger.class));
            when(binding.getPlatformViewRegistry()).thenReturn(platformViews);
            when(binding.getTextureRegistry()).thenReturn(textures);
            when(binding.getApplicationContext()).thenReturn(mock(Context.class));
            when(textures.createSurfaceProducer()).thenReturn(producer);
            Surface surface = mock(Surface.class);
            when(surface.isValid()).thenReturn(true);
            when(producer.getSurface()).thenReturn(surface);
            when(producer.id()).thenReturn(23L);
            when(stream.open(URL, KEY)).thenReturn(7L);
            when(stream.size(7L)).thenReturn(100L);
            plugin = new NativePlayerPlugin(stream, (context, options) -> {
                buildOptions.add(options);
                return player;
            });
            plugin.onAttachedToEngine(binding);
        }

        void create(String key) {
            create(key, null);
        }

        void create(String key, Long startPositionMs) {
            create(key, startPositionMs, Map.of());
        }

        void create(String key, Long startPositionMs, Map<String, Object> extras) {
            Map<String, Object> args = new HashMap<>();
            args.put("cdnUrl", URL);
            args.put("keyHex", key);
            if (startPositionMs != null) {
                args.put("startPositionMs", startPositionMs);
            }
            args.putAll(extras);
            MethodChannel.Result result = mock(MethodChannel.Result.class);
            plugin.onMethodCall(new MethodCall("create", args), result);
            verify(result).success(Map.of("playerId", 1, "textureId", -1));
        }

        void dispose() {
            plugin.onMethodCall(new MethodCall("dispose", Map.of("id", 1)), mock(MethodChannel.Result.class));
        }

        void drain() {
            for (int i = 0; i < 100; i++) {
                Runnable next = posted.poll();
                if (next == null) return;
                next.run();
            }
            throw new AssertionError("Unexpected unbounded main-thread callbacks");
        }

        List<Object> eventTypes() {
            List<Object> types = new ArrayList<>();
            for (Map<?, ?> event : events) {
                Object type = event.get("type");
                if (!"surface".equals(type)) types.add(type);
            }
            return types;
        }

        @Override
        public void close() {
            try {
                plugin.onDetachedFromEngine(binding);
                drain();
            } finally {
                mediaFactories.close();
                eventChannels.close();
                handlers.close();
                texts.close();
                clocks.close();
                uris.close();
                loopers.close();
            }
        }
    }

    @Test
    public void platformViewDestroyAndDisposeFinishTheHandoffWithoutDrainingMainQueue() {
        try (Fixture f = new Fixture();
             MockedStatic<android.util.Log> logs = mockStatic(android.util.Log.class)) {
            f.create("");
            f.drain();
            when(f.player.getVideoSize()).thenReturn(new androidx.media3.common.VideoSize(640, 360));
            doThrow(new IllegalStateException("size delivery failed")).when(f.sink).success(argThat(
                    value -> value instanceof Map<?, ?> event && "videoSize".equals(event.get("type"))));
            ArgumentCaptor<PlatformViewFactory> factory = ArgumentCaptor.forClass(PlatformViewFactory.class);
            verify(f.platformViews).registerViewFactory(eq("fqapp/native_player_surface"), factory.capture());
            SurfaceHolder holder = mock(SurfaceHolder.class);
            Surface pip = mock(Surface.class);
            when(pip.isValid()).thenReturn(true);
            when(holder.getSurface()).thenReturn(pip);
            try (MockedConstruction<SurfaceView> views = mockConstruction(SurfaceView.class, (view, ignored) -> {
                when(view.getHolder()).thenReturn(holder);
            })) {
                PlatformView view = factory.getValue().create(mock(Context.class), 1, Map.of("playerId", 1));
                ArgumentCaptor<SurfaceHolder.Callback> callback = ArgumentCaptor.forClass(SurfaceHolder.Callback.class);
                verify(holder).addCallback(callback.capture());
                callback.getValue().surfaceCreated(holder);
                verify(f.player).setVideoSurface(pip);
                clearInvocations(f.player);

                callback.getValue().surfaceDestroyed(holder);
                verify(f.player).setVideoSurface(f.producer.getSurface());
                clearInvocations(f.player);

                callback.getValue().surfaceCreated(holder);
                view.dispose();
                InOrder order = inOrder(f.player);
                order.verify(f.player).setVideoSurface(pip);
                order.verify(f.player).setVideoSurface(f.producer.getSurface());
                verify(f.player, never()).pause();
                logs.verify(() -> android.util.Log.w(anyString(), anyString(), any(Throwable.class)), times(2));
            }
        }
    }

    @Test
    public void queuedSoftwareSwapDropsOldGenerationAndRetriesAgainstTheCurrentOutput() {
        try (Fixture f = new Fixture()) {
            f.create("");
            f.drain();
            ArgumentCaptor<TextureRegistry.SurfaceProducer.Callback> callback =
                    ArgumentCaptor.forClass(TextureRegistry.SurfaceProducer.Callback.class);
            verify(f.producer).setCallback(callback.capture());
            TextureRegistry.SurfaceTextureEntry entry = mock(TextureRegistry.SurfaceTextureEntry.class);
            when(f.textures.createSurfaceTexture()).thenReturn(entry);
            when(entry.id()).thenReturn(31L);
            f.analyticsListeners.get(0).onVideoDecoderInitialized(
                    mock(AnalyticsListener.EventTime.class), "c2.android.hevc.decoder", 1L, 1L);
            callback.getValue().onSurfaceCleanup();
            verify(f.textures, never()).createSurfaceTexture();

            try (MockedConstruction<Surface> surfaces = mockConstruction(Surface.class, (surface, ignored) -> {
                when(surface.isValid()).thenReturn(true);
            })) {
                f.drain();
                verify(f.textures).createSurfaceTexture();
                verify(f.player).setVideoSurface(surfaces.constructed().get(0));
            }
            assertTrue(f.events.stream().anyMatch(event -> "surface".equals(event.get("type"))
                    && event.get("value") instanceof Map<?, ?> value
                    && "discarded".equals(value.get("phase"))
                    && "software_surface_texture_swap".equals(value.get("reason"))
                    && (long) value.get("requestedGeneration") < (long) value.get("generation")));
            assertTrue(f.events.stream().anyMatch(event -> "textureChanged".equals(event.get("type"))
                    && Long.valueOf(31L).equals(event.get("value"))));
        }
    }

    @Test
    public void encryptedCreationDefersItsOnlyOpenUntilTheMediaDataSourceLoads() throws Exception {
        CountDownLatch allowOpen = new CountDownLatch(1);
        try (Fixture f = new Fixture()) {
            when(f.stream.open(URL, KEY)).thenAnswer(call -> {
                assertTrue("test open did not get released", allowOpen.await(5, TimeUnit.SECONDS));
                return 7L;
            });
            try {
                f.create(KEY);
                f.drain();
                assertEquals(List.of("created"), f.eventTypes());
                verify(f.player).prepare();
                verify(f.stream).ensureInitialized();
                verify(f.stream, never()).open(anyString(), anyString());

                allowOpen.countDown();
                DataSource source = f.dataSources.get(0).createDataSource();
                assertEquals(100L, source.open(new DataSpec.Builder().setUri(f.uri).build()));
                source.close();
                verify(f.stream, times(1)).open(URL, KEY);
                verify(f.stream, times(1)).close(7L);
            } finally {
                allowOpen.countDown();
            }
        }
    }

    @Test
    public void cancelledEncryptedCreationDoesNotOpenOrAllocateOutput() {
        try (Fixture f = new Fixture()) {
            f.create(KEY);
            f.dispose();
            f.drain();
            verify(f.stream, never()).open(anyString(), anyString());
            verifyNoInteractions(f.player, f.textures);
            assertTrue(f.events.isEmpty());
        }
    }

    @Test
    public void missingPreloadLibrarySkipsWithoutStartingAPlayer() {
        try (Fixture f = new Fixture();
             MockedStatic<android.util.Log> logs = mockStatic(android.util.Log.class)) {
            doThrow(new UnsatisfiedLinkError("unavailable")).when(f.stream).ensureInitialized();
            MethodChannel.Result result = mock(MethodChannel.Result.class);
            f.plugin.onMethodCall(new MethodCall("preloadDrama", Map.of(
                    "owner", 1, "offset", 1, "series", "a", "itemId", "b",
                    "cdnUrl", URL, "keyHex", KEY)), result);
            verify(f.stream).ensureInitialized();
            verify(result).success(null);
            verifyNoInteractions(f.player, f.textures);
        }
    }

    @Test
    public void initializationFailureReportsAnErrorWithoutAllocatingAPlayer() {
        try (Fixture f = new Fixture()) {
            doThrow(new IllegalStateException("crypto library unavailable")).when(f.stream).ensureInitialized();
            f.create(KEY);
            f.drain();
            assertEquals(List.of("error"), f.eventTypes());
            assertEquals("Player creation failed",
                    ((Map<?, ?>) f.events.get(0).get("value")).get("message"));
            verifyNoInteractions(f.player, f.textures);
            verify(f.stream, never()).open(anyString(), anyString());
        }
    }

    @Test
    public void sourceErrorsBeforeAndAfterCreatedRemainObservableAndDisposable() {
        for (boolean early : new boolean[] {true, false}) {
            try (Fixture f = new Fixture()) {
                PlaybackException error = new PlaybackException("source failed", null,
                        PlaybackException.ERROR_CODE_IO_UNSPECIFIED);
                if (early) {
                    doAnswer(call -> {
                        f.listeners.get(0).onPlayerError(error);
                        return null;
                    }).when(f.player).prepare();
                }
                f.create(KEY);
                f.drain();
                if (!early) {
                    f.listeners.get(0).onPlayerError(error);
                    f.drain();
                }
                assertEquals(early ? List.of("error", "created") : List.of("created", "error"), f.eventTypes());
                Map<?, ?> details = (Map<?, ?>) eventOfType(f, "error").get("value");
                assertEquals(PlaybackException.ERROR_CODE_IO_UNSPECIFIED, details.get("errorCode"));
                f.dispose();
                f.dispose();
                verify(f.player, times(1)).release();
                verify(f.producer, times(1)).release();
            }
        }
    }

    @Test
    public void prepareFailureReleasesAllocatedOutputAndReportsOnlyAnError() {
        try (Fixture f = new Fixture()) {
            doThrow(new IllegalStateException("prepare failed")).when(f.player).prepare();
            f.create(KEY);
            f.drain();
            assertEquals(List.of("error"), f.eventTypes());
            verify(f.player).release();
            verify(f.producer).release();
        }
    }

    @Test
    public void plainCreationDoesNotInitializeOrOpenCrypto() {
        try (Fixture f = new Fixture()) {
            f.create("");
            f.drain();
            assertEquals(List.of("created"), f.eventTypes());
            verify(f.player).setMediaItem(any(MediaItem.class), anyLong());
            verify(f.player).prepare();
            verifyNoInteractions(f.stream);
        }
    }

    @Test
    public void plainCreationStartsAtTheRequestedPosition() {
        try (Fixture f = new Fixture()) {
            f.create("", 37_000L);
            f.drain();
            verify(f.player).setMediaItem(any(MediaItem.class), eq(37_000L));
        }
    }

    @Test
    public void plainCreationClampsANegativeStartPositionToZero() {
        try (Fixture f = new Fixture()) {
            f.create("", -5L);
            f.drain();
            verify(f.player).setMediaItem(any(MediaItem.class), eq(0L));
        }
    }

    @Test
    public void decoderOverrideSoftwareCreatesAStrictPerInstanceOption() {
        try (Fixture f = new Fixture()) {
            f.create("", null, Map.of("decoderOverride", "software"));
            f.drain();

            assertTrue(f.buildOptions.get(0).getStrictSoftwareDecoder());
        }
    }

    @Test
    public void playbackErrorReportsRuntimeStateCodecMetadataAndTeardownRelease() {
        try (Fixture f = new Fixture()) {
            MediaCodec.CodecException codecError = mock(MediaCodec.CodecException.class);
            when(codecError.isRecoverable()).thenReturn(true);
            when(codecError.isTransient()).thenReturn(false);
            when(codecError.getErrorCode()).thenReturn(0x900);
            when(codecError.getDiagnosticInfo())
                    .thenReturn("codec diagnostic https://cdn.invalid/video?sign=secret");
            when(codecError.getStackTrace()).thenReturn(new StackTraceElement[0]);
            MediaCodecInfo failingDecoder = java.util.Objects.requireNonNull(
                    MediaCodecInfo.newInstance(
                            "OMX.failing.video.decoder",
                            MimeTypes.VIDEO_H264,
                            MimeTypes.VIDEO_H264,
                            null,
                            false,
                            false,
                            false,
                            false,
                            false));
            androidx.media3.common.Format videoFormat =
                    new androidx.media3.common.Format.Builder()
                            .setSampleMimeType(MimeTypes.VIDEO_H264)
                            .build();
            DecoderInitializationException initializationFailure =
                    new DecoderInitializationException(
                            videoFormat,
                            codecError,
                            false,
                            failingDecoder);
            ExoPlaybackException error = ExoPlaybackException.createForRenderer(
                    initializationFailure,
                    "MediaCodecVideoRenderer",
                    1,
                    videoFormat,
                    androidx.media3.common.C.FORMAT_HANDLED,
                    true,
                    PlaybackException.ERROR_CODE_DECODING_FAILED);
            when(f.player.getCurrentPosition()).thenReturn(4_321L);
            when(f.player.getPlaybackParameters()).thenReturn(new PlaybackParameters(1.25f));
            when(f.player.getVolume()).thenReturn(0.6f);
            when(f.player.getPlayerError()).thenReturn(error);
            doAnswer(call -> {
                f.analyticsListeners.get(0).onVideoDecoderReleased(
                        mock(AnalyticsListener.EventTime.class),
                        "OMX.real.video.decoder");
                return null;
            }).when(f.player).release();

            f.create("", null);
            f.drain();
            AnalyticsListener.EventTime eventTime = mock(AnalyticsListener.EventTime.class);
            f.analyticsListeners.get(0).onVideoDecoderInitialized(
                    eventTime, "OMX.real.video.decoder", 100L, 10L);
            f.analyticsListeners.get(0).onVideoCodecError(eventTime, codecError);
            f.analyticsListeners.get(0).onVideoDecoderReleased(
                    eventTime, "OMX.real.video.decoder");
            f.drain();
            assertEquals(
                    "playback_error",
                    ((Map<?, ?>) lastEventOfType(f, "decoderReleased").get("value"))
                            .get("reason"));
            f.listeners.get(0).onPlayWhenReadyChanged(
                    true, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST);
            f.listeners.get(0).onPlayWhenReadyChanged(
                    false, Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM);
            f.listeners.get(0).onPlayerError(error);
            f.drain();

            Map<?, ?> errorValue = (Map<?, ?>) eventOfType(f, "error").get("value");
            assertEquals(4_321L, errorValue.get("positionMs"));
            assertEquals(true, errorValue.get("playWhenReady"));
            assertEquals(1.25, (Double) errorValue.get("playbackRate"), 0.0001);
            assertEquals(0.6, (Double) errorValue.get("volume"), 0.0001);
            assertEquals("OMX.failing.video.decoder", errorValue.get("videoDecoderName"));
            assertEquals(true, errorValue.get("isVideoDecoderError"));
            Map<?, ?> decoder = (Map<?, ?>) errorValue.get("decoder");
            assertEquals("OMX.failing.video.decoder", decoder.get("name"));
            assertEquals(MimeTypes.VIDEO_H264, decoder.get("mimeType"));
            assertEquals(true, decoder.get("isRecoverable"));
            assertEquals(false, decoder.get("isTransient"));
            assertEquals(0x900, decoder.get("codecErrorCode"));
            assertFalse(decoder.toString().contains("cdn.invalid"));

            Map<?, ?> initialized =
                    (Map<?, ?>) eventOfType(f, "decoderInitialized").get("value");
            assertTrue(initialized.get("nativeTimestampMs") instanceof Long);
            assertTrue(initialized.get("elapsedRealtimeMs") instanceof Long);

            f.dispose();
            f.drain();
            Map<?, ?> released =
                    (Map<?, ?>) lastEventOfType(f, "decoderReleased").get("value");
            assertEquals("OMX.real.video.decoder", released.get("name"));
            assertEquals("player_dispose", released.get("reason"));
            assertTrue(released.get("nativeTimestampMs") instanceof Long);
            assertTrue(released.get("elapsedRealtimeMs") instanceof Long);
        }
    }

    @Test
    public void strictSelectionFailureIsExplicitInsteadOfHardwareFallback() {
        try (Fixture f = new Fixture()) {
            when(f.player.getCurrentPosition()).thenReturn(4_321L);
            when(f.player.getPlaybackParameters()).thenReturn(new PlaybackParameters(1.25f));
            when(f.player.getVolume()).thenReturn(0.6f);
            f.create("", null, Map.of("decoderOverride", "software"));
            f.drain();
            f.listeners.get(0).onPlayWhenReadyChanged(
                    true, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST);
            MediaCodecInfo hardware = decoderInfo(
                    "OMX.qcom.video.decoder.hevc", MimeTypes.VIDEO_H264);
            MediaCodecSelector delegate = new MediaCodecSelector() {
                @Override
                public List<MediaCodecInfo> getDecoderInfos(
                        String mimeType,
                        boolean requiresSecureDecoder,
                        boolean requiresTunnelingDecoder) {
                    assertEquals(MimeTypes.VIDEO_H264, mimeType);
                    return List.of(hardware);
                }
            };
            SoftwareOnlyCodecSelector selector = new SoftwareOnlyCodecSelector(
                    true,
                    delegate,
                    f.buildOptions.get(0).getDecoderSelectionState());

            assertTrue(selector.getDecoderInfos(
                    MimeTypes.VIDEO_H264, false, false).isEmpty());
            f.drain();

            verify(f.player).stop();
            assertEquals(1, eventsOfType(f, "error").size());
            Map<?, ?> value = (Map<?, ?>) eventsOfType(f, "error").get(0).get("value");
            assertEquals(PlaybackException.ERROR_CODE_DECODER_INIT_FAILED, value.get("errorCode"));
            assertEquals(4_321L, value.get("positionMs"));
            assertEquals(true, value.get("playWhenReady"));
            assertEquals(1.25, (Double) value.get("playbackRate"), 0.0001);
            assertEquals(0.6, (Double) value.get("volume"), 0.0001);
            assertEquals(true, value.get("isVideoDecoderError"));
            Map<?, ?> decoder = (Map<?, ?>) value.get("decoder");
            assertEquals(MimeTypes.VIDEO_H264, decoder.get("mimeType"));
            assertEquals("selection", decoder.get("phase"));
            assertEquals("no_available_software_decoder", decoder.get("reason"));
            assertTrue(value.get("exceptionChain").toString()
                    .contains("no_available_software_decoder"));
        }
    }

    @Test
    public void nonEmptySoftwareQueryClearsPendingStrictSelectionFailure() {
        try (Fixture f = new Fixture()) {
            f.create("", null, Map.of("decoderOverride", "software"));
            f.drain();
            MediaCodecInfo hardware = decoderInfo(
                    "OMX.qcom.video.decoder.hevc", "video/hevc");
            MediaCodecInfo software = decoderInfo(
                    "c2.android.hevc.decoder", "video/hevc");
            MediaCodecSelector delegate = new MediaCodecSelector() {
                @Override
                public List<MediaCodecInfo> getDecoderInfos(
                        String mimeType,
                        boolean requiresSecureDecoder,
                        boolean requiresTunnelingDecoder) {
                    return requiresSecureDecoder ? List.of(hardware) : List.of(software);
                }
            };
            SoftwareOnlyCodecSelector selector = new SoftwareOnlyCodecSelector(
                    true,
                    delegate,
                    f.buildOptions.get(0).getDecoderSelectionState());

            assertTrue(selector.getDecoderInfos("video/hevc", true, false).isEmpty());
            assertEquals(
                    List.of(software),
                    selector.getDecoderInfos("video/hevc", false, false));
            f.drain();

            verify(f.player, never()).stop();
            assertTrue(eventsOfType(f, "error").isEmpty());
        }
    }

    @Test
    public void playerErrorAfterEmptySelectionDoesNotDuplicateSelectorFailure() {
        try (Fixture f = new Fixture()) {
            f.create("", null, Map.of("decoderOverride", "software"));
            f.drain();
            MediaCodecInfo hardware = decoderInfo(
                    "OMX.qcom.video.decoder.hevc", "video/hevc");
            MediaCodecSelector delegate = new MediaCodecSelector() {
                @Override
                public List<MediaCodecInfo> getDecoderInfos(
                        String mimeType,
                        boolean requiresSecureDecoder,
                        boolean requiresTunnelingDecoder) {
                    return List.of(hardware);
                }
            };
            SoftwareOnlyCodecSelector selector = new SoftwareOnlyCodecSelector(
                    true,
                    delegate,
                    f.buildOptions.get(0).getDecoderSelectionState());
            assertTrue(selector.getDecoderInfos("video/hevc", false, false).isEmpty());

            f.listeners.get(0).onPlayerError(new PlaybackException(
                    "format unsupported", null,
                    PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED));
            f.drain();

            assertEquals(1, eventsOfType(f, "error").size());
            verify(f.player, times(1)).stop();
        }
    }

    @Test
    public void decoderInitFailureWithNonEmptyCandidatesIsNotCalledNoSoftware() {
        try (Fixture f = new Fixture()) {
            PlaybackException error = new PlaybackException(
                    "decoder init failed",
                    null,
                    PlaybackException.ERROR_CODE_DECODER_INIT_FAILED);
            f.create("", null, Map.of("decoderOverride", "software"));
            f.drain();
            f.listeners.get(0).onPlayerError(error);
            f.drain();

            Map<?, ?> value = (Map<?, ?>) eventOfType(f, "error").get("value");
            assertEquals(null, value.get("decoder"));
        }
    }

    private static Map<?, ?> eventOfType(Fixture fixture, String type) {
        return fixture.events.stream()
                .filter(event -> type.equals(event.get("type")))
                .findFirst()
                .orElseThrow();
    }

    private static List<Map<?, ?>> eventsOfType(Fixture fixture, String type) {
        return fixture.events.stream()
                .filter(event -> type.equals(event.get("type")))
                .toList();
    }

    private static MediaCodecInfo decoderInfo(String name, String mimeType) {
        return java.util.Objects.requireNonNull(
                MediaCodecInfo.newInstance(
                        name,
                        mimeType,
                        mimeType,
                        null,
                        false,
                        false,
                        false,
                        false,
                        false));
    }

    private static Map<?, ?> lastEventOfType(Fixture fixture, String type) {
        Map<?, ?> found = null;
        for (Map<?, ?> event : fixture.events) {
            if (type.equals(event.get("type"))) found = event;
        }
        if (found == null) throw new AssertionError("Missing event: " + type);
        return found;
    }
}
