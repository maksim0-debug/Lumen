package ua.maksim0.lumen.notifications;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Context;
import android.os.Build;
import android.os.SystemClock;
import android.service.notification.StatusBarNotification;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Predicate;
import static org.junit.Assert.*;

public class OutageCardsTest {
    private Context c;
    private NotificationManager manager;
    private final int group = 2;
    private final int threshold = 215001;
    private static final String REMINDER = "lumen.reminder";

    @Before public void setUp() throws Exception {
        c = InstrumentationRegistry.getInstrumentation().getTargetContext();
        manager = c.getSystemService(NotificationManager.class);
        if (Build.VERSION.SDK_INT >= 26) {
            for (String channel : new String[]{"schedule_channel", "immediate_channel"})
                manager.createNotificationChannel(new NotificationChannel(channel, channel, NotificationManager.IMPORTANCE_HIGH));
        }
        reset();
    }

    @After public void reset() throws Exception {
        synchronized (OutageReceiver.class) {
            OutageReceiver.clearPlans(c);
            manager.cancelAll();
            assertTrue(OutageReceiver.store(c).edit().clear().commit());
        }
        await(cards -> cards.isEmpty());
    }

    private List<StatusBarNotification> cards() {
        List<StatusBarNotification> result = new ArrayList<>();
        for (StatusBarNotification card : manager.getActiveNotifications())
            if (card.getNotification().extras.containsKey("lumen.outage.meta")) result.add(card);
        return result;
    }

    private List<StatusBarNotification> await(Predicate<List<StatusBarNotification>> condition) {
        return await(condition, 4000);
    }

    private List<StatusBarNotification> await(Predicate<List<StatusBarNotification>> condition, long timeout) {
        long deadline = SystemClock.elapsedRealtime() + timeout;
        List<StatusBarNotification> result;
        do {
            result = cards();
            if (condition.test(result)) return result;
            SystemClock.sleep(50);
        } while (SystemClock.elapsedRealtime() < deadline);
        fail("Unexpected active Lumen cards: " + result);
        return result;
    }

    private JSONObject signal(long fire, long event, String title) throws Exception {
        return new JSONObject().put("fire", fire).put("event", event).put("last", true)
                .put("title", title).put("body", "Group forecast.");
    }

    private JSONObject options(boolean merge, boolean houses, int grace) throws Exception {
        return new JSONObject().put("merge", merge).put("houses", houses).put("grace", grace);
    }

    private void plan(long day, long version, JSONObject signals) throws Exception {
        synchronized (OutageReceiver.class) {
            OutageReceiver.applyPlan(c, new JSONObject().put("group", group).put("day", day)
                    .put("version", version).put("signals", signals));
        }
    }

    private void display(int id, JSONObject signal) throws Exception {
        OutageCards.showReminder(c, group, id, signal, OutageReceiver.policy(c));
        await(cards -> cards.size() == 1 && cards.get(0).getNotification().when == signal.optLong("fire"));
    }

    @Test public void updatingVisibleCardKeepsItsGroupAndOnlyAlertsOnce() throws Exception {
        long now = System.currentTimeMillis();
        JSONObject signal = signal(now + 60000, now + 120000, "Planned");
        plan(now - 3600000, 1, new JSONObject().put("" + threshold, signal));
        display(threshold, signal);
        String before = cards().get(0).getNotification().getGroup();
        OutageReceiver.applyPolicy(c, options(true, true, 15));
        Notification after = await(cards -> cards.size() == 1 &&
                (cards.get(0).getNotification().flags & Notification.FLAG_ONLY_ALERT_ONCE) != 0)
                .get(0).getNotification();
        assertEquals(before, after.getGroup());
    }

    @Test public void previousDayGraceMigratesIdentityEvenWhenExpiryIsUnchanged() throws Exception {
        long now = System.currentTimeMillis();
        long day = now - 600000;
        JSONObject signal = signal(day - 3600000, day - 1000, "Yesterday");
        plan(day - 86400000, 1, new JSONObject().put("" + threshold, signal));
        display(threshold, signal);
        plan(day, 2, new JSONObject());
        OutageReceiver.applyPolicy(c, options(false, true, 60));
        await(cards -> cards.size() == 1 && cards.get(0).getId() == threshold);
        OutageReceiver.applyPolicy(c, options(true, true, 30));
        await(cards -> cards.size() == 1 && cards.get(0).getId() == 9200002);
    }

    @Test public void midnightRestorationKeepsGraceButClearStillRemovesIt() throws Exception {
        long midnight = System.currentTimeMillis() - 600000;
        int restoration = 224005;
        JSONObject signal = signal(midnight - 1800000, midnight, "Midnight restoration");
        plan(midnight - 86400000, 1, new JSONObject().put("" + restoration, signal));
        display(restoration, signal);
        long posted = cards().get(0).getPostTime();
        plan(midnight, 2, new JSONObject());
        SystemClock.sleep(350);
        assertEquals(1, cards().size());
        assertEquals(posted, cards().get(0).getPostTime());
        OutageReceiver.clearPlans(c);
        await(List::isEmpty);
    }

    @Test public void globalHouseSwitchUpdatesOnlyTheAddressNote() throws Exception {
        long now = System.currentTimeMillis();
        JSONObject signal = signal(now + 60000, now + 120000, "Planned");
        plan(now - 3600000, 1, new JSONObject().put("" + threshold, signal));
        OutageReceiver.addressScope(c, new JSONObject().put("id", "house").put("label", "House A")
                .put("until", now + 300000).put("groups", new JSONArray().put(group)));
        display(threshold, signal);
        assertTrue(body(cards()).contains("House A"));
        OutageReceiver.applyPolicy(c, options(true, false, 60));
        await(cards -> body(cards).equals("Group forecast."));
        OutageReceiver.applyPolicy(c, options(true, true, 60));
        await(cards -> body(cards).contains("House A"));
    }

    private String body(List<StatusBarNotification> cards) {
        return cards.size() == 1 ? cards.get(0).getNotification().extras.getString(Notification.EXTRA_TEXT, "") : "";
    }

    @Test public void latePublicationUsesLatestDueThresholdOnceAndPreservesFutureSignal() throws Exception {
        long now = System.currentTimeMillis();
        long event = now + 20000;
        JSONObject signals = new JSONObject()
                .put("215001", signal(now - 60000, event, "First"))
                .put("215004", signal(now - 30000, event, "Latest due"))
                .put("215002", signal(now + 6500, event, "Next"));
        plan(now - 3600000, 1, signals);
        await(cards -> titled(cards, "Latest due"));
        manager.cancel(REMINDER, 9200002);
        await(List::isEmpty);
        plan(now - 3600000, 1, signals);
        SystemClock.sleep(250);
        assertTrue(cards().isEmpty());
        await(cards -> titled(cards, "Next"), 12000);
    }

    private boolean titled(List<StatusBarNotification> cards, String title) {
        return cards.size() == 1 && title.contentEquals(cards.get(0).getNotification().extras
                .getCharSequence(Notification.EXTRA_TITLE, ""));
    }

    @Test public void upgradeDoesNotReplayAnAlreadyDeliveredThreshold() throws Exception {
        long now = System.currentTimeMillis();
        long fire = now - 60000;
        long day = now - 3600000;
        JSONObject signals = new JSONObject().put("" + threshold, signal(fire, now + 120000, "Already seen"));
        JSONObject oldPlan = new JSONObject().put("day", day).put("version", 1).put("signals", signals);
        assertTrue(OutageReceiver.store(c).edit().putString("plan." + group, oldPlan.toString())
                .putLong("fired." + group, fire).commit());
        plan(day, 1, signals);
        SystemClock.sleep(350);
        assertTrue(cards().isEmpty());
        assertFalse(OutageReceiver.store(c).contains("fired." + group));
    }

    @Test public void revisedEarlierEventCanAlertEvenWithAnOlderThresholdClockTime() throws Exception {
        long now = System.currentTimeMillis();
        plan(now - 3600000, 1, new JSONObject().put("215002", signal(now - 1000, now + 120000, "Old event")));
        await(cards -> titled(cards, "Old event"));
        plan(now - 3600000, 2, new JSONObject().put("215001", signal(now - 60000, now + 60000, "Revised")));
        await(cards -> titled(cards, "Revised"));
        plan(now - 3600000, 3, new JSONObject().put("215001", signal(now - 90000, now - 1000, "Expired")));
        await(List::isEmpty);
    }

    @Test public void systemExpiryDistinguishesSlashTagsWithSameNumericId() throws Exception {
        long now = System.currentTimeMillis();
        String[] tags = {"schedule/GPV2.1/2026-11-28", "schedule/GPV2.1/2026-11-29"};
        for (int i = 0; i < tags.length; i++) {
            OutageCards.showInfo(c, new JSONObject().put("kind", "schedule").put("card", 9000002)
                    .put("tag", tags[i]).put("date", "2026-11-28").put("group", group)
                    .put("version", 1).put("when", now).put("limit", now + (i == 0 ? 1800 : 90000))
                    .put("title", "Publication").put("body", "Schedule"));
        }
        await(cards -> cards.size() == 2);
        // AlarmManager on Android 7 clamps newly scheduled alarms to a
        // minimum lead time even while the device is awake.
        await(cards -> cards.size() == 1 && tags[1].equals(cards.get(0).getTag()), 12000);
    }

    @Test public void kemAndKremSameQueueNumberRemainCompletelyIsolated() throws Exception {
        long now = System.currentTimeMillis();
        long day = now - 3600000;
        String kemPlanId = "kem:GPV1.1";
        int kemAlarmId = OutageGroupKey.kemAlarmBaseForPlan(kemPlanId) + 15001;
        int kremGroup = 0; // GPV1.1
        int kremAlarmId = 15001;

        JSONObject kemSignal = signal(now + 60000, now + 120000, "Kyiv 1.1");
        JSONObject kremSignal = signal(now + 60000, now + 120000, "Oblast 1.1");

        synchronized (OutageReceiver.class) {
            OutageReceiver.applyPlan(c, new JSONObject()
                    .put("region", "kem").put("groupKey", kemPlanId)
                    .put("day", day).put("version", 1)
                    .put("signals", new JSONObject().put("" + kemAlarmId, kemSignal)));
            OutageReceiver.applyPlan(c, new JSONObject()
                    .put("group", kremGroup)
                    .put("day", day).put("version", 1)
                    .put("signals", new JSONObject().put("" + kremAlarmId, kremSignal)));
            OutageReceiver.addressScope(c, new JSONObject().put("id", "kyiv-home")
                    .put("label", "Khreshchatyk 1").put("until", now + 300000)
                    .put("groupKeys", new JSONArray().put(kemPlanId)));
        }

        OutageCards.showReminder(c, kemPlanId, kemAlarmId, kemSignal, OutageReceiver.policy(c));
        OutageCards.showReminder(c, kremGroup, kremAlarmId, kremSignal, OutageReceiver.policy(c));

        List<StatusBarNotification> active = await(cards -> cards.size() == 2);
        StatusBarNotification kemCard = null;
        StatusBarNotification kremCard = null;
        for (StatusBarNotification card : active) {
            if (card.getId() == OutageGroupKey.mergedCardId(kemPlanId)) kemCard = card;
            if (card.getId() == 9200000 + kremGroup) kremCard = card;
        }
        assertNotNull(kemCard);
        assertNotNull(kremCard);
        assertTrue(kemCard.getNotification().extras.getString(Notification.EXTRA_TEXT, "").contains("Khreshchatyk 1"));
        assertFalse(kremCard.getNotification().extras.getString(Notification.EXTRA_TEXT, "").contains("Khreshchatyk 1"));

        // Policy keeping only KREM group 0 removes KEM card while keeping KREM intact.
        OutageReceiver.applyPolicy(c, new JSONObject().put("groups", new JSONArray().put(kremGroup)));
        await(cards -> cards.size() == 1 && cards.get(0).getId() == 9200000 + kremGroup);
        assertFalse(OutageReceiver.store(c).contains("plan." + kemPlanId));
        assertTrue(OutageReceiver.store(c).contains("plan." + kremGroup));
    }

    @Test public void kemPolicyWithGroupKeysPreservesSubscribedKemPlanAndRejectsLegacySignalIds() throws Exception {
        long now = System.currentTimeMillis();
        long day = now - 3600000;
        String kemPlanId = "kem:GPV18.1";
        int kemAlarmId = OutageGroupKey.kemAlarmBaseForPlan(kemPlanId) + 12002;
        OutageReceiver.applyPolicy(c, new JSONObject().put("groupKeys", new JSONArray().put(kemPlanId)));
        OutageReceiver.applyPlan(c, new JSONObject()
                .put("groupKey", kemPlanId).put("day", day).put("version", 1)
                .put("signals", new JSONObject().put("" + kemAlarmId, signal(now - 5000, now + 60000, "Kyiv 18.1"))));
        await(cards -> cards.size() == 1 && cards.get(0).getId() == OutageGroupKey.mergedCardId(kemPlanId));

        try {
            OutageReceiver.applyPlan(c, new JSONObject()
                    .put("groupKey", kemPlanId).put("day", day).put("version", 2)
                    .put("signals", new JSONObject().put("12002", signal(now + 10000, now + 60000, "Bad ID"))));
            fail("Expected IllegalArgumentException for legacy KREM signal ID on KEM plan");
        } catch (IllegalArgumentException expected) {
            // Expected collision guard.
        }
    }
}
