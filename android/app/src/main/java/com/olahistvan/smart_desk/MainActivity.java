package com.olahistvan.smart_desk;

import android.content.Context;
import android.net.wifi.WifiManager;

import androidx.annotation.NonNull;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterActivity {
    private WifiManager.MulticastLock multicastLock;

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        super.configureFlutterEngine(flutterEngine);
        new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), "smart_desk/multicast")
                .setMethodCallHandler((call, result) -> {
                    switch (call.method) {
                        case "acquire":
                            if (multicastLock == null) {
                                WifiManager wifi = (WifiManager) getApplicationContext().getSystemService(Context.WIFI_SERVICE);
                                multicastLock = wifi.createMulticastLock("smart_desk_mdns");
                                multicastLock.setReferenceCounted(false);
                            }
                            multicastLock.acquire();
                            result.success(null);
                            break;
                        case "release":
                            if (multicastLock != null && multicastLock.isHeld()) multicastLock.release();
                            result.success(null);
                            break;
                        default:
                            result.notImplemented();
                    }
                });
    }
}
