package com.fqapp.fqapp;

import static org.junit.Assert.assertEquals;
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
        firstSurface = mock(Surface.class);
        restoredSurface = mock(Surface.class);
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
        verifyNoInteractions(firstSurface, restoredSurface);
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
        verifyNoInteractions(firstSurface, restoredSurface);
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
        verifyNoInteractions(firstSurface);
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
        Surface pictureInPictureSurface = mock(Surface.class);
        output.attach();
        clearInvocations(player, producer);

        output.attachPictureInPictureSurface(pictureInPictureSurface);
        output.onSurfaceCleanup();
        output.detachPictureInPictureSurface(pictureInPictureSurface);
        output.onSurfaceAvailable();

        InOrder order = inOrder(player, producer);
        order.verify(player).setVideoSurface(pictureInPictureSurface);
        order.verify(producer).getSurface();
        order.verify(player).setVideoSurface(restoredSurface);
        verifyNoMoreInteractions(player, producer);
    }

    @Test
    public void stalePictureInPictureSurfaceCannotDetachTheCurrentSurface() {
        Surface oldSurface = mock(Surface.class);
        Surface currentSurface = mock(Surface.class);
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

        assertEquals(List.of("created", "bound", "unbound", "destroyed"),
                events.stream().map(event -> event.get("phase")).toList());
        String surfaceId = (String) events.get(0).get("surfaceId");
        assertTrue(surfaceId != null && !surfaceId.isBlank());
        assertTrue(events.stream().allMatch(event ->
                surfaceId.equals(event.get("surfaceId"))
                        && event.get("reason") instanceof String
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
        Surface floating = mock(Surface.class);
        observed.attach();
        events.clear();

        observed.detachForFloating();
        observed.attachFloating(floating);
        observed.restoreFromFloating("floating_player_moved", false);

        assertEquals(List.of("unbound", "created", "bound", "unbound", "bound"),
                events.stream().map(event -> event.get("phase")).toList());
        assertTrue(events.stream().noneMatch(event -> "destroyed".equals(event.get("phase"))));
        String floatingId = (String) events.get(1).get("surfaceId");
        assertEquals("floating_player_moved", events.get(3).get("reason"));
        assertEquals(floatingId, events.get(3).get("surfaceId"));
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
}
