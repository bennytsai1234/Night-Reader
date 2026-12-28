package com.inkpage.reader;

import static org.junit.Assert.assertEquals;

import android.content.Intent;
import android.content.pm.ServiceInfo;

import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.StandardMethodCodec;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.android.controller.ServiceController;
import org.robolectric.annotation.Config;

// 用真正的通道收下給 Dart 的動作，並把交接時晚到的通知送回去。
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 37)
public class BackgroundWorkServiceTest implements BinaryMessenger {
    private static final StandardMethodCodec CODEC = StandardMethodCodec.INSTANCE;
    private final List<String> actions = new ArrayList<>();
    private BinaryMessageHandler handler;
    private ServiceController<BackgroundWorkService> controller;

    @Before public void start() {
        controller = Robolectric.buildService(BackgroundWorkService.class).create();
        BackgroundWork.INSTANCE.install(controller.get(), this);
        BackgroundWork.INSTANCE.setService(controller.get());
    }

    @After public void stop() {
        call("hide");
        controller.destroy();
    }

    @Test(timeout = 30000)
    @Config(sdk = {24, 37})
    public void notificationPausesOneJobButRemovingTheTaskStopsAll() {
        var pause = new Intent("com.inkpage.reader.background_work.PAUSE");
        controller.get().onStartCommand(pause, 0, 1);
        assertEquals(List.of("pause"), actions);
        assertEquals(true, call("show"));
        controller.get().onTaskRemoved(null);
        assertEquals(List.of("pause", "terminate"), actions);
        assertEquals(false, call("show"));
    }

    @Test(timeout = 30000) public void timeLimitAlsoStopsAllAndRejectsLateUpdates() {
        controller.get().onTimeout(1, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
        assertEquals(List.of("terminate"), actions);
        assertEquals(false, call("show"));
    }

    private Object call(String method) {
        var message = CODEC.encodeMethodCall(new MethodCall(method, Map.of()));
        var result = new AtomicReference<>();
        message.flip();
        handler.onMessage(message, reply -> {
            reply.flip();
            result.set(CODEC.decodeEnvelope(reply));
        });
        return result.get();
    }

    @Override public void setMessageHandler(String name, BinaryMessageHandler callback) {
        handler = callback;
    }

    @Override public void send(String name, ByteBuffer message) {
        send(name, message, null);
    }

    @Override public void send(String name, ByteBuffer message, BinaryReply reply) {
        assertEquals("night_reader/background_work", name);
        message.flip();
        actions.add(CODEC.decodeMethodCall(message).method);
    }
}
