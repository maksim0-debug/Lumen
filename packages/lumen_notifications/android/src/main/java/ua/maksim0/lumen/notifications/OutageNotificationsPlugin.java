package ua.maksim0.lumen.notifications;

import android.content.Context;
import org.json.JSONObject;
import java.util.Map;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodChannel;

public final class OutageNotificationsPlugin implements FlutterPlugin {
    private MethodChannel channel;

    @Override public void onAttachedToEngine(FlutterPluginBinding binding) {
        Context context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "lumen/outage_notifications",
                io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
                binding.getBinaryMessenger().makeBackgroundTaskQueue());
        channel.setMethodCallHandler((call, result) -> {
            try {
                synchronized (OutageReceiver.class) {
                    JSONObject args = new JSONObject((Map<?, ?>) call.arguments);
                    switch (call.method) {
                        case "plan": OutageReceiver.applyPlan(context, args); break;
                        case "clearPlans": OutageReceiver.clearPlans(context); break;
                        case "policy": OutageReceiver.applyPolicy(context, args); break;
                        case "info": OutageCards.showInfo(context, args); break;
                        case "visibleReminder":
                            result.success(OutageCards.visibleReminder(context, OutageReceiver.resolvePlanId(args))); return;
                        case "addressScope": OutageReceiver.addressScope(context, args); break;
                        case "refresh": OutageCards.refresh(context, args); break;
                        case "dismiss": OutageCards.dismiss(context, args); break;
                        default: result.notImplemented(); return;
                    }
                }
                result.success(null);
            } catch (Exception ex) {
                result.error("outage_notifications", ex.toString(), null);
            }
        });
    }

    @Override public void onDetachedFromEngine(FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
    }
}
