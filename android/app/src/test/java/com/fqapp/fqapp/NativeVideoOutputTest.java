package com.fqapp.fqapp;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.assertThrows;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.inOrder;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.verifyNoMoreInteractions;
import static org.mockito.Mockito.when;

import android.view.Surface;
import androidx.media3.common.Player;
import io.flutter.view.TextureRegistry;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.junit.Before;
import org.junit.Test;
import org.mockito.InOrder;

public class NativeVideoOutputTest {
    private Player player;
    private TextureRegistry.SurfaceProducer producer;
    private NativeVideoOutput output;
    private Surface firstSurface;
    private Surface restoredSurface;

    @Before
    public void setUp() {
        player = mock(Player.class);
        producer = mock(TextureRegistry.SurfaceProducer.class);
        firstSurface = validSurface();
        restoredSurface = validSurface();
        when(producer.getSurface()).thenReturn(firstSurface, restoredSurface);
        when(producer.id()).thenReturn(23L);
        output = new NativeVideoOutput(player, producer);
    }

    @Test
    public void duplicateAvailabilityKeepsTheExistingDecoderSurface() {
        output.attach();
        verify(producer).setCallback(output);
        verify(player).setVideoSurface(firstSurface);
        assertEquals(23L, output.getTextureId());
        clearInvocations(player, producer);

        output.onSurfaceAvailable();
        output.onSurfaceAvailable();
        verifyNoInteractions(player, producer);
    }

    @Test
    public void cleanupAndRestoreBindTheNewSurfaceWithoutRestartingPlayback() {
        output.attach();
        clearInvocations(player, producer);

        output.onSurfaceCleanup();
        output.onSurfaceCleanup();
        output.onSurfaceAvailable();
        output.onSurfaceAvailable();

        InOrder order = inOrder(player, producer);
        order.verify(player).clearVideoSurface();
        order.verify(producer).getSurface();
        order.verify(player).setVideoSurface(restoredSurface);
        verifyNoMoreInteractions(player, producer);
        verify(firstSurface, never()).release();
        verify(restoredSurface, never()).release();
    }

    @Test
    public void releaseStopsTheDecoderBeforeTheSurfaceAndIgnoresLateCallbacks() {
        output.attach();
        clearInvocations(player, producer);

        output.release();
        output.release();
        output.onSurfaceAvailable();
        output.onSurfaceCleanup();
        output.attach();

        InOrder order = inOrder(player, producer);
        order.verify(producer).setCallback(null);
        order.verify(player).release();
        order.verify(producer).release();
        verifyNoMoreInteractions(player, producer);
        verify(firstSurface, never()).release();
        verify(restoredSurface, never()).release();
    }

    @Test
    public void decoderReleaseFailureStillReleasesTheProducer() {
        output.attach();
        clearInvocations(player, producer);
        doThrow(new IllegalStateException("release failed")).when(player).release();

        assertThrows(IllegalStateException.class, output::release);
        output.release();
        output.onSurfaceAvailable();
        output.onSurfaceCleanup();

        verify(producer).setCallback(null);
        verify(player).release();
        verify(producer).release();
        verifyNoMoreInteractions(player, producer);
    }

    @Test
    public void failedInitialBindingCanReleaseBothAllocatedResources() {
        doThrow(new IllegalStateException("bind failed"))
                .when(player).setVideoSurface(firstSurface);
        assertThrows(IllegalStateException.class, output::attach);

        output.release();
        verify(player).release();
        verify(producer).release();
        verify(firstSurface, never()).release();
    }

    @Test
    public void rotationIsCorrectedOnlyForBackendsThatNeedIt() {
        when(producer.handlesCropAndRotation()).thenReturn(false);
        for (int rotation : new int[] {0, 90, 180, 270}) {
            assertEquals(rotation, output.rotationCorrection(rotation));
        }
        assertEquals(0, output.rotationCorrection(45));

        when(producer.handlesCropAndRotation()).thenReturn(true);
        for (int rotation : new int[] {0, 90, 180, 270}) {
            assertEquals(0, output.rotationCorrection(rotation));
        }
        verifyNoInteractions(player);
    }

    @Test
    public void pictureInPictureSurfaceSurvivesFlutterCleanupAndRestoresTexture() {
        Surface pictureInPictureSurface = validSurface();
        output.attach();
        clearInvocations(player, producer);

        output.attachPictureInPictureSurface(pictureInPictureSurface);
        output.onSurfaceCleanup();
        output.detachPictureInPictureSurface(pictureInPictureSurface);
        output.onSurfaceAvailable();

        InOrder order = inOrder(player, producer);
        order.verify(player).setVideoSurface(pictureInPictureSurface);
        order.verify(player).clearVideoSurface();
        order.verify(producer).getSurface();
        order.verify(player).setVideoSurface(restoredSurface);
        verifyNoMoreInteractions(player, producer);
    }

    @Test
    public void stalePictureInPictureSurfaceCannotDetachTheCurrentSurface() {
        Surface oldSurface = validSurface();
        Surface currentSurface = validSurface();
        output.attachPictureInPictureSurface(oldSurface);
        clearInvocations(player, producer);

        output.attachPictureInPictureSurface(currentSurface);
        output.detachPictureInPictureSurface(oldSurface);

        verify(player).setVideoSurface(currentSurface);
        verifyNoMoreInteractions(player, producer);
    }

    @Test
    public void surfaceEventsTrackProducerLifecycleWithStableIdentity() {
        List<Map<?, ?>> events = new ArrayList<>();
        NativeVideoOutput observed = new NativeVideoOutput(player, producer, event -> {
            events.add(event);
            return kotlin.Unit.INSTANCE;
        });

        observed.attach();
        observed.onSurfaceCleanup();

        assertEquals(List.of("created", "switch_complete", "bound", "clear_complete", "unbound", "destroyed"),
                events.stream().map(event -> event.get("phase")).toList());
        String surfaceId = (String) events.get(0).get("surfaceId");
        assertTrue(surfaceId != null && !surfaceId.isBlank());
        assertTrue(events.stream().allMatch(event ->
                surfaceId.equals(event.get("surfaceId"))
                        && event.get("reason") instanceof String
                        && event.get("generation") instanceof Long
                        && event.get("requestedGeneration") instanceof Long
                        && event.get("nativeTimestampMs") instanceof Long
                        && event.get("elapsedRealtimeMs") instanceof Long));
    }

    @Test
    public void floatingMoveDetachesWithoutClaimingSurfaceDestruction() {
        List<Map<?, ?>> events = new ArrayList<>();
        NativeVideoOutput observed = new NativeVideoOutput(player, producer, event -> {
            events.add(event);
            return kotlin.Unit.INSTANCE;
        });
        Surface floating = validSurface();
        observed.attach();
        events.clear();

        observed.detachForFloating();
        observed.attachFloating(floating);
        observed.restoreFromFloating("floating_player_moved", false);

        assertEquals(List.of("clear_complete", "unbound", "created", "switch_complete", "bound",
                        "clear_complete", "unbound", "switch_complete", "bound"),
                events.stream().map(event -> event.get("phase")).toList());
        assertTrue(events.stream().noneMatch(event -> "destroyed".equals(event.get("phase"))));
        String floatingId = (String) events.get(2).get("surfaceId");
        assertEquals("floating_player_moved", events.get(6).get("reason"));
        assertEquals(floatingId, events.get(6).get("surfaceId"));
        verify(player, times(2)).clearVideoSurface();
    }

    @Test
    public void releaseFailureStillMarksTheSurfaceUnboundBeforePropagation() {
        List<Map<?, ?>> events = new ArrayList<>();
        NativeVideoOutput observed = new NativeVideoOutput(player, producer, event -> {
            events.add(event);
            return kotlin.Unit.INSTANCE;
        });
        observed.attach();
        events.clear();
        doThrow(new IllegalStateException("release failed")).when(player).release();

        assertThrows(IllegalStateException.class, () -> observed.release("player_dispose"));

        assertEquals(List.of("unbound", "destroyed"),
                events.stream().map(event -> event.get("phase")).toList());
        assertEquals("player_dispose", events.get(0).get("reason"));
        assertEquals("player_dispose", events.get(1).get("reason"));
        verify(producer).release();
    }

    @Test
    public void detachClearsDestroyedSurfaceBeforeReturningWhenFlutterIsNotReady() {
        Surface pip = validSurface();
        output.attach();
        long generation = output.attachPictureInPictureSurface(pip);
        output.onSurfaceCleanup();
        when(pip.isValid()).thenReturn(false);
        clearInvocations(player, producer);

        output.detachPictureInPictureSurface(pip, generation, "surface_destroyed");

        verify(player).clearVideoSurface();
        verifyNoMoreInteractions(player);
        verifyNoInteractions(producer);
        output.onSurfaceAvailable();
        InOrder order = inOrder(player);
        order.verify(player).clearVideoSurface();
        order.verify(player).setVideoSurface(restoredSurface);
    }

    @Test
    public void generationsInvalidateQueuedWorkAndOldLifecycleOfSameSurfaceObject() {
        List<Map<?, ?>> events = new ArrayList<>();
        NativeVideoOutput observed = new NativeVideoOutput(player, producer, event -> {
            events.add(event);
            return kotlin.Unit.INSTANCE;
        });
        Surface pip = validSurface();
        observed.attach();
        long queuedGeneration = observed.getSurfaceGeneration();
        Runnable queued = () -> {
            if (observed.isSurfaceGenerationCurrent(queuedGeneration, "queued_attach")) {
                player.setVideoSurface(restoredSurface);
            }
        };
        long firstLifecycle = observed.attachPictureInPictureSurface(pip);
        long secondLifecycle = observed.attachPictureInPictureSurface(pip);
        assertTrue(secondLifecycle > firstLifecycle && firstLifecycle > queuedGeneration);
        clearInvocations(player);

        queued.run();
        observed.detachPictureInPictureSurface(pip, firstLifecycle, "platform_view_dispose");
        verifyNoInteractions(player);
        assertTrue(events.stream().anyMatch(event -> "discarded".equals(event.get("phase"))
                && "queued_attach".equals(event.get("reason"))
                && Long.valueOf(queuedGeneration).equals(event.get("requestedGeneration"))));

        observed.detachPictureInPictureSurface(pip, secondLifecycle, "surface_destroyed");
        verify(player).setVideoSurface(firstSurface);
        assertTrue(observed.getSurfaceGeneration() > secondLifecycle);
        assertTrue(observed.isSurfaceGenerationCurrent(observed.getSurfaceGeneration(), "current"));
        observed.release();
        assertFalse(observed.isSurfaceGenerationCurrent(observed.getSurfaceGeneration(), "after_release"));
    }

    @Test
    public void invalidFallbackClearsOldBindingAndInvalidAttachNeverReachesPlayer() {
        Surface pip = validSurface();
        output.attach();
        long generation = output.attachPictureInPictureSurface(pip);
        when(firstSurface.isValid()).thenReturn(false);
        clearInvocations(player);

        output.detachPictureInPictureSurface(pip, generation, "surface_destroyed");
        verify(player).clearVideoSurface();
        verify(player, never()).setVideoSurface(firstSurface);
        output.onSurfaceAvailable();
        verify(player).setVideoSurface(restoredSurface);
        Surface invalid = mock(Surface.class);
        assertEquals(-1L, output.attachPictureInPictureSurface(invalid));
        verify(player, never()).setVideoSurface(invalid);
    }

    @Test
    public void destroyDiagnosticsEncloseTheSynchronousSwitch() {
        List<Map<?, ?>> events = new ArrayList<>();
        NativeVideoOutput observed = new NativeVideoOutput(player, producer, event -> {
            events.add(event);
            return kotlin.Unit.INSTANCE;
        });
        Surface pip = validSurface();
        observed.attach();
        long generation = observed.attachPictureInPictureSurface(pip);
        events.clear();

        observed.detachPictureInPictureSurface(pip, generation, "surface_destroyed");

        assertEquals(List.of("callback_start", "switch_complete", "unbound", "bound",
                        "destroyed", "handoff_complete", "callback_return"),
                events.stream().map(event -> event.get("phase")).toList());
        assertEquals(generation, events.get(0).get("requestedGeneration"));
        assertEquals(generation + 1, events.get(6).get("generation"));
        verify(player, never()).pause();
    }

    private static Surface validSurface() {
        Surface surface = mock(Surface.class);
        when(surface.isValid()).thenReturn(true);
        return surface;
    }
}
